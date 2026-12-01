; SPDX-License-Identifier: MIT
; COMTAB and FINDCOM from MS-DOS v2.0 TDATA.ASM and TCODE.ASM
; are ported to a fixed-width table with image-relative handler offsets.

%define CMD_WIDTH 16
%define CMD_PATH 1
%define CMD_RENAME 2
%define CMD_RAW 4

section .text
dispatch:
    push rbx
    push rsi
    push rdi
    push r12
    frame
    lea rcx, [line]
    call skip_spaces
    cmp byte [rcx], 0
    je .done
    mov rsi, rcx
    mov rdi, rcx
.command:
    mov al, [rdi]
    cmp al, ' '
    jbe .lookup
    call uppercase_al
    mov [rdi], al
    inc rdi
    jmp .command
.lookup:
    mov r12, rdi
    sub r12, rsi
    lea rbx, [command_table]
.find:
    movzx eax, byte [rbx]
    test eax, eax
    jz .unknown
    cmp rax, r12
    jne .next
    mov rcx, rsi
    lea rdx, [rbx + 8]
    mov r8, r12
    call bytes_equal
    test eax, eax
    jnz .found
.next:
    add rbx, CMD_WIDTH
    jmp .find
.found:
    mov rcx, rdi
    call skip_spaces
    test byte [rbx + 3], CMD_RAW
    jnz .invoke
    xor r12d, r12d
    call next_token
    jc .syntax
    mov rsi, rax
    test rsi, rsi
    jz .no_args
    inc r12d
    mov rcx, rdx
    call next_token
    jc .syntax
    mov rdi, rax
    test rdi, rdi
    jz .check_count
    inc r12d
    mov rcx, rdx
    call skip_spaces
    cmp byte [rcx], 0
    jne .syntax
    jmp .check_count
.no_args:
    xor edi, edi
.check_count:
    cmp r12b, [rbx + 1]
    jb .syntax
    cmp r12b, [rbx + 2]
    ja .syntax
    test byte [rbx + 3], CMD_PATH
    jz .invoke
    mov rcx, rsi
    lea rdx, [path1]
    lea r8, [cwd]
    call normalize_path
    test rax, rax
    jnz .status
    test rdi, rdi
    jz .invoke
    lea r8, [cwd]
    test byte [rbx + 3], CMD_RENAME
    jz .second_path
    mov rcx, rdi
.find_slash:
    mov al, [rcx]
    test al, al
    jz .rename_in_parent
    cmp al, '/'
    je .second_path
    inc rcx
    jmp .find_slash
.rename_in_parent:
    mov rcx, rdi
    lea rdx, [path2]
    lea r8, [path1]
    call normalize_in_parent
    jmp .path_ready
.second_path:
    mov rcx, rdi
    lea rdx, [path2]
    call normalize_path
.path_ready:
    test rax, rax
    jnz .status
.invoke:
    movsxd rax, dword [rbx + 4]
    lea rdx, [efi_main]
    add rax, rdx
    mov r8d, r12d
    call rax
.status:
    call report_status
.done:
    add rsp, 40
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
.syntax:
    mov eax, ERR_SYNTAX
    jmp .status
.unknown:
    lea rcx, [unknown_command]
    call print_ascii
    jmp .done

command_help:
    frame
    lea rcx, [help_text]
    call print_ascii
    xor eax, eax
    unframe

command_cls:
    jmp clear_screen

; Uppercase only ASCII letters, leaving all other bytes unchanged.
uppercase_al:
    cmp al, 'a'
    jb .done
    cmp al, 'z'
    ja .done
    sub al, 'a' - 'A'
.done:
    ret

skip_spaces:
    cmp byte [rcx], ' '
    je .advance
    cmp byte [rcx], 9
    jne .done
.advance:
    inc rcx
    jmp skip_spaces
.done:
    ret

; Consume one argument in-place. RAX = token or zero, RDX = rest.
; Carry indicates an empty, unterminated or improperly delimited quoted token.
next_token:
    frame
    call skip_spaces
    mov rdx, rcx
    xor eax, eax
    cmp byte [rdx], 0
    je .ok
    mov rax, rdx
    cmp byte [rdx], '"'
    je .quoted
.plain:
    mov cl, [rdx]
    test cl, cl
    jz .ok
    inc rdx
    cmp cl, ' '
    je .plain_end
    cmp cl, 9
    jne .plain
.plain_end:
    mov byte [rdx - 1], 0
    jmp .ok
.quoted:
    inc rdx
    mov rax, rdx
.find_quote:
    mov cl, [rdx]
    test cl, cl
    jz .bad
    inc rdx
    cmp cl, '"'
    jne .find_quote
    lea rcx, [rdx - 1]
    cmp rcx, rax
    je .bad
    mov byte [rcx], 0
    mov cl, [rdx]
    test cl, cl
    jz .ok
    cmp cl, ' '
    je .ok
    cmp cl, 9
    jne .bad
.ok:
    add rsp, 40
    clc
    ret
.bad:
    add rsp, 40
    stc
    ret

; Normalize an absolute or relative ASCII path into PATH_CAP bytes.
; RCX = token (zero means base), RDX = output, R8 = normalized base.
normalize_path:
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, rdx
    lea r12, [rdx + PATH_CAP - 1]
    cmp rbx, 0
    je .base
    cmp byte [rbx], '/'
    jne .base
    mov byte [rdi], '/'
    inc rdi
    jmp .components
.base:
    mov al, [r8]
    test al, al
    jz .base_done
    stosb
    inc r8
    jmp .base
.base_done:
    test rbx, rbx
    jz .done
.components:
    cmp byte [rbx], '/'
    jne .component
    inc rbx
    jmp .components
.component:
    cmp byte [rbx], 0
    je .done
    cmp byte [rbx], '.'
    jne .append
    lea rax, [rbx + 1]
    cmp byte [rax], '.'
    jne .dot_end
    inc rax
    cmp byte [rax], '/'
    je .up
    cmp byte [rax], 0
    jne .append
.up:
    mov rbx, rax
    lea rdx, [rsi + 1]
    cmp rdi, rdx
    je .components
.parent:
    dec rdi
    cmp byte [rdi], '/'
    jne .parent
    cmp rdi, rsi
    jne .components
    inc rdi
    jmp .components
.dot_end:
    cmp byte [rax], '/'
    je .skip_dot
    cmp byte [rax], 0
    jne .append
.skip_dot:
    mov rbx, rax
    jmp .components
.append:
    lea rax, [rsi + 1]
    cmp rdi, rax
    je .start
    cmp rdi, r12
    jae .bad
    mov al, '/'
    stosb
.start:
    mov r13, rdi
.copy:
    mov al, [rbx]
    test al, al
    jz .finish
    cmp al, '/'
    je .finish
    cmp rdi, r12
    jae .bad
    mov rax, rdi
    sub rax, r13
    cmp rax, 255
    jae .bad
    mov al, [rbx]
    lea rdx, [invalid_path_chars]
.check_char:
    mov cl, [rdx]
    test cl, cl
    jz .copy_char
    cmp al, cl
    je .bad
    inc rdx
    jmp .check_char
.copy_char:
    stosb
    inc rbx
    jmp .copy
.finish:
    cmp byte [rdi - 1], ' '
    je .bad
    cmp byte [rdi - 1], '.'
    je .bad
    jmp .components
.done:
    mov byte [rdi], 0
    xor eax, eax
    jmp .return
.bad:
    mov rax, EFI_INVALID
.return:
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret

; Return the final slash in a normalized path.
last_slash:
    mov rax, rcx
.scan:
    mov dl, [rcx]
    test dl, dl
    jz .done
    cmp dl, '/'
    cmove rax, rcx
    inc rcx
    jmp .scan
.done:
    ret

; Normalize a bare REN target relative to the source file's parent.
normalize_in_parent:
    push rbx
    push rsi
    frame
    mov rbx, rcx
    mov rsi, rdx
    mov rcx, r8
    call last_slash
    lea rdx, [parent_path]
    cmp rax, r8
    sete r9b
    movzx r9d, r9b
    sub rax, r8
    add r9, rax
    xor ecx, ecx
.copy:
    mov al, [r8 + rcx]
    mov [rdx + rcx], al
    inc rcx
    cmp rcx, r9
    jb .copy
    mov byte [rdx + rcx], 0
    mov r8, rdx
    mov rcx, rbx
    mov rdx, rsi
    call normalize_path
    add rsp, 40
    pop rsi
    pop rbx
    ret

; Output the command tail, or interpret an unquoted > as file redirection.
command_echo:
    push rbx
    push rsi
    frame
    mov rbx, rcx
    mov rdx, rcx
    xor r8d, r8d
.scan:
    mov al, [rdx]
    test al, al
    jz .console
    cmp al, '"'
    jne .redirect_test
    xor r8d, 1
.redirect_test:
    cmp al, '>'
    jne .next
    test r8d, r8d
    jz .redirect
.next:
    inc rdx
    jmp .scan
.console:
    mov rcx, rbx
    call print_ascii
    call newline
    xor eax, eax
    jmp .done
.redirect:
    lea rcx, [rdx + 1]
    mov rsi, rdx
    call next_token
    jc .syntax
    test rax, rax
    jz .syntax
    mov [rsp + 32], rax
    mov rcx, rdx
    call skip_spaces
    cmp byte [rcx], 0
    jne .syntax
    mov rcx, [rsp + 32]
    lea rdx, [path1]
    lea r8, [cwd]
    call normalize_path
    test rax, rax
    jnz .done
.trim:
    cmp rsi, rbx
    je .write
    cmp byte [rsi - 1], ' '
    jne .write
    dec rsi
    jmp .trim
.write:
    mov word [rsi], 0x0a0d
    lea rdx, [rsi + 2]
    sub rdx, rbx
    mov rcx, rbx
    call write_text
    jmp .done
.syntax:
    mov eax, ERR_SYNTAX
.done:
    add rsp, 40
    pop rsi
    pop rbx
    ret

; RAX = EFI_STATUS or command status.
report_status:
    test rax, rax
    jz .done
    lea rcx, [status_table]
.next:
    mov rdx, [rcx]
    test rdx, rdx
    jz .message
    cmp rdx, rax
    je .message
    add rcx, 12
    jmp .next
.message:
    movsxd rdx, dword [rcx + 8]
    lea rcx, [status_table]
    add rcx, rdx
    jmp print_ascii
.done:
    ret

section .rdata align=8
invalid_path_chars: db 92, ':*?"<>|', 0
unknown_command: db "Unknown command. Use HELP.", 13, 10, 0
help_text:
    db "HELP   VER   CLS   EXIT", 13, 10
    db "DIR [path]              CD [path]", 13, 10
    db "MD path                 RD empty-directory", 13, 10
    db "TYPE file               DEL file", 13, 10
    db "COPY source dest        REN source new-name", 13, 10
    db "ECHO [text]             ECHO text > file", 13, 10, 0

%macro command 5
    %strlen name_length %1
    db name_length, %2, %3, %4
    dd %5 - efi_main
    db %1
    times 8 - name_length db 0
%endmacro
command_table:
    command "HELP", 0, 0, 0, command_help
    command "VER",  0, 0, 0, command_ver
    command "CLS",  0, 0, 0, command_cls
    command "DIR",  0, 1, CMD_PATH, command_dir
    command "CD",   0, 1, CMD_PATH, command_cd
    command "MD",   1, 1, CMD_PATH, command_md
    command "RD",   1, 1, CMD_PATH, command_rd
    command "TYPE", 1, 1, CMD_PATH, command_type
    command "COPY", 2, 2, CMD_PATH, command_copy
    command "DEL",  1, 1, CMD_PATH, command_del
    command "REN",  2, 2, CMD_PATH | CMD_RENAME, command_ren
    command "ECHO", 0, 0, CMD_RAW, command_echo
    command "EXIT", 0, 0, 0, command_exit
    db 0

%macro status 2
    dq %1
    dd %2 - status_table
%endmacro
status_table:
    status EFI_NOT_FOUND, msg_not_found
    status EFI_INVALID, msg_invalid
    status EFI_DENIED, msg_denied
    status EFI_WRITE_PROTECTED, msg_protected
    status EFI_ERROR(11), msg_full
    status ERR_EXISTS, msg_exists
    status ERR_EXPECT_DIR, msg_dir
    status ERR_EXPECT_FILE, msg_file
    status ERR_NOT_EMPTY, msg_not_empty
    status ERR_CURRENT_DIR, msg_cwd
    status ERR_VOLUME, msg_volume
    status ERR_SYNTAX, msg_syntax
    status ERR_REN_PARENT, msg_ren_parent
    status 2, msg_delete_failed           ; EFI_WARN_DELETE_FAILURE
    status 0, msg_io
msg_not_found: db "Not found.", 13, 10, 0
msg_invalid: db "Invalid path or argument.", 13, 10, 0
msg_denied: db "Access denied.", 13, 10, 0
msg_protected: db "Data volume is write protected.", 13, 10, 0
msg_full: db "Data volume is full.", 13, 10, 0
msg_exists: db "Destination already exists.", 13, 10, 0
msg_dir: db "A directory is required.", 13, 10, 0
msg_file: db "A file is required.", 13, 10, 0
msg_not_empty: db "Directory is not empty.", 13, 10, 0
msg_cwd: db "Cannot remove the root or current directory.", 13, 10, 0
msg_volume: db "SOCI-SW data volume unavailable.", 13, 10, 0
msg_syntax: db "Invalid command syntax. Use HELP.", 13, 10, 0
msg_ren_parent: db "REN requires the same parent directory.", 13, 10, 0
msg_delete_failed: db "The firmware could not delete the entry.", 13, 10, 0
msg_io: db "File or firmware operation failed.", 13, 10, 0

section .bss align=16
path1: resb PATH_CAP
path2: resb PATH_CAP
parent_path: resb PATH_CAP
