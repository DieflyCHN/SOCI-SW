# Phase I 验收记录

2026-12-01 在 Debian 13.8（x86-64，普通用户 UID 1000）执行。工具为 NASM 2.16.03、GNU Binutils 2.44、dosfstools 4.2、QEMU 10.0.13 和 OVMF 2025.02。QEMU 使用 Q35、单核、64 MiB 和 Standard VGA。

| 检查 | 实测结果 |
| --- | --- |
| `make clean`、`make`、`make image` | 从空构建目录成功生成 PE32+ 和 1 GiB RAW 镜像。两次独立构建得到逐字节相同的 EFI 程序及空白 RAW 镜像。PE 机器类型为 x86-64，子系统为 EFI Application，包含 DIR64 重定位，导入表为空。 |
| GPT 与 FAT32 | `sfdisk --verify` 检查通过。逐个提取普通镜像中的两个分区，以 `fsck.fat -n` 检查，均通过。测试从 ESP 读取 `LICENSE.TXT` 并与仓库原始许可证逐字节比较。 |
| 启动与控制台 | OVMF 成功启动。Standard VGA 帧缓冲包含黑底白字，QEMU 虚拟键盘可提交命令和退格。`HELP`、`VER`、`CLS`、`ECHO` 与 `EXIT` 通过。`VER` 在该次运行报告 12,368 KiB 的 UEFI 常规内存。 |
| DOS 文件命令 | `DIR`、`CD`、`MD`、`RD`、`TYPE`、`COPY`、`DEL`、`REN` 和 `ECHO > file` 通过。覆盖写入会截断旧尾部。65,792 字节二进制和空文件的副本逐字节一致。测试还覆盖绝对及相对路径、双引号、FAT 8.3 别名、重名、非法路径，以及对根目录、当前目录和非空目录的删除保护。 |
| 重启持久性 | 通过 `EXIT` 结束第一个 QEMU 进程，再用同一镜像启动新进程。文本、改名结果和二进制复制结果均保留。使用默认 `make run` 另外执行两次启动，第二次重建 ESP 后仍读到第一次写入的文件。 |
| 磁盘隔离 | 在数据分区写入同名 `/EFI/BOOT/BOOTX64.EFI` 后，ESP 的 SHA-256 和 GPT 内容在两个 QEMU 进程运行前后保持一致。改变 GPT 数据分区实例 GUID 并保留原 FAT 卷标后，第三次启动拒绝文件操作，完整 1 GiB 镜像的 SHA-256 保持一致。宿主路径检查拒绝可写镜像使用符号链接及多重硬链接。 |
| GTK 窗口 | 当前执行环境的 GTK 显示初始化失败。默认终端运行、QEMU 虚拟键盘以及 Standard VGA 帧缓冲均已实测。 |

`make test` 最终通过，完整交互记录由构建生成在 `build/test-results.log`。自动测试使用临时项目镜像，常用镜像为 `build/soci-sw.img`。
