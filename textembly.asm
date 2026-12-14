; Textembly's file core, x86-64 Linux, NASM syntax, System V AMD64 ABI.
; The FLTK window (textembly.cpp) calls it to load, check and save one file.
; libc supplies the system calls. State is global: one document at a time.

default rel
global core_open, core_data, core_crlf, core_is_new, core_save
extern open, read, write, close, fstat, lstat, memchr, memcpy, strlen, strrchr
extern mkstemp, fchmod, fsync, rename, link, unlink, __errno_location

%define CAP (64*1024*1024)
%define PATH_CAP 4096
%define EINTR 4
%define ENOENT 2
%define OPEN_FLAGS 0xa0800      ; O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
%define S_IFMT 0xf000
%define S_IFREG 0x8000
; glibc x86-64 layout of struct stat
%define ST_NLINK 16
%define ST_MODE 24
%define ST_SIZE 48
%define ST_MTIME 88
%define STAT_BYTES 144

%macro ENTER 0
    push rbp
    mov rbp, rsp
    sub rsp, 48
%endmacro
%macro RETURN 0
    leave
    ret
%endmacro
%macro C 1
    call %1 wrt ..plt
%endmacro
; Inside save_file: the message returned if the save stops here.
%macro FAIL 1
    lea rax, [%1]
    mov [rbp-24], rax
%endmacro

section .rodata
save_msg: db 'Save failed. Your edits are still open.',0
changed_msg: db 'The file changed on disk. Save cancelled.',0
hardlink_msg: db 'Save cancelled: the file has multiple hard links.',0
full_msg: db 'Files are limited to 64 MiB.',0
tmp_pattern: db '.textembly-XXXXXX',0
tmp_pattern_len equ $ - tmp_pattern

section .bss
alignb 16
buffer: resb CAP
size: resq 1
is_new: resb 1
prefer_crlf: resb 1
alignb 8
original: resb STAT_BYTES
current: resb STAT_BYTES
last_saved: resb STAT_BYTES
path: resb PATH_CAP
tmp_path: resb PATH_CAP

section .text
; core_open(path) -> 0 when loaded (or absent, which starts a new file),
; 1 when it cannot be opened or read, 2 when it is not a regular file of at
; most 64 MiB without NUL bytes, 3 when it is not valid UTF-8, 4 when it mixes
; LF and CRLF line endings. Each call starts a fresh document.
core_open:
    ENTER
    mov qword [size], 0
    mov byte [is_new], 0
    mov byte [prefer_crlf], 0
    mov [rbp-8], rdi
    C strlen
    test rax, rax
    jz .invalid
    cmp rax, PATH_CAP-1
    ja .invalid
    lea rdx, [rax+1]
    mov rsi, [rbp-8]
    lea rdi, [path]
    C memcpy
    call load_file
    RETURN
.invalid:
    mov eax, 1
    RETURN

; core_data() -> the loaded bytes in RAX and their length in RDX.
core_data:
    lea rax, [buffer]
    mov rdx, [size]
    ret

; core_crlf() -> 1 when the first line ends in CR LF.
core_crlf:
    movzx eax, byte [prefer_crlf]
    ret

; core_is_new() -> 1 while the file does not exist yet.
core_is_new:
    movzx eax, byte [is_new]
    ret

; core_save(data, length) -> NULL when saved, else a message for the user.
core_save:
    cmp rsi, CAP
    ja .full
    jmp save_file
.full:
    lea rax, [full_msg]
    ret

; write_all(fd, pointer, count): 0 on success, -1 on failure. Handles short I/O.
write_all:
    ENTER
    mov [rbp-8], edi
    mov [rbp-16], rsi
    mov [rbp-24], rdx
.loop:
    mov rdx, [rbp-24]
    test rdx, rdx
    jz .ok
    mov edi, [rbp-8]
    mov rsi, [rbp-16]
    C write
    test rax, rax
    jg .advance
    jz .fail
    C __errno_location
    cmp dword [rax], EINTR
    je .loop
.fail:
    mov eax, -1
    RETURN
.advance:
    add [rbp-16], rax
    sub [rbp-24], rax
    jmp .loop
.ok:
    xor eax, eax
    RETURN

; Read the whole file into the buffer. Probe for EOF and compare metadata
; before and after, so a file that changes while it is read is rejected.
load_file:
    ENTER
    lea rdi, [path]
    mov esi, OPEN_FLAGS
    xor eax, eax
    C open
    test eax, eax
    jns .opened
    C __errno_location
    cmp dword [rax], ENOENT
    jne .io
    mov byte [is_new], 1
    xor eax, eax
    RETURN
.opened:
    mov [rbp-8], eax
    mov edi, eax
    lea rsi, [original]
    C fstat
    test eax, eax
    jnz .close_io
    mov eax, [original+ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFREG
    jne .close_type
    mov rax, [original+ST_SIZE]
    cmp rax, CAP
    ja .close_type
    mov qword [rbp-16], 0           ; bytes read so far
.read:
    mov rdx, [original+ST_SIZE]
    sub rdx, [rbp-16]
    lea rsi, [buffer]
    add rsi, [rbp-16]
    test rdx, rdx
    jnz .chunk
    mov edx, 1
    lea rsi, [rbp-24]               ; one more byte means the file grew
.chunk:
    mov edi, [rbp-8]
    C read
    test rax, rax
    jg .got
    jz .loaded
    C __errno_location
    cmp dword [rax], EINTR
    je .read
    jmp .close_io
.got:
    mov rdx, [rbp-16]
    cmp rdx, [original+ST_SIZE]
    je .close_io
    add [rbp-16], rax
    jmp .read
.loaded:
    mov rdx, [rbp-16]
    cmp rdx, [original+ST_SIZE]
    jne .close_io                   ; the file shrank
    mov edi, [rbp-8]
    lea rsi, [current]
    C fstat
    test eax, eax
    jnz .close_io
    call same_file
    test eax, eax
    jz .close_io
    mov edi, [rbp-8]
    C close
    test eax, eax
    jnz .io
    lea rdi, [buffer]
    xor esi, esi
    mov rdx, [original+ST_SIZE]
    C memchr
    test rax, rax
    jnz .type
    lea rdi, [buffer]
    mov esi, 10
    mov rdx, [original+ST_SIZE]
    C memchr
    lea rdx, [buffer]
    cmp rax, rdx
    jbe .place                      ; no newline, or one at byte zero
    cmp byte [rax-1], 13
    sete byte [prefer_crlf]
.place:
    call check_text
    test eax, eax
    jnz .return
    mov rax, [original+ST_SIZE]
    mov [size], rax
    xor eax, eax
.return:
    RETURN
.close_io:
    mov edi, [rbp-8]
    C close
.io:
    mov eax, 1
    RETURN
.close_type:
    mov edi, [rbp-8]
    C close
.type:
    mov eax, 2
    RETURN

; check_text() -> 0 when the loaded bytes are strict UTF-8 (no overlong forms,
; surrogates or code points above U+10FFFF) with one kind of line ending:
; LF, or CR LF when the first line ends in CR LF. 3 for bad UTF-8, 4 for mixed
; line endings. One pass over the buffer.
check_text:
    lea rsi, [buffer]
    mov rdi, rsi
    add rdi, [original+ST_SIZE]     ; end of the text
    movzx r8d, byte [prefer_crlf]
.next:
    cmp rsi, rdi
    jae .ok
    movzx eax, byte [rsi]
    cmp al, 0x80
    jae .multibyte
    inc rsi
    cmp al, 10
    je .lf
    cmp al, 13
    jne .next
    test r8d, r8d                   ; CR: only as CR LF in a CRLF file
    jz .mixed
    cmp rsi, rdi
    jae .mixed
    cmp byte [rsi], 10
    jne .mixed
    inc rsi                         ; the LF belongs to this pair
    jmp .next
.lf:
    test r8d, r8d                   ; an LF without CR in a CRLF file
    jnz .mixed
    jmp .next
.multibyte:
    mov edx, 0x80                   ; range of the second byte: EDX to R9D
    mov r9d, 0xbf
    cmp al, 0xc2
    jb .invalid
    mov ecx, 2
    cmp al, 0xdf
    jbe .sequence
    mov ecx, 3
    cmp al, 0xef
    ja .four
    cmp al, 0xe0
    jne .not_e0
    mov edx, 0xa0                   ; overlong below U+0800
.not_e0:
    cmp al, 0xed
    jne .sequence
    mov r9d, 0x9f                   ; surrogates U+D800 to U+DFFF
    jmp .sequence
.four:
    mov ecx, 4
    cmp al, 0xf4
    ja .invalid
    jb .not_f4
    mov r9d, 0x8f                   ; above U+10FFFF
.not_f4:
    cmp al, 0xf0
    jne .sequence
    mov edx, 0x90                   ; overlong below U+10000
.sequence:
    mov rax, rdi
    sub rax, rsi
    cmp rax, rcx
    jb .invalid                     ; cut off at the end of the file
    movzx eax, byte [rsi+1]
    cmp eax, edx
    jb .invalid
    cmp eax, r9d
    ja .invalid
    mov r10d, 2
.continuation:
    cmp r10, rcx
    jae .advance
    movzx eax, byte [rsi+r10]
    and eax, 0xc0
    cmp eax, 0x80
    jne .invalid
    inc r10
    jmp .continuation
.advance:
    add rsi, rcx
    jmp .next
.ok:
    xor eax, eax
    ret
.invalid:
    mov eax, 3
    ret
.mixed:
    mov eax, 4
    ret

; Compare device, inode, links, mode, size, modification and change times.
; Access time is intentionally excluded because our own reads can update it.
same_file:
    xor eax, eax
%assign off 0
%rep 3
    mov rdx, [original+off]
    cmp rdx, [current+off]
    jne .return
%assign off off+8
%endrep
    mov edx, [original+ST_MODE]
    cmp edx, [current+ST_MODE]
    jne .return
    mov rdx, [original+ST_SIZE]
    cmp rdx, [current+ST_SIZE]
    jne .return
%assign off ST_MTIME
%rep 4
    mov rdx, [original+off]
    cmp rdx, [current+off]
    jne .return
%assign off off+8
%endrep
    inc eax
.return:
    ret

; save_file(data, length) -> NULL or a message. Writes a unique sibling,
; syncs it, then installs it atomically with rename(). A new file uses link()
; instead, so a file created by someone else in the meantime is never replaced.
save_file:
    ENTER
    mov [rbp-32], rdi
    mov [rbp-40], rsi
    FAIL save_msg
    cmp byte [is_new], 0
    jne .temp
    mov rax, [original+ST_NLINK]
    cmp rax, 1
    je .temp
    test rax, rax                   ; zero marks a failed post-save check
    jz .refused
    FAIL hardlink_msg
    jmp .return
.refused:
    FAIL changed_msg
    jmp .return
.temp:
    lea rdi, [path]
    mov esi, '/'
    C strrchr
    xor edx, edx
    test rax, rax
    jz .name
    mov rdx, rax
    lea rcx, [path]
    sub rdx, rcx
    inc rdx
    cmp rdx, PATH_CAP-tmp_pattern_len
    ja .return
.name:
    mov [rbp-16], rdx
    lea rdi, [tmp_path]
    lea rsi, [path]
    C memcpy
    lea rdi, [tmp_path]
    add rdi, [rbp-16]
    lea rsi, [tmp_pattern]
    mov edx, tmp_pattern_len
    C memcpy
    lea rdi, [tmp_path]
    C mkstemp
    test eax, eax
    js .return
    mov [rbp-8], eax
    mov edi, eax
    mov rsi, [rbp-32]
    mov rdx, [rbp-40]
    call write_all
    test eax, eax
    jnz .close_fail
    cmp byte [is_new], 0
    jne .sync
    mov edi, [rbp-8]
    mov esi, [original+ST_MODE]
    and esi, 0777o
    C fchmod
    test eax, eax
    jnz .close_fail
.sync:
    mov edi, [rbp-8]
    C fsync
    test eax, eax
    jnz .close_fail
    mov edi, [rbp-8]
    lea rsi, [last_saved]
    C fstat
    test eax, eax
    jnz .close_fail
    mov edi, [rbp-8]
    C close
    test eax, eax
    jnz .unlink
    cmp byte [is_new], 0
    jne .install_new
    lea rdi, [path]
    lea rsi, [current]
    C lstat
    test eax, eax
    jnz .changed
    call same_file
    test eax, eax
    jz .changed
    lea rdi, [tmp_path]
    lea rsi, [path]
    C rename
    test eax, eax
    jz .installed
    jmp .unlink
.install_new:
    lea rdi, [tmp_path]
    lea rsi, [path]
    C link
    test eax, eax
    jnz .unlink
    lea rdi, [tmp_path]
    C unlink
.installed:
    ; Saved. A later save compares against the exact inode just installed.
    mov qword [rbp-24], 0
    mov byte [is_new], 0
    lea rdi, [path]
    lea rsi, [current]
    C lstat
    test eax, eax
    jnz .unverified
    ; A rename or link can update ctime, so verify identity and mtime.
%assign off 0
%rep 2
    mov rax, [last_saved+off]
    cmp rax, [current+off]
    jne .unverified
%assign off off+8
%endrep
    mov rax, [last_saved+ST_SIZE]
    cmp rax, [current+ST_SIZE]
    jne .unverified
    mov rax, [last_saved+ST_MTIME]
    cmp rax, [current+ST_MTIME]
    jne .unverified
    mov rax, [last_saved+ST_MTIME+8]
    cmp rax, [current+ST_MTIME+8]
    jne .unverified
    lea rdi, [original]
    lea rsi, [current]
    mov edx, STAT_BYTES
    C memcpy
    jmp .return
.unverified:
    ; Someone changed the file right after our save: refuse the next one.
    mov qword [original+ST_NLINK], 0
    jmp .return
.changed:
    FAIL changed_msg
    jmp .unlink
.close_fail:
    mov edi, [rbp-8]
    C close
.unlink:
    lea rdi, [tmp_path]
    C unlink
.return:
    mov rax, [rbp-24]
    RETURN

section .note.GNU-stack noalloc noexec nowrite progbits
