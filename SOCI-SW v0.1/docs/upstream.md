# 从 MS-DOS v2.0 到 SOCI-SW

开发基线是工作区已有的微软 MIT 源码发布版。`v2.0/source/DOSLINK` 和 `COMLINK` 分别给出了 DOS 内核及 `COMMAND.COM` 的链接组成。`v2.0/source/README.txt` 的发行说明还将 OEM BIOS、工具和文档分开。Phase I 保留这些参考文件及根目录 `LICENSE`。历史版本不参与目标构建。

| 原始模块 | Phase I 决定 |
| --- | --- |
| `COMMAND`、`RUCODE`、`RDATA`、`INIT`、`UINIT`、`COMSEG` | 保留初始化后持续读取并执行命令的组织方式。常驻段、可覆盖段、重载校验、环境块和中断向量移出运行时，统一使用 UEFI 加载的 64 位映像。 |
| `TCODE`、`TDATA` | 移植 `FNDCOM`/`FINDCOM` 和 `COMTAB` 的逐条匹配与内部命令调用流程。新表使用长度、参数数量和映像内相对处理程序偏移，查表前对命令字转换 ASCII 大写。 |
| `TCODE2`–`TCODE5`、`TUCODE`、`TSPC`、`CPARSE` | 改写所需命令和分词，保留内建命令、当前目录与独立的参数解析，新增带引号的长文件名。批处理、外部命令、驱动器切换、通配符、DOS 参数开关及管道移出运行时。 |
| `COPY`、`COPYPROC` | 移植 `DOCOPY`/`FLSHFIL` 的基于句柄的分块二进制复制流程，保留 EOF 和短写检查。改用 UEFI 文件接口，省去 ASCII/设备模式和瞬态程序区，失败时清理新建的目标。 |
| `DIRCALL`、`DIR` | 保留路径与当前目录、目录枚举、文件/目录操作互相独立的结构。`$MKDIR`、`$CHDIR`、`$RMDIR` 使用 File Protocol 重写。 |
| `DISK`、`FAT`、`BUF`、`DEV`、`ROM`、`SKELIO`、`SYSINIT` | UEFI 接管介质驱动、GPT、FAT32、控制台及启动初始化。DOS BPB、磁盘缓冲、传统 BIOS、安装/重置驱动逻辑移出运行时。 |
| `STRIN`、`STDBUF`、`STDIO`、`STDCALL`、`STDCTRLC` | 移植 `STRIN` 的缓冲输入、退格和 CR 提交。字符输入、输出与清屏改为 UEFI Simple Text Input/Output，DOS 行编辑模板和中断处理移出运行时。 |
| `MSDOS`、`MSHEAD`、`MSDATA`、`MSCODE`、`MSINIT`、`SYSCALL`、`XENIX`、`XENIX2`、`FCB`、`STDFCB`、`GETSET`、`TIME`、`ALLOC`、`EXEC`、`STDPROC`、`MISC`、`DOSMES` | 重建入口及文件服务边界。DOS 中断分发表、FCB、PSP、段分配、时钟调用、程序加载和兼容状态移出运行时。 |
| `DOSSYM`、`DEVSYM`、`DOSMAC`、`DOSSEG`、`STDSW`、`COMEQU`、`COMSW`（含 v2.11 变体） | 由 NASM 中的 UEFI x64 常量和结构布局取代，历史 MASM 宏和链接脚本留作参考。 |
| `FORMAT`、`SYS`、`DISKCOPY`、`CHKDSK`、`RECOVER`、`DEBUG`、`EDLIN`、`EXE2BIN`、`FC`、`FIND`、`MORE`、`PRINT`、`SORT`、`PROFIL` 及各自辅助模块，其他文档和二进制 | 保存在上游目录供参考，从 Phase I 的构建和发行镜像中排除。镜像在宿主侧生成。 |

新增文件标明源自上游的流程。运行时拆为 UEFI 入口/卷发现、控制台、命令解释和文件服务，共同链接到 `BOOTX64.EFI`。GPT 数据卷和 EFI System Partition 分离。

[微软 MS-DOS v2.0 源码](https://github.com/microsoft/MS-DOS/tree/main/v2.0/source) · [UEFI 2.10 Media Access](https://uefi.org/specs/UEFI/2.10/13_Protocols_Media_Access.html)
