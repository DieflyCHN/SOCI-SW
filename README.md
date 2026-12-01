# SOCI-SW 0.1.0

> Turning MS-DOS upside down. (Literally)

<img width="150" height="150" align="left" style="float: left; margin: 0 10px 0 0;" alt="MS-DOS logo" src="./logo-soci.png">   

SOCI-SW Phase I 是从 MS-DOS v2.0 源码移植而来的实验性 DOS 系统。目标程序使用 NASM 实现，在 x86-64 UEFI 下直接执行。它提供 DOS 风格的交互命令，并通过 FAT32 数据卷持久保存文件和目录。

## 在 Debian 13 上构建和运行

安装或准备以下软件包。构建、镜像生成和测试均以普通用户运行。

- `make`、`nasm`、`binutils`、`python3`
- `dosfstools`（使用 `/usr/sbin/mkfs.fat`）
- `qemu-system-x86`、`ovmf`。GTK 窗口模式另需 `qemu-system-gui` 和图形桌面。

| 命令 | 结果 |
| --- | --- |
| `make` | 生成 `build/BOOTX64.EFI`。 |
| `make image` | 创建或更新 `build/soci-sw.img` 的启动分区。现有镜像的 SOCI-SW 数据分区保持原样。 |
| `make run` | 启动 QEMU，将 OVMF 控制台镜像到当前终端。使用 `make run QEMU_DISPLAY=gtk` 打开 Standard VGA 窗口。 |
| `make test` | 使用独立镜像和变量存储进行无窗口 QEMU 测试。测试记录写入 `build/test-results.log`。 |
| `make clean` | 删除 `build/`，包括虚拟磁盘中已保存的文件和本次测试记录。 |

QEMU 使用 Q35、单核 x86-64、64 MiB 内存、OVMF、Standard VGA、虚拟键盘及 1 GiB RAW 磁盘。首次运行使用项目内的 OVMF CODE 和 VARS 副本。使用 `EXIT` 正常关闭虚拟机。再次执行 `make run` 会启动同一虚拟磁盘，保留从命令行写入的数据。

## 命令

| 命令 | 功能 |
| --- | --- |
| `HELP`、`VER`、`CLS`、`EXIT` | 显示帮助、查看版本、清屏、关闭虚拟机。 |
| `DIR [path]`、`CD [path]` | 列出目录、切换目录。省略路径时，`DIR` 列出当前目录，`CD` 显示当前路径。 |
| `MD path`、`RD path` | 创建单级目录、删除空目录。 |
| `TYPE file`、`DEL file` | 显示文本文件、删除文件。 |
| `COPY source destination` | 逐字节复制文件。目标必须是新文件名。 |
| `REN source new-name` | 在同一父目录内将文件改名为新的文件名。只给文件名时，以源文件所在目录为基准。 |
| `ECHO [text]`、`ECHO text > file` | 输出文本，或创建、覆盖文本文件。重定向会写入 CRLF。 |

命令名不区分大小写。路径使用 `/`，支持绝对路径、相对路径、`.` 和 `..`。用双引号包裹带空格的路径。示例可在启动后的 `/>` 提示符逐行输入。

```text
MD notes
CD notes
ECHO First boot > "my note.txt"
TYPE "my note.txt"
EXIT
```

重新运行后可执行 `TYPE "/notes/my note.txt"` 验证内容。

Phase I 的输入限可打印 ASCII，每行最多 1023 个字符，规范化路径最多 511 个字符。已存在的目标会使 `COPY` 和 `REN` 失败，`REN` 也不支持只变更大小写。`TYPE` 适用于文本，按 ASCII 显示内容，用点代替其他非打印字节。`COPY` 可无损处理二进制文件。覆盖写入遇到掉电或介质错误时，FAT32 无法保证回滚。

## 项目结构

| 位置 | 内容 |
| --- | --- |
| `src/` | UEFI 入口、控制台、DOS 内建命令、文件服务及 ABI 常量。 |
| `tools/` | 宿主侧的构建、GPT/FAT32 镜像生成和 QEMU 测试。 |
| `docs/` | [上游模块分析](docs/upstream.md)、[运行时与磁盘设计](docs/architecture.md)、[Phase I 验收记录](docs/test-results.md)。 |
| `v2.0/` | 微软公开的 MS-DOS v2.0 参考源码和历史二进制。 |
| `v1.25/`、`v4.0/`、`v4.0-ozzie/` | 仓库中已有的其他历史版本。 |

仅在项目内的普通镜像文件中运行。QEMU 的磁盘及 OVMF 变量副本均位于 `build/`，网络、音频和目录共享均未启用。运行时只允许通过已识别的数据卷句柄打开文件。

SOCI-SW 采用 [MIT 许可证](LICENSE)。根目录原始许可证原样保留，构建镜像的 EFI System Partition 包含相同的 `LICENSE.TXT`。

[微软 MS-DOS v2.0 源码](https://github.com/microsoft/MS-DOS/tree/main/v2.0)
