"""Build and run SOCI-SW on project-local regular files without privileges."""

import argparse
import contextlib
import fcntl
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile

import image

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"
EFI = BUILD / "BOOTX64.EFI"
DISK = BUILD / "soci-sw.img"
FIRMWARE = Path("/usr/share/OVMF")
CODE = BUILD / "OVMF_CODE.fd"
VARS_TEMPLATE = FIRMWARE / "OVMF_VARS_4M.fd"


def ensure_build_dir():
    BUILD.mkdir(exist_ok=True)
    if not stat.S_ISDIR(BUILD.lstat().st_mode):
        raise ValueError(f"{BUILD} must be a real directory")


def check_project_path(path):
    if not path.is_relative_to(BUILD) or path.parent.resolve(strict=True) != path.parent:
        raise ValueError(f"{path} must be inside the real project build directory")


@contextlib.contextmanager
def lock_build(*, exclusive=False):
    ensure_build_dir()
    fd = os.open(BUILD, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        mode = fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH
        fcntl.flock(fd, mode | fcntl.LOCK_NB)
        current, locked = BUILD.lstat(), os.fstat(fd)
        if (current.st_dev, current.st_ino) != (locked.st_dev, locked.st_ino):
            raise ValueError("the build directory changed while acquiring its lock")
        yield
    finally:
        os.close(fd)


def open_regular(path, *, writable=False, create=False):
    """Pin and validate an inode before opening it for I/O."""
    flags = os.O_RDWR if writable else os.O_RDONLY
    if create:
        fd = os.open(path, flags | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    else:
        pinned = os.open(path, os.O_PATH | os.O_NOFOLLOW)
        try:
            info = os.fstat(pinned)
            if not stat.S_ISREG(info.st_mode) or (writable and info.st_nlink != 1):
                raise ValueError(f"{path} must be an ordinary, local file")
            fd = os.open(f"/proc/self/fd/{pinned}", flags)
        finally:
            os.close(pinned)
    return os.fdopen(fd, "r+b" if writable else "rb", buffering=0)


def read_regular(path):
    with open_regular(path) as source:
        return source.read()


def atomic_copy(source, destination):
    with tempfile.TemporaryDirectory(dir=BUILD) as staging:
        staged = Path(staging) / destination.name
        with open_regular(staged, writable=True, create=True) as output:
            output.write(read_regular(source))
        staged.replace(destination)


def build_efi():
    ensure_build_dir()
    with tempfile.TemporaryDirectory(dir=BUILD) as staging:
        obj = Path(staging) / "soci-sw.obj"
        binary = Path(staging) / EFI.name
        subprocess.run(["nasm", "-f", "win64", "-Wall", "-Werror",
                        "-w-reloc", "-I", str(ROOT / "src") + "/",
                        "-o", str(obj), str(ROOT / "src/main.asm")], check=True)
        subprocess.run(["ld", "-mi386pep", "--subsystem", "10",
                        "--entry", "efi_main", "--image-base", "0x100000",
                        "--enable-reloc-section", "--no-insert-timestamp",
                        "--strip-all", "-o", str(binary), str(obj)], check=True)
        binary.replace(EFI)


def format_project_disk(disk):
    disk.truncate((image.DATA_START + image.DATA_LENGTH) * image.SECTOR)
    image.format_fat(disk, offset=image.DATA_START, length=image.DATA_LENGTH,
                     label="SOCI-SW", volume_id="534f4349", hidden=image.DATA_START)
    disk.truncate(image.DISK_SIZE)
    image.write_gpt(disk)


def install_esp(disk, esp):
    image.verify_gpt(disk)
    offset = image.ESP_START * image.SECTOR
    esp.seek(0)
    while block := esp.read(1024**2):
        disk.seek(offset)
        if disk.read(len(block)) != block:
            disk.seek(offset)
            if disk.write(block) != len(block):
                raise OSError("short write while installing the EFI System Partition")
        offset += len(block)
    os.fsync(disk.fileno())


def build_image(destination=DISK):
    ensure_build_dir()
    check_project_path(destination)
    with tempfile.TemporaryDirectory(dir=BUILD) as staging:
        staged = Path(staging)
        with open_regular(staged / "esp.img", writable=True, create=True) as esp:
            esp.truncate(image.ESP_LENGTH * image.SECTOR)
            image.format_fat(esp, offset=0, length=image.ESP_LENGTH,
                             label="SOCI-EFI", volume_id="534f4345", hidden=image.ESP_START)
            image.populate_esp(esp, read_regular(EFI), read_regular(ROOT / "LICENSE"))
            try:
                disk = open_regular(destination, writable=True)
            except FileNotFoundError:
                new = staged / "disk.img"
                with open_regular(new, writable=True, create=True) as disk:
                    format_project_disk(disk)
                    install_esp(disk, esp)
                # Atomic publication without replacing a concurrent image or link.
                os.link(new, destination, follow_symlinks=False)
                new.unlink()
            else:
                with disk:
                    fcntl.flock(disk, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    install_esp(disk, esp)


def initialize_firmware(variables):
    if not CODE.exists():
        atomic_copy(FIRMWARE / "OVMF_CODE_4M.fd", CODE)
    if not variables.exists():
        with tempfile.TemporaryDirectory(dir=BUILD) as staging:
            initial = Path(staging) / variables.name
            with open_regular(initial, writable=True, create=True) as file:
                file.write(read_regular(VARS_TEMPLATE))
            os.link(initial, variables, follow_symlinks=False)
            initial.unlink()


@contextlib.contextmanager
def guest(disk_path, variables, *, display="none", serial=None, qmp=False,
          pipe_stdio=False, other_disk=None):
    ensure_build_dir()
    disks = (disk_path, other_disk) if other_disk else (disk_path,)
    paths = (CODE, variables, *disks)
    for path in paths:
        check_project_path(path)
    if serial:
        check_project_path(serial)
    initialize_firmware(variables)
    with contextlib.ExitStack() as stack:
        files = [stack.enter_context(open_regular(path, writable=index != 0))
                 for index, path in enumerate(paths)]
        for file in files[1:]:
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        command = ["qemu-system-x86_64", "-machine", "q35,accel=tcg", "-cpu", "qemu64",
                   "-smp", "1", "-m", "64M", "-nodefaults", "-nic", "none",
                   "-vga", "std", "-monitor", "none", "-parallel", "none"]
        fds = []
        for index, file in enumerate(files, 1):
            fd = file.fileno()
            fds.append(fd)
            command += ["-add-fd", f"fd={fd},set={index}"]
            if file.writable():
                # QEMU opens both access modes at different initialization steps.
                readonly = os.open(f"/proc/self/fd/{fd}", os.O_RDONLY)
                stack.callback(os.close, readonly)
                fds.append(readonly)
                command += ["-add-fd", f"fd={readonly},set={index}"]
        command += [
            "-drive", "if=pflash,unit=0,format=raw,readonly=on,file=/dev/fdset/1",
            "-drive", "if=pflash,unit=1,format=raw,file=/dev/fdset/2",
            "-display", "none" if display == "terminal" else display,
        ]
        for port, _ in enumerate(disks):
            drive = f"soci{port}"
            command += [
                "-drive", f"if=none,id={drive},format=raw,file=/dev/fdset/{port + 3}",
                "-device", f"ide-hd,drive={drive},bus=ide.{port},bootindex={port + 1}",
            ]
        serial_config = "stdio" if display == "terminal" else "none"
        if serial:
            log = stack.enter_context(open_regular(serial, writable=True, create=True))
            fds.append(log.fileno())
            serial_config = f"file:/proc/self/fd/{log.fileno()}"
        command += ["-serial", serial_config]
        if qmp:
            command += ["-qmp", "stdio"]
        pipes = {}
        if qmp or pipe_stdio:
            pipes = {"stdin": subprocess.PIPE, "stdout": subprocess.PIPE}
        with subprocess.Popen(command, cwd=BUILD, pass_fds=fds, **pipes) as process:
            try:
                yield process
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=("build", "image", "run", "clean"))
    parser.add_argument("--display", choices=("terminal", "gtk"), default="terminal")
    args = parser.parse_args()
    cleaning = args.target == "clean"
    if cleaning and not BUILD.exists() and not BUILD.is_symlink():
        return
    with lock_build(exclusive=cleaning):
        if cleaning:
            shutil.rmtree(BUILD)
            return
        build_efi()
        if args.target in ("image", "run"):
            build_image()
            print(DISK, flush=True)
        if args.target == "run":
            with guest(DISK, BUILD / "OVMF_VARS.fd", display=args.display) as process:
                if process.wait():
                    raise SystemExit(process.returncode)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        raise SystemExit(f"SOCI-SW: {error}") from error
