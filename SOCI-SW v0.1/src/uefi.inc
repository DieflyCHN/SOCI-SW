; UEFI 2.10 x64 layouts. Method offsets include the protocol's leading fields.
%define ST_CON_IN       48
%define ST_CON_OUT      64
%define ST_RUNTIME      88
%define ST_BOOT         96
%define IN_READ          8
%define IN_WAIT         16
%define SCAN_DELETE      8
%define OUT_STRING       8
%define OUT_ATTRIBUTE   40
%define OUT_CLEAR       48
%define BS_MEMORY_MAP   56
%define BS_FREE_POOL    72
%define BS_WAIT_EVENT   96
%define BS_HANDLE_PROTO 152
%define BS_WATCHDOG     256
%define BS_LOCATE_HANDLES 312
%define RT_RESET        104
%define IMAGE_DEVICE    24
%define SFS_OPEN_VOLUME  8
%define FILE_OPEN        8
%define FILE_CLOSE      16
%define FILE_DELETE     24
%define FILE_READ       32
%define FILE_WRITE      40
%define FILE_GET_INFO   64
%define FILE_SET_INFO   72
%define FILE_FLUSH      80
%define INFO_SIZE        0
%define INFO_FILE_SIZE   8
%define INFO_ATTRIBUTE  72
%define INFO_NAME       80
%define ATTR_DIRECTORY  0x10
%define MODE_READ       1
%define MODE_WRITE      2
%define MODE_RW         3
%define MODE_CREATE_RW  0x8000000000000003
%define EFI_ERROR(n)    (0x8000000000000000 | n)
%define EFI_INVALID     EFI_ERROR(2)
%define EFI_DEVICE_ERR  EFI_ERROR(7)
%define EFI_WRITE_PROTECTED EFI_ERROR(8)
%define EFI_NOT_FOUND   EFI_ERROR(14)
%define EFI_DENIED      EFI_ERROR(15)
%define EFI_NOT_READY   EFI_ERROR(6)

%define LINE_CAP 1024
%define PATH_CAP 512
%define INFO_CAP 1024
%define COPY_CAP 16384

; Every non-leaf function reserves shadow space and aligns RSP before calls.
; At most five register/stack parameters are used by the firmware methods here.
%macro frame 0
    sub rsp, 40
%endmacro

%macro unframe 0
    add rsp, 40
    ret
%endmacro

; Command-level statuses outside the firmware's standard warning set.
%define ERR_EXISTS      0x100
%define ERR_EXPECT_DIR  0x101
%define ERR_EXPECT_FILE 0x102
%define ERR_NOT_EMPTY   0x103
%define ERR_CURRENT_DIR 0x104
%define ERR_VOLUME      0x105
%define ERR_SYNTAX      0x106
%define ERR_REN_PARENT  0x107

; EFI_PARTITION_INFO_PROTOCOL and EFI_BLOCK_IO_MEDIA.
%define PART_TYPE          4
%define PART_SYSTEM        8
%define PART_GPT          16
%define BLOCK_IO_MEDIA     8
%define MEDIA_ID           0
%define MEDIA_PRESENT      5
%define MEDIA_LOGICAL      6
%define MEDIA_READ_ONLY    7

; Device path headers, encoded as little-endian type/subtype pairs.
%define DP_HARDWARE_VENDOR  0x0401
%define DP_MESSAGING_VENDOR 0x0a03
%define DP_HARD_DRIVE       0x0104
%define DP_HD_SIZE          42
%define DP_END_ENTIRE       0x0004ff7f
%define DEVICE_PATH_CAP     4096
