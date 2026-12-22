; Textembly's file core, x86-64 Linux, NASM syntax, System V AMD64 ABI.
; The FLTK window (textembly.cpp) calls it to load, check and save one file.
; libc supplies the system calls. State is global: one document at a time.

default rel
global core_open, core_data, core_endings, core_is_new, core_path, core_state
global core_unchanged, core_save
extern open, read, write, close, fstat, lstat, memchr, memcpy, strlen, strrchr
extern realpath, access, umask, mkstemp, fchown, fchmod, fsync, rename
extern renameat2, link, unlink, __errno_location

%define CAP (64*1024*1024)
%define PATH_CAP 4096
%define EINTR 4
%define ENOENT 2
%define EEXIST 17
%define EINVAL 22
%define OPEN_FLAGS 0xa0800      ; O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
%define FOLDER_FLAGS 0x90000    ; O_CLOEXEC | O_DIRECTORY
%define W_OK 2
%define AT_FDCWD -100
%define RENAME_NOREPLACE 1
; what core_save returns
%define SAVED 0
%define FAILED 1
%define CHANGED 2
%define HARD_LINKS 3
%define TOO_LARGE 4
%define S_IFMT 0xf000
%define S_IFREG 0x8000
; glibc x86-64 layout of struct stat
%define ST_NLINK 16
%define ST_MODE 24
%define ST_UID 28               ; the group follows at 32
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
; Inside save_file: what it returns if the save stops here.
%macro RESULT 1
    mov dword [rbp-24], %1
%endmacro

section .rodata
tmp_pattern: db '.textembly-XXXXXX',0
tmp_pattern_len equ $ - tmp_pattern

section .bss align=4096
buffer: resb CAP+1              ; the text and a zero byte after it
alignb 4096                     ; the window may give the buffer's pages back
size: resq 1
current: resb STAT_BYTES
last_saved: resb STAT_BYTES
tmp_path: resb PATH_CAP
state:                          ; which file is open, see core_state
is_new: resb 1
endings: resb 1
alignb 8
original: resb STAT_BYTES
path: resb PATH_CAP
state_end:

section .text
; core_open(path) -> 0 when loaded (or absent, which starts a new file),
; 1 when it cannot be opened or read (errno says why, 0 when it changed during
; the read), 2 when it is not a regular file of at most 64 MiB without NUL
; bytes, 3 when it is not valid UTF-8 (the bytes are there to look at).
; A symbolic link opens the file it points to. Each call starts a fresh
; document, and after a failed one core_save refuses to write.
core_open:
    ENTER
    mov qword [size], 0
    mov byte [is_new], 0
    mov byte [endings], 0
    mov qword [original+ST_NLINK], 0
    mov [rbp-8], rdi
    C strlen
    test rax, rax
    jz .invalid
    cmp rax, PATH_CAP-1
    ja .invalid
    mov [rbp-16], rax
    mov rdi, [rbp-8]
    lea rsi, [path]
    C realpath
    test rax, rax
    jnz .resolved
    C __errno_location
    cmp dword [rax], ENOENT         ; a new file keeps the path as given
    jne .invalid
    mov rdx, [rbp-16]
    inc rdx
    mov rsi, [rbp-8]
    lea rdi, [path]
    C memcpy
.resolved:
    C __errno_location
    mov dword [rax], 0
    call load_file
    test eax, eax
    jz .return
    mov qword [original+ST_NLINK], 0
.return:
    RETURN
.invalid:
    mov eax, 1
    RETURN

; core_data() -> the loaded bytes in RAX and their length in RDX. A zero byte
; follows them.
core_data:
    lea rax, [buffer]
    mov rdx, [size]
    ret

; core_endings() -> 0 when lines end in LF, 1 for CR LF, 2 for a mix.
core_endings:
    movzx eax, byte [endings]
    ret

; core_is_new() -> 1 while the file does not exist yet.
core_is_new:
    movzx eax, byte [is_new]
    ret

; core_path() -> the path of the open file, with links resolved.
core_path:
    lea rax, [path]
    ret

; core_state() -> which file is open and how it looked on disk, as bytes in
; RAX and their length in RDX. Writing them back undoes a later core_open.
core_state:
    lea rax, [state]
    mov edx, state_end - state
    ret

; core_unchanged() -> 1 while the file on disk is the one loaded or saved last.
core_unchanged:
    ENTER
    lea rdi, [path]
    lea rsi, [current]
    C lstat
    test eax, eax
    jnz .no
    call same_file
    RETURN
.no:
    xor eax, eax
    RETURN

; core_save(data, length) -> SAVED, FAILED (errno says why), CHANGED when the
; file on disk is not the one that was opened, HARD_LINKS or TOO_LARGE.
core_save:
    cmp rsi, CAP
    jbe save_file
    mov eax, TOO_LARGE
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
    mov rax, [original+ST_SIZE]
    mov [size], rax
    lea rdx, [buffer]
    mov byte [rdx+rax], 0
    call check_text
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
; surrogates or code points above U+10FFFF), else 3. Notes the kind of line
; endings on the way. One pass over the buffer.
check_text:
    lea rsi, [buffer]
    mov rdi, rsi
    add rdi, [size]                 ; end of the text
    xor r8d, r8d                    ; seen: 1 for LF, 2 for CR LF, 4 for a lone CR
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
    cmp byte [rsi], 10              ; at the end this reads the zero byte
    jne .lone_cr
    inc rsi                         ; the LF belongs to this pair
    or r8d, 2
    jmp .next
.lone_cr:
    or r8d, 4
    jmp .next
.lf:
    or r8d, 1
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
    cmp r8d, 1
    jbe .return                     ; no line break, or only LF
    inc byte [endings]
    cmp r8d, 2
    je .return
    inc byte [endings]
.return:
    ret
.invalid:
    mov eax, 3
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

; save_file(data, length) -> as core_save. Writes a unique sibling, syncs it,
; then installs it atomically. A new file goes in place only while its name is
; still free, so a file created by someone else in the meantime is kept.
save_file:
    ENTER
    mov [rbp-32], rdi
    mov [rbp-40], rsi
    cmp byte [is_new], 0
    jne .temp
    RESULT CHANGED
    call core_unchanged
    test eax, eax
    jz .return
    cmp qword [original+ST_NLINK], 1
    je .permitted
    RESULT HARD_LINKS
    jmp .return
.permitted:
    RESULT FAILED                   ; a rename would ignore a write-protected file
    lea rdi, [path]
    mov esi, W_OK
    C access
    test eax, eax
    jnz .return
.temp:
    RESULT FAILED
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
    mov [rbp-16], rdx               ; length of the folder part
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
    jne .new_mode
    ; Owner, group and permissions as before. Only a difference is set, because
    ; some file systems have none of them to change.
    mov edi, [rbp-8]
    lea rsi, [last_saved]
    C fstat
    test eax, eax
    jnz .close_fail
    mov rax, [original+ST_UID]
    cmp rax, [last_saved+ST_UID]
    je .mode
    mov edi, [rbp-8]
    mov esi, [original+ST_UID]
    mov edx, [original+ST_UID+4]
    C fchown
    test eax, eax
    jnz .close_fail
.mode:
    mov eax, [original+ST_MODE]
    cmp eax, [last_saved+ST_MODE]
    je .sync
    mov edi, [rbp-8]
    mov esi, eax
    and esi, 0777o
    C fchmod
    test eax, eax
    jnz .close_fail
    jmp .sync
.new_mode:
    ; The permissions any program gives a new file: 0666 less the umask.
    xor edi, edi
    C umask
    mov [rbp-20], eax
    mov edi, eax
    C umask
    mov esi, [rbp-20]
    not esi
    and esi, 0666o
    mov edi, [rbp-8]
    C fchmod                        ; where this fails the file stays private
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
    call core_unchanged
    test eax, eax
    jz .changed
    lea rdi, [tmp_path]
    lea rsi, [path]
    C rename
    test eax, eax
    jz .installed
    jmp .unlink
.install_new:
    mov edi, AT_FDCWD
    lea rsi, [tmp_path]
    mov edx, AT_FDCWD
    lea rcx, [path]
    mov r8d, RENAME_NOREPLACE
    C renameat2
    test eax, eax
    jz .installed
    C __errno_location
    cmp dword [rax], EINVAL         ; a file system without it, such as NTFS
    jne .taken
    lea rdi, [tmp_path]
    lea rsi, [path]
    C link
    test eax, eax
    jnz .taken
    lea rdi, [tmp_path]
    C unlink
    jmp .installed
.taken:
    C __errno_location
    cmp dword [rax], EEXIST
    je .changed
    jmp .unlink
.installed:
    RESULT SAVED
    mov byte [is_new], 0
    ; Sync the folder too, so the new name survives a power cut.
    lea rdi, [tmp_path]
    mov rax, [rbp-16]
    test rax, rax
    jnz .folder
    mov byte [rdi], '.'
    inc eax
.folder:
    mov byte [rdi+rax], 0
    mov esi, FOLDER_FLAGS
    xor eax, eax
    C open
    test eax, eax
    js .verify
    mov [rbp-8], eax
    mov edi, eax
    C fsync
    mov edi, [rbp-8]
    C close
.verify:
    ; A later save compares against the exact inode just installed.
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
    RESULT CHANGED
    jmp .unlink
.close_fail:
    mov edi, [rbp-8]
    C close
.unlink:
    lea rdi, [tmp_path]
    C unlink
.return:
    mov eax, [rbp-24]
    RETURN

section .note.GNU-stack noalloc noexec nowrite progbits
