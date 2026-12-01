; SPDX-License-Identifier: MIT
; The handle-based copy loop ports DOCOPY and FLSHFIL from MS-DOS v2.0 COPYPROC.ASM.

section .text
; All paths are opened relative to the verified data root.
; RCX = normalized ASCII path, RDX = mode, R8 = create attributes.
; Returns status in RAX, handle in RDX on success.
open_path:
    frame
    mov r9, rdx
    mov [rsp + 32], r8
    mov rdx, rcx
    mov rcx, [data_root]
    test rcx, rcx
    jz .offline
    mov r10, [data_block_io]
    mov r10, [r10 + BLOCK_IO_MEDIA]
    test r10, r10
    jz .offline
    cmp byte [r10 + MEDIA_PRESENT], 1
    jne .offline
    mov eax, [r10 + MEDIA_ID]
    cmp eax, [data_media_id]
    jne .offline
    test r9b, MODE_WRITE
    jz .convert_path
    cmp byte [data_read_only], 0
    jne .write_protected
    cmp byte [r10 + MEDIA_READ_ONLY], 0
    jne .write_protected
.convert_path:
    lea r8, [efi_path]
    xor eax, eax
.convert:
    mov al, [rdx]
    cmp al, '/'
    jne .store
    mov al, 92
.store:
    mov [r8], ax
    inc rdx
    add r8, 2
    test al, al
    jnz .convert
    lea rdx, [opened_handle]
    lea r8, [efi_path]
    call [rcx + FILE_OPEN]
    mov rdx, [opened_handle]
    unframe
.offline:
    mov eax, ERR_VOLUME
    unframe
.write_protected:
    mov rax, EFI_WRITE_PROTECTED
    unframe

get_file_info:
    lea rdx, [file_info_guid]
    lea r8, [io_size]
    mov qword [r8], INFO_CAP
    lea r9, [file_info]
    jmp [rcx + FILE_GET_INFO]

read_entry:
    lea rdx, [io_size]
    mov qword [rdx], INFO_CAP
    lea r8, [file_info]
    jmp [rcx + FILE_READ]

; Open an existing entry and verify its type. R8 = expected directory bit.
open_typed:
    push rbx
    push rsi
    frame
    mov rbx, r8
    xor r8d, r8d
    call open_path
    test rax, rax
    jnz .done
    mov rsi, rdx
    mov rcx, rsi
    call get_file_info
    test rax, rax
    jnz .close
    mov edx, [file_info + INFO_ATTRIBUTE]
    and edx, ATTR_DIRECTORY
    cmp rdx, rbx
    jne .wrong_type
    mov rdx, rsi
    jmp .done
.wrong_type:
    mov eax, ERR_EXPECT_FILE
    test rbx, rbx
    jz .close
    mov eax, ERR_EXPECT_DIR
.close:
    mov rcx, rsi
    mov rdx, rax
    call close_with_status
.done:
    add rsp, 40
    pop rsi
    pop rbx
    ret

; Preserve an earlier failure and otherwise return the Close result.
close_with_status:
    frame
    mov [rsp + 32], rdx
    call [rcx + FILE_CLOSE]
    mov rdx, [rsp + 32]
    test rdx, rdx
    cmovnz rax, rdx
    unframe

; RAX = success only when opening the destination returned EFI_NOT_FOUND.
require_absent:
    frame
    mov edx, MODE_READ
    xor r8d, r8d
    call open_path
    mov rcx, EFI_NOT_FOUND
    cmp rax, rcx
    je .available
    test rax, rax
    jnz .done
    mov rcx, rdx
    mov edx, ERR_EXISTS
    call close_with_status
    jmp .done
.available:
    xor eax, eax
.done:
    unframe

; RCX = requested path and RDX = canonical result. Resolve every directory
; component to its on-disk name so a FAT short alias cannot bypass RD's check.
canonical_directory:
    push rbx
    push rsi
    push rdi
    push r12
    frame
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, rdx
    cmp qword [data_root], 0
    je .offline
    mov byte [rdi], '/'
    inc rdi
    inc rbx
    cmp byte [rbx], 0
    je .complete
.component:
    mov r12, rdi
.scan:
    mov al, [rbx]
    test al, al
    jz .resolve
    cmp al, '/'
    je .resolve
    lea rdx, [rsi + PATH_CAP - 1]
    cmp rdi, rdx
    jae .bad
    stosb
    inc rbx
    jmp .scan
.resolve:
    mov byte [rdi], 0
    mov rcx, rsi
    mov edx, MODE_READ
    mov r8d, ATTR_DIRECTORY
    call open_typed
    test rax, rax
    jnz .done
    mov rcx, rdx
    call [rcx + FILE_CLOSE]
    test rax, rax
    jnz .done
    mov rdi, r12
    lea r8, [file_info + INFO_NAME]
    lea rdx, [rsi + PATH_CAP - 1]
.name:
    movzx eax, word [r8]
    test eax, eax
    jz .more
    cmp eax, 0x20
    jb .bad
    cmp eax, 0x7e
    ja .bad
    cmp rdi, rdx
    jae .bad
    stosb
    add r8, 2
    jmp .name
.more:
    cmp byte [rbx], 0
    je .complete
    cmp rdi, rdx
    jae .bad
    mov al, '/'
    stosb
    inc rbx
    jmp .component
.complete:
    mov byte [rdi], 0
    xor eax, eax
    jmp .done
.bad:
    mov rax, EFI_INVALID
    jmp .done
.offline:
    mov eax, ERR_VOLUME
.done:
    add rsp, 40
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret

; Return 1 when normalized ASCII directories match case-insensitively.
same_directory:
    frame
.compare:
    mov al, [rcx]
    call uppercase_al
    mov r8b, al
    mov al, [rdx]
    call uppercase_al
    cmp al, r8b
    jne .different
    inc rcx
    inc rdx
    test al, al
    jnz .compare
    mov eax, 1
    unframe
.different:
    xor eax, eax
    unframe

command_cd:
    frame
    test r8d, r8d
    jz .show
    lea rcx, [path1]
    lea rdx, [canonical_path]
    call canonical_directory
    test rax, rax
    jnz .done
    lea rcx, [canonical_path]
    lea rdx, [cwd]
.copy:
    mov al, [rcx]
    mov [rdx], al
    inc rcx
    inc rdx
    test al, al
    jnz .copy
    jmp .done
.show:
    lea rcx, [cwd]
    call print_ascii
    call newline
    xor eax, eax
.done:
    unframe

command_dir:
    push rbx
    push rsi
    frame
    lea rcx, [path1]
    mov edx, MODE_READ
    mov r8d, ATTR_DIRECTORY
    call open_typed
    test rax, rax
    jnz .done
    mov rbx, rdx
    xor esi, esi
.next:
    mov rcx, rbx
    call read_entry
    test rax, rax
    jnz .close
    cmp qword [io_size], 0
    je .end
    call dot_entry
    jz .next
    inc esi
    lea rcx, [file_info + INFO_NAME]
    call print_wide
    test byte [file_info + INFO_ATTRIBUTE], ATTR_DIRECTORY
    jz .size
    lea rcx, [dir_slash]
    call print_ascii
    jmp .line
.size:
    lea rcx, [dir_space]
    call print_ascii
    mov rcx, [file_info + INFO_FILE_SIZE]
    call print_number
    lea rcx, [dir_bytes]
    call print_ascii
.line:
    call newline
    jmp .next
.end:
    test esi, esi
    jnz .empty_status
    lea rcx, [dir_empty]
    call print_ascii
.empty_status:
    xor eax, eax
.close:
    mov rcx, rbx
    mov rdx, rax
    call close_with_status
.done:
    add rsp, 40
    pop rsi
    pop rbx
    ret

; ZF indicates that the current directory entry is "." or "..".
dot_entry:
    cmp word [file_info + INFO_NAME], '.'
    jne .done
    cmp word [file_info + INFO_NAME + 2], 0
    je .done
    cmp word [file_info + INFO_NAME + 2], '.'
    jne .done
    cmp word [file_info + INFO_NAME + 4], 0
.done:
    ret

command_md:
    frame
    lea rcx, [path1]
    call require_absent
    test rax, rax
    jnz .done
    lea rcx, [path1]
    mov rdx, MODE_CREATE_RW
    mov r8d, ATTR_DIRECTORY
    call open_path
    test rax, rax
    jnz .done
    mov rcx, rdx
    call flush_and_close
.done:
    unframe

command_rd:
    push rbx
    sub rsp, 32
    lea rcx, [path1]
    lea rdx, [canonical_path]
    call canonical_directory
    test rax, rax
    jnz .done
    cmp byte [canonical_path + 1], 0
    je .current
    lea rcx, [canonical_path]
    lea rdx, [cwd]
    call same_directory
    test eax, eax
    jnz .current
    lea rcx, [canonical_path]
    mov edx, MODE_RW
    mov r8d, ATTR_DIRECTORY
    call open_typed
    test rax, rax
    jnz .done
    mov rbx, rdx
.check:
    mov rcx, rbx
    call read_entry
    test rax, rax
    jnz .close
    cmp qword [io_size], 0
    je .delete
    call dot_entry
    jz .check
    mov eax, ERR_NOT_EMPTY
.close:
    mov rcx, rbx
    mov rdx, rax
    call close_with_status
    jmp .done
.delete:
    mov rcx, rbx
    call [rcx + FILE_DELETE]         ; Delete consumes the handle on all results.
    jmp .done
.current:
    mov eax, ERR_CURRENT_DIR
.done:
    add rsp, 32
    pop rbx
    ret

command_del:
    frame
    lea rcx, [path1]
    mov edx, MODE_RW
    xor r8d, r8d
    call open_typed
    test rax, rax
    jnz .done
    mov rcx, rdx
    call [rcx + FILE_DELETE]
.done:
    unframe

command_type:
    push rbx
    push rsi
    frame
    lea rcx, [path1]
    mov edx, MODE_READ
    xor r8d, r8d
    call open_typed
    test rax, rax
    jnz .done
    mov rbx, rdx
    mov byte [last_was_cr], 0
    xor esi, esi
.next:
    mov rcx, rbx
    lea rdx, [io_size]
    mov qword [rdx], TYPE_CHUNK
    lea r8, [copy_buffer]
    call [rcx + FILE_READ]
    test rax, rax
    jnz .close
    mov rdx, [io_size]
    test rdx, rdx
    jz .end
    lea rcx, [copy_buffer]
    mov sil, [rcx + rdx - 1]
    call print_file_bytes
    test rax, rax
    jz .next
    jmp .close
.end:
    cmp sil, 10
    je .close
    call newline
.close:
    mov rcx, rbx
    mov rdx, rax
    call close_with_status
.done:
    add rsp, 40
    pop rsi
    pop rbx
    ret

; Write exactly RDX bytes from R8 to RCX. Detect a successful short write.
write_all:
    frame
    mov [rsp + 32], rdx
    lea r9, [io_size]
    mov [r9], rdx
    mov rdx, r9
    call [rcx + FILE_WRITE]
    test rax, rax
    jnz .done
    mov rdx, [rsp + 32]
    cmp rdx, [io_size]
    je .done
    mov rax, EFI_DEVICE_ERR
.done:
    unframe

flush_and_close:
    frame
    mov [rsp + 32], rcx
    call [rcx + FILE_FLUSH]
    mov rcx, [rsp + 32]
    mov rdx, rax
    call close_with_status
    unframe

command_copy:
    push rbx
    push rsi
    frame
    lea rcx, [path1]
    mov edx, MODE_READ
    xor r8d, r8d
    call open_typed
    test rax, rax
    jnz .done
    mov rbx, rdx
    lea rcx, [path2]
    call require_absent
    test rax, rax
    jnz .close_source
    lea rcx, [path2]
    mov rdx, MODE_CREATE_RW
    xor r8d, r8d
    call open_path
    test rax, rax
    jnz .close_source
    mov rsi, rdx
.read:
    mov rcx, rbx
    lea rdx, [io_size]
    mov qword [rdx], COPY_CAP
    lea r8, [copy_buffer]
    call [rcx + FILE_READ]
    test rax, rax
    jnz .discard
    mov rdx, [io_size]
    test rdx, rdx
    jz .flush
    mov rcx, rsi
    lea r8, [copy_buffer]
    call write_all
    test rax, rax
    jz .read
    jmp .discard
.flush:
    mov rcx, rsi
    call [rcx + FILE_FLUSH]
    test rax, rax
    jnz .discard
    mov rcx, rsi
    call [rcx + FILE_CLOSE]
    jmp .close_source
.discard:
    mov [rsp + 32], rax
    mov rcx, rsi
    call [rcx + FILE_DELETE]
    mov rax, [rsp + 32]
.close_source:
    mov rcx, rbx
    mov rdx, rax
    call close_with_status
.done:
    add rsp, 40
    pop rsi
    pop rbx
    ret

; Save RCX/RDX bytes as path1. For existing files, write the new data before
; truncating the old tail. A failed new file is removed.
write_text:
    push rbx
    push rsi
    push rdi
    push r12
    frame
    mov rbx, rcx
    mov rsi, rdx
    xor r12d, r12d
    lea rcx, [path1]
    mov edx, MODE_RW
    xor r8d, r8d
    call open_typed
    mov rcx, EFI_NOT_FOUND
    cmp rax, rcx
    jne .opened
    lea rcx, [path1]
    mov rdx, MODE_CREATE_RW
    xor r8d, r8d
    call open_path
    mov r12d, 1                     ; destination created by this command
.opened:
    test rax, rax
    jnz .done
    mov rdi, rdx
    mov rcx, rdi
    mov rdx, rsi
    mov r8, rbx
    call write_all
    test rax, rax
    jnz .failed
    test r12d, r12d
    jnz .flush
    mov rcx, rdi
    call get_file_info
    test rax, rax
    jnz .failed
    cmp [file_info + INFO_FILE_SIZE], rsi
    je .flush
    mov [file_info + INFO_FILE_SIZE], rsi
    mov rcx, rdi
    call set_file_info
    test rax, rax
    jnz .failed
.flush:
    mov rcx, rdi
    call [rcx + FILE_FLUSH]
    test rax, rax
    jnz .failed
    mov rcx, rdi
    call [rcx + FILE_CLOSE]
    jmp .done
.failed:
    test r12d, r12d
    jz .close
    mov [rsp + 32], rax
    mov rcx, rdi
    call [rcx + FILE_DELETE]
    mov rax, [rsp + 32]
    jmp .done
.close:
    mov rcx, rdi
    mov rdx, rax
    call close_with_status
.done:
    add rsp, 40
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret

set_file_info:
    lea rdx, [file_info_guid]
    lea r9, [file_info]
    mov r8, [r9 + INFO_SIZE]
    jmp [rcx + FILE_SET_INFO]

command_ren:
    push rbx
    push rsi
    push rdi
    push r12
    frame
    lea rcx, [path1]
    call last_slash
    mov rsi, rax
    lea rcx, [path2]
    call last_slash
    mov rdi, rax
    cmp byte [rsi + 1], 0
    je .invalid
    cmp byte [rdi + 1], 0
    je .invalid

    ; Temporarily terminate the parents, keeping "/" intact at the root.
    lea rdx, [path1]
    mov rbx, rsi
    cmp rsi, rdx
    jne .source_parent
    inc rbx
.source_parent:
    mov r12b, [rbx]
    mov byte [rbx], 0
    lea rcx, [path1]
    lea rdx, [canonical_path]
    call canonical_directory
    mov [rbx], r12b
    test rax, rax
    jnz .done

    lea rdx, [path2]
    mov rbx, rdi
    cmp rdi, rdx
    jne .dest_parent
    inc rbx
.dest_parent:
    mov r12b, [rbx]
    mov byte [rbx], 0
    lea rcx, [path2]
    lea rdx, [parent_path]
    call canonical_directory
    mov [rbx], r12b
    test rax, rax
    jnz .done
    lea rcx, [canonical_path]
    lea rdx, [parent_path]
    call same_directory
    test eax, eax
    jz .wrong_parent

    lea rcx, [path1]
    mov edx, MODE_RW
    xor r8d, r8d
    call open_typed
    test rax, rax
    jnz .done
    mov rbx, rdx
    lea rcx, [path2]
    call require_absent
    test rax, rax
    jnz .close
    ; require_absent uses Open only, so file_info still describes the source.
    inc rdi
    lea rdx, [file_info + INFO_NAME]
    xor eax, eax
.name:
    mov al, [rdi]
    mov [rdx], ax
    inc rdi
    add rdx, 2
    test al, al
    jnz .name
    lea rcx, [file_info]
    sub rdx, rcx
    mov [rcx + INFO_SIZE], rdx
    mov rcx, rbx
    call set_file_info
    test rax, rax
    jnz .close
    mov rcx, rbx
    call flush_and_close
    jmp .done
.close:
    mov rcx, rbx
    mov rdx, rax
    call close_with_status
    jmp .done
.invalid:
    mov rax, EFI_INVALID
    jmp .done
.wrong_parent:
    mov eax, ERR_REN_PARENT
.done:
    add rsp, 40
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret

section .rdata
dir_slash: db '/', 0
dir_space: db "  ", 0
dir_bytes: db " bytes", 0
dir_empty: db "(empty)", 13, 10, 0

section .bss align=16
opened_handle: resq 1
io_size: resq 1
file_info: resb INFO_CAP
efi_path: resw PATH_CAP
canonical_path: resb PATH_CAP
copy_buffer: resb COPY_CAP
