; SPDX-License-Identifier: MIT
; SOCI-SW 0.1.0, a native x86-64 port of selected MS-DOS v2.0 behavior.
bits 64
default rel

%include "uefi.inc"

section .text
global efi_main
efi_main:
    frame
    cld
    mov [image_handle], rcx
    mov [system_table], rdx
    mov rax, [rdx + ST_BOOT]
    mov [boot_services], rax
    mov rax, [rdx + ST_CON_IN]
    mov [con_in], rax
    mov rax, [rdx + ST_CON_OUT]
    mov [con_out], rax

    mov rcx, rax
    mov edx, 0x0f
    call [rcx + OUT_ATTRIBUTE]
    mov rax, [boot_services]
    xor ecx, ecx
    xor edx, edx
    xor r8d, r8d
    xor r9d, r9d
    call [rax + BS_WATCHDOG]
    call clear_screen
    lea rcx, [banner]
    call print_ascii
    call mount_data
    test rax, rax
    jz .mounted
    lea rcx, [data_offline]
    call print_ascii
    jmp .prompt
.mounted:
    cmp byte [data_read_only], 0
    je .prompt
    lea rcx, [data_read_only_banner]
    call print_ascii
.prompt:
    lea rcx, [cwd]
    call print_ascii
    lea rcx, [prompt_end]
    call print_ascii
    call read_line
    test rax, rax
    jnz .input_failed
    call dispatch
    jmp .prompt
.input_failed:
    call report_status
    call command_exit
    mov rax, EFI_DEVICE_ERR
    unframe

; Locate one designated data partition on the same media as the verified ESP.
; A direct chainload from other media cannot authorize filesystem access.
mount_data:
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    sub rsp, 48
    mov rax, [boot_services]
    mov rcx, [image_handle]
    lea rdx, [loaded_image_guid]
    lea r8, [protocol]
    call [rax + BS_HANDLE_PROTO]
    test rax, rax
    jnz .done
    mov rax, [protocol]
    test rax, rax
    jz .missing
    mov rcx, [rax + IMAGE_DEVICE]
    lea rdx, [esp_guids]
    mov r8d, 1                      ; System partition
    call partition_identity
    test rax, rax
    jz .missing
    mov r12, rax
    mov r13, rdx
    mov [data_read_only], r8b

    mov rax, [boot_services]
    mov ecx, 2                      ; ByProtocol
    lea rdx, [sfs_guid]
    xor r8d, r8d
    lea r9, [handle_count]
    lea r10, [handles]
    mov [rsp + 32], r10
    call [rax + BS_LOCATE_HANDLES]
    test rax, rax
    jnz .done
    mov rsi, [handles]
    mov rdi, [handle_count]
    xor ebx, ebx
.scan:
    test rdi, rdi
    jz .scanned
    mov rcx, [rsi]
    lea rdx, [data_guids]
    xor r8d, r8d                     ; Non-system partition
    call partition_identity
    test rax, rax
    jz .next
    cmp rdx, r13
    jne .next
    mov rcx, rax
    mov rdx, r12
    mov r8, r13
    call bytes_equal
    test eax, eax
    jz .next
    test rbx, rbx
    jnz .ambiguous
    mov rbx, [rsi]
.next:
    add rsi, 8
    dec rdi
    jmp .scan
.ambiguous:
    xor ebx, ebx
.scanned:
    mov rcx, [handles]
    mov rax, [boot_services]
    call [rax + BS_FREE_POOL]
    test rbx, rbx
    jz .missing

    mov rax, [boot_services]
    mov rcx, rbx
    lea rdx, [block_io_guid]
    lea r8, [data_block_io]
    call [rax + BS_HANDLE_PROTO]
    test rax, rax
    jnz .done
    mov rax, [data_block_io]
    test rax, rax
    jz .missing
    mov rdx, [rax + BLOCK_IO_MEDIA]
    test rdx, rdx
    jz .missing
    cmp byte [rdx + MEDIA_PRESENT], 1
    jne .missing
    cmp byte [rdx + MEDIA_LOGICAL], 1
    jne .missing
    mov ecx, [rdx + MEDIA_ID]
    mov al, [rdx + MEDIA_READ_ONLY]
    or [data_read_only], al
    mov [data_media_id], ecx

    mov rax, [boot_services]
    mov rcx, rbx
    lea rdx, [sfs_guid]
    lea r8, [protocol]
    call [rax + BS_HANDLE_PROTO]
    test rax, rax
    jnz .done
    mov rcx, [protocol]
    test rcx, rcx
    jz .missing
    lea rdx, [data_root]
    call [rcx + SFS_OPEN_VOLUME]
    test rax, rax
    jnz .clear_root
    cmp qword [data_root], 0
    jne .done
.missing:
    mov rax, EFI_NOT_FOUND
.clear_root:
    mov qword [data_root], 0
.done:
    add rsp, 48
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret

; RCX = partition handle, RDX = expected GPT type and instance GUIDs,
; R8B = expected System flag. Return the parent device-path prefix in RAX/RDX
; and a read-only flag in R8B for vendor-backed or other virtual media paths.
; A zero RAX means the identity or device path cannot be verified.
partition_identity:
    push rbx
    push rsi
    push rdi
    push r12
    frame
    test rcx, rcx
    jz .invalid
    mov rbx, rcx
    mov rsi, rdx
    movzx edi, r8b
    mov rax, [boot_services]
    lea rdx, [partition_guid]
    lea r8, [protocol]
    call [rax + BS_HANDLE_PROTO]
    test rax, rax
    jnz .invalid
    mov r12, [protocol]
    test r12, r12
    jz .invalid
    cmp dword [r12 + PART_TYPE], 2   ; GPT partition
    jne .invalid
    cmp byte [r12 + PART_SYSTEM], dil
    jne .invalid
    mov rcx, rsi
    lea rdx, [r12 + PART_GPT]
    mov r8d, 32
    call bytes_equal
    test eax, eax
    jz .invalid

    mov rax, [boot_services]
    mov rcx, rbx
    lea rdx, [device_path_guid]
    lea r8, [protocol]
    call [rax + BS_HANDLE_PROTO]
    test rax, rax
    jnz .invalid
    mov rdi, [protocol]
    test rdi, rdi
    jz .invalid
    mov r10, rdi
    lea rdx, [rdi + DEVICE_PATH_CAP]
    xor r11d, r11d
.node:
    lea rax, [r10 + 4]
    cmp rax, rdx
    ja .invalid
    movzx r9d, word [r10 + 2]
    cmp r9d, 4
    jb .invalid
    lea rax, [r10 + r9]
    cmp rax, rdx
    ja .invalid
    movzx ecx, word [r10]
    cmp cx, DP_HARD_DRIVE
    je .hard_drive
    cmp cl, 0x7f                    ; No end or alternate instance before HD.
    je .invalid
    cmp cx, DP_HARDWARE_VENDOR      ; Includes Ventoy's IMG mapping.
    je .read_only
    cmp cx, DP_MESSAGING_VENDOR
    je .read_only
    cmp cl, 4                       ; An additional media node, e.g. RAM disk.
    jne .next_node
.read_only:
    mov r11b, 1
.next_node:
    mov r10, rax
    jmp .node
.hard_drive:
    cmp r10, rdi                    ; An abbreviated HD-only path is ambiguous.
    je .invalid
    cmp r9d, DP_HD_SIZE
    jne .invalid
    lea rcx, [rax + 4]
    cmp rcx, rdx
    ja .invalid
    cmp dword [rax], DP_END_ENTIRE  ; Only one terminal partition node.
    jne .invalid
    cmp word [r10 + 40], 0x0202     ; GPT format and GUID signature.
    jne .invalid
    mov rax, [r12 + PART_GPT + 32]  ; Starting LBA.
    cmp [r10 + 8], rax
    jne .invalid
    mov rdx, [r12 + PART_GPT + 40]  ; Ending LBA (inclusive).
    sub rdx, rax
    jb .invalid
    inc rdx
    cmp [r10 + 16], rdx
    jne .invalid
    lea rcx, [rsi + 16]
    lea rdx, [r10 + 24]
    mov r8d, 16
    call bytes_equal
    test eax, eax
    jz .invalid
    mov rax, rdi
    mov rdx, r10
    sub rdx, rdi
    mov r8b, r11b
    jmp .done
.invalid:
    xor eax, eax
.done:
    add rsp, 40
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret

; RCX and RDX point to R8 bytes. Return 1 on equality.
bytes_equal:
    xor eax, eax
.loop:
    test r8, r8
    jz .equal
    mov r9b, [rcx]
    cmp r9b, [rdx]
    jne .done
    inc rcx
    inc rdx
    dec r8
    jmp .loop
.equal:
    inc eax
.done:
    ret

command_exit:
    frame
    mov rcx, [data_root]
    test rcx, rcx
    jz .reset
    call [rcx + FILE_CLOSE]
    mov qword [data_root], 0
.reset:
    mov rax, [system_table]
    mov rax, [rax + ST_RUNTIME]
    mov ecx, 2                      ; EfiResetShutdown
    xor edx, edx
    xor r8d, r8d
    xor r9d, r9d
    call [rax + RT_RESET]
    mov rax, EFI_DEVICE_ERR
    unframe

%include "console.asm"
%include "shell.asm"
%include "files.asm"

section .rdata align=8
loaded_image_guid:
    dd 0x5b1b31a1
    dw 0x9562, 0x11d2
    db 0x8e, 0x3f, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b
sfs_guid:
    dd 0x964e5b22
    dw 0x6459, 0x11d2
    db 0x8e, 0x39, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b
partition_guid:
    dd 0x8cf2f62c
    dw 0xbc9b, 0x4821
    db 0x80, 0x8d, 0xec, 0x9e, 0xc4, 0x21, 0xa1, 0xa0
device_path_guid:
    dd 0x09576e91
    dw 0x6d3f, 0x11d2
    db 0x8e, 0x39, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b
block_io_guid:
    dd 0x964e5b21
    dw 0x6459, 0x11d2
    db 0x8e, 0x39, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b
esp_guids:                          ; tools/image.py uses the same GUIDs
    dd 0xc12a7328
    dw 0xf81f, 0x11d2
    db 0xba, 0x4b, 0x00, 0xa0, 0xc9, 0x3e, 0xc9, 0x3b
    dd 0x1434bb5b
    dw 0xded2, 0x49e3
    db 0x8f, 0xea, 0x81, 0x19, 0x74, 0x7b, 0x86, 0xf7
data_guids:                         ; tools/image.py uses the same GUIDs
    dd 0x5ad9b624
    dw 0xcbfe, 0x4814
    db 0x9c, 0x18, 0x2d, 0x18, 0x24, 0x47, 0x65, 0x40
    dd 0xc8072f6d
    dw 0xa97c, 0x4ab7
    db 0x88, 0x5b, 0xfa, 0xb9, 0xe9, 0x99, 0x57, 0x48
file_info_guid:
    dd 0x09576e92
    dw 0x6d3f, 0x11d2
    db 0x8e, 0x39, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b

banner:
    db "SOCI-SW Version 0.1.0", 13, 10
    db "(C) D. de Vliegh, 2026", 13, 10
    db "Licensed under the MIT License", 13, 10, 13, 10
    db "640 KiB was not enough.", 13, 10, 13, 10, 0
data_offline: db "SOCI-SW data volume unavailable. File commands are disabled.", 13, 10, 0
data_read_only_banner: db "SOCI-SW data volume mounted read-only.", 13, 10, 0
prompt_end: db "> ", 0

section .data
cwd: db '/', 0
     times PATH_CAP - 2 db 0

; Force a valid DIR64 relocation in the PE image despite RIP-relative code.
; OVMF can load the image at any suitable base in the 64 MiB guest.
image_relocation: dq efi_main

section .bss align=16
image_handle: resq 1
system_table: resq 1
boot_services: resq 1
con_in: resq 1
con_out: resq 1
data_root: resq 1
data_block_io: resq 1
protocol: resq 1
handle_count: resq 1
handles: resq 1
data_media_id: resd 1
data_read_only: resb 1
