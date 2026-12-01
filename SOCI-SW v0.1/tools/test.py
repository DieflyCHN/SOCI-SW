"""Exercise the actual UEFI image through QEMU's virtual keyboard and console."""

import contextlib
import hashlib
import json
import os
from pathlib import Path
import re
import select
import struct
import subprocess
import tempfile
import time

import build
import image

BINARY = bytes(range(256)) * 257
KEYS = {
    " ": "spc", ".": "dot", "/": "slash", "-": "minus", ">": "dot",
    '"': "apostrophe", "\\": "backslash", "~": "grave_accent", ":": "semicolon",
    "\b": "backspace", "\n": "ret",
}
SHIFTED = '>"~:'
CSI = re.compile(rb"\x1b\[[0-?]*[ -/]*[@-~]")


def check(condition, message):
    if not condition:
        raise AssertionError(message)


class Console:
    def __init__(self, process, serial, transcript):
        self.process = process
        self.serial = serial
        self.transcript = transcript
        self.qmp_buffer = bytearray()
        self.offset = 0
        check("QMP" in self.receive(), "QEMU failed to start its QMP monitor")
        self.request("qmp_capabilities")

    def receive(self):
        fd = self.process.stdout.fileno()
        deadline = time.monotonic() + 8
        while b"\n" not in self.qmp_buffer:
            wait = max(0, deadline - time.monotonic())
            check(select.select([fd], [], [], wait)[0], "QMP response timed out")
            chunk = os.read(fd, 65536)
            check(chunk, "QEMU closed its QMP monitor")
            self.qmp_buffer.extend(chunk)
        line, _, self.qmp_buffer = self.qmp_buffer.partition(b"\n")
        return json.loads(line)

    def request(self, command, **arguments):
        msg = {"execute": command, "arguments": arguments}
        self.process.stdin.write(json.dumps(msg).encode() + b"\n")
        self.process.stdin.flush()
        while True:
            result = self.receive()
            check("error" not in result, f"QMP {command} failed: {result}")
            if "return" in result:
                return result["return"]

    def keys(self, text):
        for char in text + "\n":
            keys = [KEYS.get(char, char.lower())]
            if char.isupper() or char in SHIFTED:
                keys.insert(0, "shift")
            events = [
                {"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": key}}}
                for down, combo in ((True, keys), (False, reversed(keys)))
                for key in combo
            ]
            self.request("input-send-event", events=events)
            time.sleep(0.005)

    def await_prompt(self, cwd, timeout=8):
        prompt = b"\r\n" + cwd.encode("ascii") + b"> "
        deadline = time.monotonic() + timeout
        while True:
            with self.serial.open("rb") as logfile:
                logfile.seek(self.offset)
                raw = logfile.read()
            if CSI.sub(b"", raw).endswith(prompt):
                self.offset += len(raw)
                return raw
            check(time.monotonic() < deadline and self.process.poll() is None,
                  f"prompt {prompt!r} missing. Console tail: {raw[-1500:]!r}")
            time.sleep(0.03)

    def boot(self, *, offline=False, read_only=False):
        raw = self.await_prompt("/", timeout=30)
        clean = CSI.sub(b"", raw)
        for banner in (b"SOCI-SW Version 0.1.0", b"(C) D. de Vliegh, 2026",
                       b"Licensed under the MIT License", b"640 KiB was not enough."):
            check(banner in clean, f"missing startup banner {banner!r}")
        check((b"data volume unavailable" in clean) == offline, "wrong data volume state")
        check((b"data volume mounted read-only" in clean) == read_only, "wrong data volume mode")
        self.transcript.write(clean.decode("ascii", "replace"))

    def execute(self, command, cwd="/", *, expected="", raw_contains=None):
        self.keys(command)
        raw = self.await_prompt(cwd)
        clean = CSI.sub(b"", raw)
        self.transcript.write(clean.decode("ascii", "replace"))
        lines = clean.split(b"\r\n")
        response = b"\r\n".join(lines[1:-1]).decode("ascii", "replace")
        check(response == expected,
              f"{command!r} in {cwd!r}: expected {expected!r}, received {response!r}")
        if raw_contains:
            check(raw_contains in raw, f"{command!r} did not emit the expected console action")

    def shutdown(self):
        self.keys("exit")
        check(self.process.wait(timeout=10) == 0, "EXIT did not shut down QEMU cleanly")
        self.transcript.write("exit\n[QEMU exited with status 0]\n")


@contextlib.contextmanager
def boot_guest(work, disk, variables, transcript, name, *, other_disk=None):
    serial = work / f"{name}.serial"
    transcript.write(f"\n=== {name} ===\n")
    with build.guest(disk, variables, serial=serial, qmp=True, other_disk=other_disk) as process:
        yield Console(process, serial, transcript)


def verify_pe():
    binary = build.read_regular(build.EFI)
    pe = struct.unpack_from("<I", binary, 0x3C)[0]
    check(binary[:2] == b"MZ" and binary[pe:pe + 4] == b"PE\0\0", "invalid PE signature")
    check(struct.unpack_from("<H", binary, pe + 4)[0] == 0x8664, "PE machine must be x86-64")
    optional = pe + 24
    check(struct.unpack_from("<H", binary, optional)[0] == 0x20B, "expected PE32+")
    check(struct.unpack_from("<H", binary, optional + 68)[0] == 10, "expected EFI application")
    check(struct.unpack_from("<II", binary, optional + 112 + 5 * 8)[1] > 0,
          "expected a PE base relocation")

    import_rva = struct.unpack_from("<I", binary, optional + 112 + 8)[0]
    if import_rva:
        section_count = struct.unpack_from("<H", binary, pe + 6)[0]
        optional_size = struct.unpack_from("<H", binary, pe + 20)[0]
        sections = optional + optional_size
        for index in range(section_count):
            _, address, size, offset = struct.unpack_from(
                "<IIII", binary, sections + index * 40 + 8)
            if address <= import_rva and import_rva + 20 <= address + size:
                start = offset + import_rva - address
                check(binary[start:start + 20] == bytes(20), "unexpected PE runtime import")
                break
        else:
            raise AssertionError("invalid PE import directory")


def fixture_disk(disk):
    with build.open_regular(disk, writable=True) as file:
        image.verify_gpt(file)
        fs = image.FreshFat32(file, image.DATA_START)
        binary = fs.allocate(BINARY)
        fs.append_to_root(image.directory_entry(b"BIN     DAT", 0x20, binary, len(BINARY)),
                          image.directory_entry(b"EMPTY   DAT", 0x20, 0))
        fs.update_free_space()


def read_root_file(disk, short_name, start=image.DATA_START):
    """Read back a short-name test fixture by following the on-disk FAT chain."""
    with build.open_regular(disk) as file:
        fs = image.FreshFat32(file, start)
        file.seek(fs.cluster_offset(fs.root))
        directory = file.read(fs.cluster_size)
        entry = next((directory[i:i + 32] for i in range(0, len(directory), 32)
                      if directory[i:i + 11] == short_name), None)
        check(entry is not None, f"missing on-disk file {short_name!r}")
        high = struct.unpack_from("<H", entry, 20)[0]
        low, remaining = struct.unpack_from("<HI", entry, 26)
        cluster = (high << 16) | low
        result = bytearray()
        while remaining:
            check(2 <= cluster < 0x0FFFFFF7, "unexpected end of FAT chain")
            file.seek(fs.cluster_offset(cluster))
            size = min(remaining, fs.cluster_size)
            result.extend(file.read(size))
            remaining -= size
            file.seek(fs.base + fs.reserved * image.SECTOR + cluster * 4)
            cluster = struct.unpack("<I", file.read(4))[0] & 0x0FFFFFFF
        return bytes(result)


def digest(disk, offset, length):
    hash_value = hashlib.sha256()
    with build.open_regular(disk) as file:
        file.seek(offset)
        while length:
            chunk = file.read(min(1024**2, length))
            check(chunk, "unexpected end of disk while hashing")
            hash_value.update(chunk)
            length -= len(chunk)
    return hash_value.hexdigest()


def esp_digest(disk):
    with build.open_regular(disk) as file:
        image.verify_gpt(file)
    return digest(disk, image.ESP_START * image.SECTOR, image.ESP_LENGTH * image.SECTOR)


def first_boot(console, work, variables):
    console.boot()
    initial_variables = build.read_regular(variables)
    console.request("screendump", filename=str(work / "vga.ppm"))
    magic, dimensions, maxval, pixels = (work / "vga.ppm").read_bytes().split(b"\n", 3)
    width, height = (int(value) for value in dimensions.split())
    check(magic == b"P6" and maxval == b"255" and len(pixels) == width * height * 3,
          "VGA did not produce an RGB framebuffer")
    check(pixels.count(b"\xff" * 3) > 100 and pixels.count(b"\0" * 3) > 10000,
          "VGA did not render the black-and-white console")
    console.execute("hElP", expected=(
        "HELP   VER   CLS   EXIT\r\nDIR [path]              CD [path]\r\n"
        "MD path                 RD empty-directory\r\nTYPE file               DEL file\r\n"
        "COPY source dest        REN source new-name\r\nECHO [text]             ECHO text > file"))
    console.keys("ver")
    raw = console.await_prompt("/")
    clean = CSI.sub(b"", raw)
    console.transcript.write(clean.decode("ascii", "replace"))
    for expected in (b"SOCI-SW Version 0.1.0", b"CPU: x86-64", b"Firmware: UEFI",
                     b"License: MIT", b"Upstream: MS-DOS v2.0"):
        check(expected in clean, f"VER missing {expected!r}")
    memory = re.search(rb"Available memory: ([0-9]+) KiB", clean)
    check(memory and 0 < int(memory[1]) < 65536, "VER reported invalid available memory")
    console.execute("cls", raw_contains=b"\x1b[2J")
    console.execute("echo editx\b", expected="edit")
    console.execute('echo "left > right"', expected='"left > right"')
    console.execute("quux", expected="Unknown command. Use HELP.")
    console.execute("cd ./../../")
    console.execute("rd /", expected="Cannot remove the root or current directory.")
    console.execute('md "Long Directory"')
    console.execute("cd longdi~1", "/Long Directory")
    console.execute('rd "/Long Directory"', "/Long Directory",
                    expected="Cannot remove the root or current directory.")
    console.execute("rd /LONGDI~1", "/Long Directory",
                    expected="Cannot remove the root or current directory.")
    console.execute("md child", "/Long Directory")
    console.execute("cd", "/Long Directory", expected="/Long Directory")
    console.execute("cd child/.", "/Long Directory/child")
    console.execute('echo first longer message > "../with space.txt"', "/Long Directory/child")
    console.execute('type "../with space.txt"', "/Long Directory/child", expected="first longer message")
    console.execute('echo durable > "../with space.txt"', "/Long Directory/child")
    console.execute('copy "../with space.txt" "../second.txt"', "/Long Directory/child")
    console.execute('copy "../with space.txt" "../WITH SPACE.TXT"', "/Long Directory/child",
                    expected="Destination already exists.")
    console.execute('ren "../second.txt" "/outside.txt"', "/Long Directory/child",
                    expected="REN requires the same parent directory.")
    console.execute('ren "../second.txt" "with space.txt"', "/Long Directory/child",
                    expected="Destination already exists.")
    console.execute('ren "../second.txt" "saved text.txt"', "/Long Directory/child")
    console.execute("cd ../..")
    console.execute('dir "Long Directory"',
                    expected="child/\r\nwith space.txt  9 bytes\r\nsaved text.txt  9 bytes")
    console.execute('rd "Long Directory"', expected="Directory is not empty.")
    console.execute('del "Long Directory"', expected="A file is required.")
    console.execute('dir "Long Directory/with space.txt"', expected="A directory is required.")
    console.execute('md "unclosed', expected="Invalid command syntax. Use HELP.")
    console.execute("md illegal:name", expected="Invalid path or argument.")
    console.execute(r"cd /EFI\BOOT", expected="Invalid path or argument.")
    console.execute("copy bin.dat bin-copy.dat")
    console.execute("copy empty.dat empty2.dat")
    console.execute("md /EFI")
    console.execute("md /EFI/BOOT")
    console.execute("echo data side > /EFI/BOOT/BOOTX64.EFI")
    console.execute("type /efi/boot/bootx64.efi", expected="data side")
    console.shutdown()
    check(build.read_regular(variables) == initial_variables,
          "the firmware variable store changed after the SOCI-SW prompt")


def second_boot(console):
    console.boot()
    console.execute('type "/Long Directory/saved text.txt"', expected="durable")
    console.execute('type "/Long Directory/with space.txt"', expected="durable")
    console.execute('type "/Long Directory/second.txt"', expected="Not found.")
    console.execute('del "/Long Directory/with space.txt"')
    console.execute('del "/Long Directory/saved text.txt"')
    console.execute('rd "/Long Directory/child"')
    console.execute('rd "/Long Directory"')
    console.execute('cd "/Long Directory"', expected="Not found.")
    console.execute("type /EFI/BOOT/BOOTX64.EFI", expected="data side")
    console.shutdown()


def test_terminal_backspace(disk, variables, transcript):
    """Use the same QEMU serial input as the default make run."""
    with build.guest(disk, variables, display="terminal", pipe_stdio=True) as process:
        fd = process.stdout.fileno()

        def wait_for_prompt(timeout):
            output = bytearray()
            deadline = time.monotonic() + timeout
            while not output.endswith(b"\r\n/> "):
                wait = max(0, deadline - time.monotonic())
                check(select.select([fd], [], [], wait)[0],
                      f"terminal prompt timed out: {output[-400:]!r}")
                chunk = os.read(fd, 4096)
                check(chunk, "QEMU closed the terminal before the prompt")
                output.extend(chunk)
            return output

        check(b"SOCI-SW Version 0.1.0" in wait_for_prompt(30),
              "terminal did not boot SOCI-SW")
        for key in (b"\x08", b"\x7f"):
            process.stdin.write(b"echo editx" + key + b"\r")
            process.stdin.flush()
            output = wait_for_prompt(8)
            check(b"\x08 \x08\r\nedit\r\n/> " in output,
                  f"serial Backspace 0x{key.hex()} did not erase the last character: {output!r}")
        process.stdin.write(b"exit\r")
        process.stdin.flush()
        check(process.wait(timeout=10) == 0, "serial EXIT did not shut down QEMU cleanly")
    transcript.write("[QEMU serial Backspace edited input and display with 0x08 and 0x7f]\n")


def test(work, transcript):
    build.build_efi()
    verify_pe()
    disk = work / "test.img"
    clone = work / "clone.img"
    variables = work / "test-vars.fd"
    build.build_image(disk)
    build.build_image(clone)
    fixture_disk(disk)
    clone_hash = digest(clone, 0, image.DISK_SIZE)
    license_text = build.read_regular(build.ROOT / "LICENSE")
    check(read_root_file(disk, b"LICENSE TXT", image.ESP_START) == license_text,
          "the EFI System Partition lacks the original license")
    expected_esp = esp_digest(disk)
    with boot_guest(work, disk, variables, transcript, "first-boot", other_disk=clone) as console:
        first_boot(console, work, variables)
    check(esp_digest(disk) == expected_esp, "the first boot altered the ESP")
    check(read_root_file(disk, b"BIN-COPYDAT") == BINARY, "binary COPY differs from source")
    check(read_root_file(disk, b"EMPTY2  DAT") == b"", "empty COPY differs from source")
    transcript.write("[GPT, ESP and runtime VARS unchanged; both copies verified byte-for-byte]\n")
    with boot_guest(work, disk, variables, transcript, "second-boot") as console:
        second_boot(console)
    check(esp_digest(disk) == expected_esp, "the second boot altered the ESP")
    check(read_root_file(disk, b"BIN-COPYDAT") == BINARY, "binary copy did not survive reboot")
    transcript.write("[GPT and ESP unchanged; data survived a new QEMU process]\n")
    test_terminal_backspace(disk, variables, transcript)

    # Keep the FAT label and contents while invalidating only the GPT identity.
    with build.open_regular(disk, writable=True) as file:
        image.write_gpt(file, data_id="00000000-0000-4000-8000-000000000001")
    expected_disk = digest(disk, 0, image.DISK_SIZE)
    with boot_guest(work, disk, variables, transcript, "wrong-data-guid",
                    other_disk=clone) as console:
        console.boot(offline=True)
        console.execute("echo blocked > /EFI/BOOT/BOOTX64.EFI",
                        expected="SOCI-SW data volume unavailable.")
        console.execute("md /blocked", expected="SOCI-SW data volume unavailable.")
        console.execute("dir", expected="SOCI-SW data volume unavailable.")
        console.shutdown()
    check(digest(disk, 0, image.DISK_SIZE) == expected_disk,
          "a guest without an identified data volume altered the disk")
    check(digest(clone, 0, image.DISK_SIZE) == clone_hash,
          "an unrelated clone was written to")
    transcript.write("[Both disks unchanged with incorrect data GUID and an unrelated clone]\n")

    with build.open_regular(disk, writable=True) as file:
        image.write_gpt(file, esp_id="00000000-0000-4000-8000-000000000002")
    expected_disk = digest(disk, 0, image.DISK_SIZE)
    with boot_guest(work, disk, variables, transcript, "wrong-boot-esp-guid") as console:
        console.boot(offline=True)
        console.execute("type /EFI/BOOT/BOOTX64.EFI", expected="SOCI-SW data volume unavailable.")
        console.execute("echo blocked > /EFI/BOOT/BOOTX64.EFI",
                        expected="SOCI-SW data volume unavailable.")
        console.shutdown()
    check(digest(disk, 0, image.DISK_SIZE) == expected_disk,
          "a guest from an unverified ESP altered the disk")
    transcript.write("[Boot from an unverified ESP was console-only]\n")
    verify_host_path_guards(work)
    transcript.write("[Symlink and multiply-linked image rejected]\nPASS\n")


def verify_host_path_guards(work):
    sentinel = work / "sentinel"
    sentinel.write_bytes(b"untouched")
    alias = work / "linked-image.img"
    for link in (os.symlink, os.link):
        link(sentinel, alias)
        try:
            with build.open_regular(alias, writable=True):
                raise AssertionError("writable image accepted a symlink or hard link")
        except ValueError:
            pass
        alias.unlink()
    check(sentinel.read_bytes() == b"untouched", "host path guard changed its test sentinel")


def main():
    report = build.BUILD / "test-results.log"
    with build.lock_build(), tempfile.TemporaryDirectory(dir=build.BUILD) as staging:
        work = Path(staging)
        log = work / report.name
        try:
            with log.open("w", encoding="utf-8") as transcript:
                try:
                    test(work, transcript)
                except (AssertionError, OSError, ValueError, subprocess.SubprocessError) as error:
                    transcript.write(f"\nFAIL: {error}\n")
                    raise SystemExit(f"SOCI-SW test failed: {error}") from error
        finally:
            log.replace(report)
            print(f"Test transcript: {report}")
    print("PASS: UEFI shell, native file operations, reboot persistence, disk isolation")


if __name__ == "__main__":
    main()
