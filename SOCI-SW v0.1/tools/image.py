"""Create the project's GPT and populate a freshly formatted FAT32 image."""

import os
import stat
import struct
import subprocess
import uuid
import zlib

SECTOR = 512
DISK_SIZE = 1024**3
SECTORS = DISK_SIZE // SECTOR
ESP_START, ESP_LENGTH = 2048, 131072
DATA_START, DATA_LENGTH = ESP_START + ESP_LENGTH, SECTORS - ESP_START * 2 - ESP_LENGTH

DISK_ID = "c003d00a-444e-4813-aae7-48d2ded116f7"
ESP_TYPE = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
ESP_ID = "1434bb5b-ded2-49e3-8fea-8119747b86f7"
DATA_TYPE = "5ad9b624-cbfe-4814-9c18-2d1824476540"
DATA_ID = "c8072f6d-a97c-4ab7-885b-fab9e9995748"


def guid(value):
    return uuid.UUID(value).bytes_le


def gpt_records(data_id=DATA_ID, *, esp_id=ESP_ID):
    """Produce the protective MBR, both partition arrays and their headers."""
    mbr = bytearray(SECTOR)
    struct.pack_into("<B3sB3sII", mbr, 446, 0, b"\0\x02\0", 0xEE, b"\xff" * 3,
                     1, SECTORS - 1)
    mbr[510:] = b"\x55\xaa"
    entries = bytearray(128 * 128)
    partitions = (
        (ESP_TYPE, esp_id, ESP_START, ESP_LENGTH, "EFI System Partition"),
        (DATA_TYPE, data_id, DATA_START, DATA_LENGTH, "SOCI-SW DATA"),
    )
    for index, (kind, identity, start, length, name) in enumerate(partitions):
        struct.pack_into("<16s16sQQQ72s", entries, index * 128,
                         guid(kind), guid(identity), start, start + length - 1,
                         0, name.encode("utf-16le"))
    array_sectors = len(entries) // SECTOR
    end = SECTORS - 1

    def header(here, other, array):
        result = bytearray(SECTOR)
        struct.pack_into("<8sIIIIQQQQ16sQIII", result, 0, b"EFI PART", 0x10000,
                         92, 0, 0, here, other, 2 + array_sectors,
                         end - array_sectors - 1, guid(DISK_ID), array, 128, 128,
                         zlib.crc32(entries))
        struct.pack_into("<I", result, 16, zlib.crc32(result[:92]))
        return result

    return ((0, mbr), (1, header(1, end, 2)), (2, entries),
            (end - array_sectors, entries),
            (end, header(end, 1, end - array_sectors)))


def write_gpt(disk, data_id=DATA_ID, *, esp_id=ESP_ID):
    for sector, record in gpt_records(data_id, esp_id=esp_id):
        disk.seek(sector * SECTOR)
        disk.write(record)


def verify_gpt(disk):
    if os.fstat(disk.fileno()).st_size != DISK_SIZE:
        raise ValueError("unexpected disk image size")
    for sector, record in gpt_records():
        disk.seek(sector * SECTOR)
        if disk.read(len(record)) != record:
            raise ValueError("unexpected GPT layout in existing image")


def format_fat(file, *, offset, length, label, volume_id, hidden):
    # The inherited descriptor pins an already opened project regular file.
    fd = file.fileno()
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        raise ValueError("FAT formatting requires a regular image file")
    cmd = ["/usr/sbin/mkfs.fat", "--invariant", "-F", "32", "-S", str(SECTOR),
           "-s", "1" if length == ESP_LENGTH else "8", "-n", label,
           "-i", volume_id, "-h", str(hidden), f"--offset={offset}",
           f"/proc/self/fd/{fd}", str(length * SECTOR // 1024)]
    subprocess.run(cmd, check=True, pass_fds=(fd,), stdout=subprocess.DEVNULL)


def directory_entry(short_name, attributes, cluster, size=0):
    entry = bytearray(32)
    struct.pack_into("<11sB", entry, 0, short_name, attributes)
    struct.pack_into("<H", entry, 16, 33)  # 1980-01-01 creation date
    struct.pack_into("<H", entry, 18, 33)
    struct.pack_into("<H", entry, 20, cluster >> 16)
    struct.pack_into("<H", entry, 24, 33)
    struct.pack_into("<HI", entry, 26, cluster & 0xFFFF, size)
    return entry


class FreshFat32:
    """Only add fixed 8.3 entries to a disk formatted by format_fat."""

    def __init__(self, file, start):
        self.file = file
        self.base = start * SECTOR
        file.seek(self.base)
        bpb = file.read(SECTOR)
        self.cluster_size = bpb[13] * SECTOR
        self.reserved = struct.unpack_from("<H", bpb, 14)[0]
        self.fats = bpb[16]
        self.fat_sectors = struct.unpack_from("<I", bpb, 36)[0]
        self.root = struct.unpack_from("<I", bpb, 44)[0]
        self.info = struct.unpack_from("<H", bpb, 48)[0]
        self.backup = struct.unpack_from("<H", bpb, 50)[0]
        if (bpb[82:90] != b"FAT32   " or self.root != 2 or self.fats != 2
                or bpb[510:] != b"\x55\xaa"):
            raise ValueError("unexpected FAT32 layout on freshly formatted image")
        self.next_cluster = 3

    def cluster_offset(self, cluster):
        return (self.base + (self.reserved + self.fats * self.fat_sectors) * SECTOR
                + (cluster - 2) * self.cluster_size)

    def reserve_clusters(self, size):
        start = self.next_cluster
        length = max(1, (size + self.cluster_size - 1) // self.cluster_size)
        self.next_cluster += length
        end = self.next_cluster
        chain = struct.pack(f"<{length}I", *range(start + 1, end), 0x0FFFFFFF)
        for index in range(self.fats):
            offset = self.base + (self.reserved + index * self.fat_sectors) * SECTOR
            self.file.seek(offset + start * 4)
            self.file.write(chain)
        return start

    def allocate(self, content):
        start = self.reserve_clusters(len(content))
        length = self.next_cluster - start
        self.file.seek(self.cluster_offset(start))
        self.file.write(content.ljust(length * self.cluster_size, b"\0"))
        return start

    def append_to_root(self, *entries):
        offset = self.cluster_offset(self.root)
        self.file.seek(offset)
        record = self.file.read(self.cluster_size)
        for index in range(0, self.cluster_size, 32):
            if record[index] == 0:
                break
        else:
            raise ValueError("fresh FAT32 root directory is full")
        if index + len(entries) * 32 >= self.cluster_size:
            raise ValueError("new entries do not fit root directory")
        self.file.seek(offset + index)
        self.file.write(b"".join(entries))

    def update_free_space(self):
        for sector in (self.info, self.backup + self.info):
            offset = self.base + sector * SECTOR
            self.file.seek(offset + 488)
            original_free, _ = struct.unpack("<II", self.file.read(8))
            remaining = original_free - (self.next_cluster - 3)
            self.file.seek(offset + 488)
            self.file.write(struct.pack("<II", remaining, self.next_cluster))


def populate_esp(file, efi_binary, license_text):
    fs = FreshFat32(file, 0)
    efi_dir = fs.next_cluster
    boot_dir = efi_dir + 1
    fs.allocate(b"".join((
        directory_entry(b".          ", 0x10, efi_dir),
        directory_entry(b"..         ", 0x10, 0),
        directory_entry(b"BOOT       ", 0x10, boot_dir),
    )))
    executable = boot_dir + 1
    fs.allocate(b"".join((
        directory_entry(b".          ", 0x10, boot_dir),
        directory_entry(b"..         ", 0x10, efi_dir),
        directory_entry(b"BOOTX64 EFI", 0x20, executable, len(efi_binary)),
    )))
    fs.allocate(efi_binary)
    license_cluster = fs.allocate(license_text)
    fs.append_to_root(directory_entry(b"EFI        ", 0x10, efi_dir),
                      directory_entry(b"LICENSE TXT", 0x20, license_cluster,
                                      len(license_text)))
    fs.update_free_space()
