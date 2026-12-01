; SPDX-License-Identifier: MIT
; read_line ports the buffered CR/backspace loop from MS-DOS v2.0 STRIN.ASM.

section .text
print_ascii:
    mov rdx, rcx
    lea r8, [console_buffer]
    xor eax, eax
.widen:
    mov al, [rdx]
    mov [r8], ax
    inc rdx
    add r8, 2
    test al, al
    jnz .widen
    lea rcx, [console_buffer]
print_wide:
    mov rdx, rcx
    mov rcx, [con_out]
    jmp [rcx + OUT_STRING]

clear_screen:
    mov rcx, [con_out]
    jmp [rcx + OUT_CLEAR]

newline:
    lea rcx, [crlf]
    jmp print_wide

read_line:
    push rbx
    push rsi
    frame
    xor esi, esi
    lea rbx, [line]
.wait:
    mov rdx, [con_in]
    add rdx, IN_WAIT
    lea r8, [key_index]
    mov ecx, 1
    mov rax, [boot_services]
    call [rax + BS_WAIT_EVENT]
    test rax, rax
    jnz .done
    mov rcx, [con_in]
    lea rdx, [key]
    call [rcx + IN_READ]
    mov rdx, EFI_NOT_READY
    cmp rax, rdx
    je .wait
    test rax, rax
    jnz .done
    ; OVMF's serial console can report a terminal Backspace as SCAN_DELETE.
    cmp word [key], SCAN_DELETE
    je .backspace
    movzx eax, word [key + 2]
    cmp eax, 13
    je .submit
    cmp eax, 8
    je .backspace
    cmp eax, 0x20
    jb .wait
    cmp eax, 0x7e
    ja .wait
    cmp esi, LINE_CAP - 1
    jae .wait
    mov [rbx + rsi], al
    inc esi
    mov [key_echo], ax
    lea rcx, [key_echo]
    call print_wide
    jmp .wait
.backspace:
    test esi, esi
    jz .wait
    dec esi
    lea rcx, [erase_char]
    call print_wide
    jmp .wait
.submit:
    mov byte [rbx + rsi], 0
    call newline
    xor eax, eax
.done:
    add rsp, 40
    pop rsi
    pop rbx
    ret

; Convert an unsigned 64-bit integer to a NUL-terminated decimal string.
print_number:
    lea r9, [number_buffer + 20]
    mov byte [r9], 0
    mov rax, rcx
    mov r8d, 10
.digit:
    xor edx, edx
    div r8
    add dl, '0'
    dec r9
    mov [r9], dl
    test rax, rax
    jnz .digit
    mov rcx, r9
    jmp print_ascii

; Report conventional memory as defined by the current UEFI memory map.
command_ver:
    push rbx
    push rsi
    frame
    lea rcx, [version_head]
    call print_ascii
    mov qword [map_size], 65536
    lea rcx, [map_size]
    lea rdx, [memory_map]
    lea r8, [map_key]
    lea r9, [descriptor_size]
    lea rax, [descriptor_version]
    mov [rsp + 32], rax
    mov rax, [boot_services]
    call [rax + BS_MEMORY_MAP]
    test rax, rax
    jnz .unavailable
    mov rbx, [descriptor_size]
    cmp rbx, 40
    jb .unavailable
    lea r8, [memory_map]
    mov rdx, [map_size]
    xor esi, esi
.descriptor:
    cmp rdx, rbx
    jb .sum
    cmp dword [r8], 7                ; EfiConventionalMemory
    jne .next
    add rsi, [r8 + 24]             ; NumberOfPages
.next:
    add r8, rbx
    sub rdx, rbx
    jmp .descriptor
.sum:
    lea rcx, [rsi * 4]              ; EFI pages are 4 KiB
    call print_number
    lea rcx, [kib]
    call print_ascii
    jmp .tail
.unavailable:
    lea rcx, [memory_unknown]
    call print_ascii
.tail:
    lea rcx, [version_tail]
    call print_ascii
    xor eax, eax
    add rsp, 40
    pop rsi
    pop rbx
    ret

; RCX = file bytes, RDX = count (at most TYPE_CHUNK).
; Handle DOS CRLF and Unix LF without emitting terminal control sequences.
%define TYPE_CHUNK 512
print_file_bytes:
    lea r8, [console_buffer]
    mov r10b, [last_was_cr]
.loop:
    test rdx, rdx
    jz .done
    movzx eax, byte [rcx]
    inc rcx
    dec rdx
    cmp al, 10
    jne .not_lf
    test r10b, r10b
    jnz .emit
    mov word [r8], 13
    add r8, 2
    jmp .emit
.not_lf:
    cmp al, 13
    je .emit
    cmp al, 9
    jne .printable
    mov al, ' '
.printable:
    cmp al, 0x20
    jb .replace
    cmp al, 0x7e
    jbe .emit
.replace:
    mov al, '.'
.emit:
    cmp al, 13
    sete r10b
    mov [r8], ax
    add r8, 2
    jmp .loop
.done:
    mov [last_was_cr], r10b
    mov word [r8], 0
    lea rcx, [console_buffer]
    jmp print_wide

section .rdata
crlf: dw 13, 10, 0
erase_char: dw 8, ' ', 8, 0
version_head:
    db "SOCI-SW Version 0.1.0", 13, 10
    db "CPU: x86-64", 13, 10
    db "Firmware: UEFI", 13, 10
    db "Available memory: ", 0
kib: db " KiB (UEFI conventional memory)", 13, 10, 0
memory_unknown: db "unavailable", 13, 10, 0
version_tail:
    db "License: MIT", 13, 10
    db "Upstream: MS-DOS v2.0", 13, 10, 0

section .bss align=16
line: resb LINE_CAP
console_buffer: resw (TYPE_CHUNK * 2 + 1)
number_buffer: resb 21
last_was_cr: resb 1
key: resd 1
key_index: resq 1
key_echo: resw 2
map_size: resq 1
map_key: resq 1
descriptor_size: resq 1
descriptor_version: resd 1
    resb (16 - ($ - $$) % 16) % 16
memory_map: resb 65536
