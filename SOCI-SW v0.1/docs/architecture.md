# Phase I 架构

## 入口与调用约定

`src/main.asm` 由 OVMF 经 `/EFI/BOOT/BOOTX64.EFI` 加载。NASM 汇编为 x64 COFF，GNU ld 生成 PE32+ EFI 应用。目标映像的代码、常量与静态缓冲区都来自 `src/`。映像包含用于 UEFI 装载的 DIR64 重定位，时间戳固定为零。

UEFI 固件提供平坦地址空间和 Boot Services。固件调用按 x64 ABI 传递参数，调用者分配 32 字节影子空间及必要的栈参数，保证调用前的 16 字节栈对齐。入口停用启动看门狗。程序通过 Simple Text Input 等待键盘事件，经 Simple Text Output 输出文本。默认运行模式使用 OVMF 的串行控制台镜像，虚拟机仍配备 Standard VGA 和 PS/2 键盘。它保留启动服务直至通过 `ResetSystem(EfiResetShutdown)` 关机。`VER` 汇总当前 UEFI 内存图中 `EfiConventionalMemory` 的页数。

`src/shell.asm` 按长度匹配经大小写转换的命令字，调用表中的内部命令。命令解释器使用独立的参数解析和路径规范化。对用户保留 FAT 目录名的实际拼写和 `/`。仅在调用文件协议时将路径转换为 UTF-16 和 UEFI 的分隔符。

## 镜像布局

镜像使用 512 字节逻辑扇区和 GPT 主、备份表。两分区都是 FAT32。

| 分区 | 起始 LBA | 扇区数 | 用途 |
| --- | ---: | ---: | --- |
| EFI System Partition | 2048 | 131072 | `/EFI/BOOT/BOOTX64.EFI`、`/LICENSE.TXT`。 |
| SOCI-SW DATA | 133120 | 1961984 | 用户文件和目录，FAT 卷标 `SOCI-SW`。 |

卷发现遍历 Simple File System 句柄。SOCI-SW 要求关联的 Partition Information 显示为非系统 GPT 分区，并同时匹配类型 GUID `5ad9b624-cbfe-4814-9c18-2d1824476540` 和实例 GUID `c8072f6d-a97c-4ab7-885b-fab9e9995748`，且拒绝加载当前程序的设备。零个匹配或多个匹配时，控制台仍可使用，文件命令不可用。FAT 卷标用于显示和诊断。所有文件打开操作都以唯一匹配卷的根句柄为起点。

`src/files.asm` 使用文件协议的目录读取、删除、`GetInfo` 和 `SetInfo`。目录检查以 FAT 实际长文件名为准，防止通过 8.3 别名删除当前目录。复制按 16 KiB 分块并检查短写。新建文件写入失败时尝试删除不完整目标。文本写入、复制和改名在返回提示符前执行刷新并关闭文件。

## 宿主机边界

构建脚本在项目目录中创建普通文件并以用户身份运行。格式化工具只接收新建镜像的继承文件描述符。QEMU 使用由宿主脚本校验并打开的项目文件描述符，虚拟磁盘以 RAW 格式连接到 Q35 的 AHCI 控制器。OVMF CODE 只读，每个运行或测试环境使用各自的可写 VARS 副本。构建不会挂载分区或修改宿主机启动配置。

[UEFI 2.10 启动服务](https://uefi.org/specs/UEFI/2.10/07_Services_Boot_Services.html) · [UEFI 2.10 介质访问协议](https://uefi.org/specs/UEFI/2.10/13_Protocols_Media_Access.html)
