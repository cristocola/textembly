; Textembly, x86-64 Linux, NASM syntax, System V AMD64 ABI.
; All editor code is assembly. libc supplies POSIX I/O and byte primitives.
; Local routines use SysV register ownership unless noted. The ENTER macro
; leaves the stack aligned for calls. State is single-threaded except flags.

default rel
%ifndef WINDOW_CORE
global main
%else
global window_file_open, window_file_data, window_file_save, window_file_crlf, window_file_is_new
%endif
extern open, read, write, close, fstat, lstat, memchr, memrchr, memmove
extern strlen, strcmp, strrchr, memcpy, mkstemp, fchmod, fsync, rename, link, unlink
extern isatty, tcgetattr, tcsetattr, cfmakeraw, ioctl, sigaction, __errno_location
extern setlocale, wcwidth

%define CAP (64*1024*1024)
%define IN_CAP 4096
%define FRAME_CAP (1024*1024)
%define MAX_ROWS 200
%define MAX_COLS 1000
%define EINTR 4
%define ENOENT 2
%define OPEN_FLAGS 0xa0800      ; O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
%define S_IFMT 0xf000
%define S_IFREG 0x8000
%define TIOCGWINSZ 0x5413
; glibc x86-64 layouts for struct stat and struct termios
%define ST_NLINK 16
%define ST_MODE 24
%define ST_SIZE 48
%define ST_MTIME 88
%define ST_CTIME 104
%define STAT_BYTES 144
%define C_VTIME 22
%define C_VMIN 23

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
%macro MSG 1
    lea rax, [%1]
    mov [status], rax
%endmacro

section .rodata
help: db 'Usage: textembly FILE',10,'       textembly -- FILE',10,0
help_arg: db '--help',0
separator: db '--',0
empty: db 0
start_screen: db 27,'[?1049h',27,'[?7l',27,'[?2004h',0
end_screen: db 27,'[0m',27,'[?2004l',27,'[?7h',27,'[?25h',27,'[?1049l',0
frame_begin: db 27,'[?25l',27,'[H',0
clear_line: db 27,'[K',0
status_begin: db 27,'[7m',27,'[K',0
status_end: db 27,'[0m',0
cursor_show: db 27,'[?25h',0
crlf: db 13,10,0
esc_csi: db 27,'[',0
controls: db '^S Save  ^Q Quit',0
status_gap: db '  ',0
modified: db '  [modified]',0
new_file: db '  [new]',0
saved_msg: db '  Saved',0
quit_msg: db '  Unsaved changes. Ctrl+Q again to discard.',0
full_msg: db '  File limit reached (64 MiB)',0
save_msg: db '  Save failed. Changes are still in memory.',0
changed_msg: db '  File changed on disk. Save cancelled.',0
hardlink_msg: db '  Save cancelled: file has multiple hard links.',0
unverified_msg: db '  Saved, but the file changed on disk right after. Reopen it to save again.',0
open_error: db 'textembly: cannot open or read file',10,0
file_error: db 'textembly: expected a regular text file (no NUL bytes, max 64 MiB)',10,0
terminal_error: db 'textembly: requires an interactive terminal',10,0
io_error: db 'textembly: terminal I/O failed',10,0
tmp_pattern: db '.textembly-XXXXXX',0
tmp_pattern_len equ $ - tmp_pattern
paste_end: db 27,'[201~'

section .bss
alignb 16
buffer: resb CAP
; Live file bytes are buffer[0:lo] + buffer[hi:CAP]. Cursor is lo.
lo: resq 1
hi: resq 1
path: resq 1
status: resq 1
view_top: resq 1
view_x: resq 1
vertical_goal: resq 1
out_len: resq 1
in_pos: resq 1
in_len: resq 1
rows: resd 1
cols: resd 1
cursor_y: resd 1
cursor_x: resd 1
need_draw: resb 1
changed: resb 1
is_new: resb 1
prefer_crlf: resb 1
quit_armed: resb 1
stop_signal: resb 1
resize_pending: resb 1
terminal_raw: resb 1
escape_state: resb 1
escape_digits: resd 1
escape_modifier: resb 1
paste_active: resb 1
paste_match: resb 1
paste_cr: resb 1
alignb 8
winsize: resb 8
old_tty: resb 64
raw_tty: resb 64
sigact: resb 152
original: resb STAT_BYTES
current: resb STAT_BYTES
last_saved: resb STAT_BYTES
tmp_path: resb 4096
input: resb IN_CAP
frame: resb FRAME_CAP

section .text
%ifndef WINDOW_CORE
main:
    ENTER
    cmp edi, 2
    je .one
    cmp edi, 3
    jne .usage
    mov rax, [rsi+16]
    mov [path], rax
    mov rdi, [rsi+8]
    lea rsi, [separator]
    C strcmp
    test eax, eax
    jz .setup
    jmp .usage
.one:
    mov rdi, [rsi+8]
    mov [path], rdi
    lea rsi, [help_arg]
    C strcmp
    test eax, eax
    jnz .setup
    xor edi, edi
    jmp .print_help
.usage:
    mov edi, 1
.print_help:
    mov [rbp-8], edi
    inc edi
    lea rsi, [help]
    call print_string
    mov eax, [rbp-8]
    RETURN
.setup:
    mov rdi, [path]
    C strlen
    test rax, rax
    jz .open_error
    cmp rax, 4095
    ja .open_error
    mov edi, 0
    C isatty
    test eax, eax
    jz .terminal_error
    mov edi, 1
    C isatty
    test eax, eax
    jz .terminal_error
    call load_file
    cmp eax, 2
    je .file_error
    test eax, eax
    jnz .open_error
    mov edi, 0                      ; LC_CTYPE
    lea rsi, [empty]
    C setlocale
    call init_terminal
    test eax, eax
    jnz .terminal_error
    mov qword [vertical_goal], -1
    mov byte [resize_pending], 1
.loop:
    cmp byte [stop_signal], 0
    jne .signalled
    cmp byte [resize_pending], 0
    je .keys
    call terminal_size
.keys:
    mov rax, [in_pos]
    cmp rax, [in_len]
    jb .dispatch
    cmp byte [need_draw], 0
    je .read
    call draw
    test eax, eax
    jnz .io_error
.read:
    cmp byte [stop_signal], 0
    jne .signalled
    cmp byte [resize_pending], 0
    jne .loop
    xor edi, edi
    lea rsi, [input]
    mov edx, IN_CAP
    C read
    test rax, rax
    jg .read_ok
    jz .io_error
    C __errno_location
    cmp dword [rax], EINTR
    je .loop
    jmp .io_error
.read_ok:
    mov [in_len], rax
    xor eax, eax
.dispatch:
    lea rdx, [input]
    movzx edi, byte [rdx+rax]
    inc rax
    mov [in_pos], rax
    call handle_key
    test eax, eax
    jz .loop
    xor eax, eax
    jmp .exit
.signalled:
    movzx eax, byte [stop_signal]
    add eax, 128
    jmp .exit
.io_error:
    call restore_terminal
    lea rsi, [io_error]
    jmp .fail
.open_error:
    lea rsi, [open_error]
    jmp .fail
.file_error:
    lea rsi, [file_error]
    jmp .fail
.terminal_error:
    lea rsi, [terminal_error]
.fail:
    mov edi, 2
    call print_string
    mov eax, 1
    RETURN
.exit:
    mov [rbp-8], eax
    call restore_terminal
    mov eax, [rbp-8]
    RETURN
%else
; Window backend uses the same file state and atomic save as the terminal.
; Open is called once per process. Data lives until the first save.
window_file_open:
    ENTER
    mov [path], rdi
    C strlen
    test rax, rax
    jz .invalid
    cmp rax, 4095
    ja .invalid
    call load_file
    RETURN
.invalid:
    mov eax, 1
    RETURN

; Return the contiguous initial bytes in RAX and their length in RDX.
window_file_data:
    lea rax, [buffer]
    add rax, [hi]
    mov edx, CAP
    sub rdx, [hi]
    ret

window_file_crlf:
    movzx eax, byte [prefer_crlf]
    ret

window_file_is_new:
    movzx eax, byte [is_new]
    ret

; window_file_save(data, length) -> NULL or an error message. The FLTK
; window keeps the document alive even when saving fails. The copy resets the gap.
window_file_save:
    ENTER
    cmp rsi, CAP
    ja .full
    mov [lo], rsi
    mov qword [hi], CAP
    mov rdx, rsi
    mov rsi, rdi
    lea rdi, [buffer]
    C memcpy
    mov byte [changed], 1
    call save_file
    xor eax, eax
    cmp byte [changed], 0
    je .return
    mov rax, [status]
    add rax, 2                     ; omit terminal status padding
.return:
    RETURN
.full:
    lea rax, [full_msg+2]
    RETURN
%endif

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

print_string:
    ENTER
    mov [rbp-8], edi
    mov [rbp-16], rsi
    mov rdi, rsi
    C strlen
    mov rdx, rax
    mov edi, [rbp-8]
    mov rsi, [rbp-16]
    call write_all
    RETURN

; Load once into the right side of the gap, with the cursor at byte zero.
; Probe for EOF and compare metadata to reject an inconsistent snapshot.
load_file:
    ENTER
    mov qword [hi], CAP
    mov rdi, [path]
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
    mov rdx, CAP
    sub rdx, rax
    mov [hi], rdx
    mov [rbp-16], rdx               ; next physical write offset
.read:
    mov rdx, CAP
    sub rdx, [rbp-16]
    lea rsi, [buffer]
    add rsi, [rbp-16]
    test rdx, rdx
    jnz .chunk
    mov edx, 1
    lea rsi, [rbp-24]               ; detect growth beyond the stat size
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
    cmp qword [rbp-16], CAP
    je .close_io
    add [rbp-16], rax
    jmp .read
.loaded:
    cmp qword [rbp-16], CAP
    jne .close_io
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
    add rdi, [hi]
    xor esi, esi
    mov rdx, [original+ST_SIZE]
    C memchr
    test rax, rax
    jnz .type
    lea rdi, [buffer]
    add rdi, [hi]
    mov esi, 10
    mov rdx, [original+ST_SIZE]
    C memchr
    lea rdx, [buffer]
    add rdx, [hi]
    cmp rax, rdx
    jbe .place
    cmp byte [rax-1], 13
    sete byte [prefer_crlf]
.place:
    xor eax, eax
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

; Save into a unique sibling, sync its contents, then install atomically.
; A new file uses link() so a file created concurrently cannot be replaced.
save_file:
    ENTER
    MSG save_msg
    cmp byte [is_new], 0
    jne .temp
    mov rax, [original+ST_NLINK]
    cmp rax, 1
    je .temp
    MSG hardlink_msg
    test rax, rax                   ; zero marks a failed post-save check
    jnz .return
    MSG changed_msg
    RETURN
.temp:
    mov rdi, [path]
    mov esi, '/'
    C strrchr
    xor edx, edx
    test rax, rax
    jz .name
    mov rdx, rax
    sub rdx, [path]
    inc rdx
    cmp rdx, 4096-tmp_pattern_len
    ja .return
.name:
    mov [rbp-16], rdx
    lea rdi, [tmp_path]
    mov rsi, [path]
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
    lea rsi, [buffer]
    mov rdx, [lo]
    call write_all
    test eax, eax
    jnz .close_fail
    mov edi, [rbp-8]
    lea rsi, [buffer]
    add rsi, [hi]
    mov edx, CAP
    sub rdx, [hi]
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
    mov rdi, [path]
    lea rsi, [current]
    C lstat
    test eax, eax
    jnz .changed
    call same_file
    test eax, eax
    jz .changed
    lea rdi, [tmp_path]
    mov rsi, [path]
    C rename
    test eax, eax
    jz .installed
    jmp .unlink
.install_new:
    lea rdi, [tmp_path]
    mov rsi, [path]
    C link
    test eax, eax
    jnz .unlink
    lea rdi, [tmp_path]
    C unlink
.installed:
    ; A later save compares against the exact inode we just installed.
    mov byte [changed], 0
    mov byte [is_new], 0
    MSG saved_msg
    mov rdi, [path]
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
    RETURN
.unverified:
    mov qword [original+ST_NLINK], 0
    MSG unverified_msg
    RETURN
.changed:
    MSG changed_msg
    jmp .unlink
.close_fail:
    mov edi, [rbp-8]
    C close
.unlink:
    lea rdi, [tmp_path]
    C unlink
.return:
    RETURN

; The signal handler records work for the main loop, which restores the tty.
init_terminal:
    ENTER
    xor edi, edi
    lea rsi, [old_tty]
    C tcgetattr
    test eax, eax
    jnz .return
    lea rdi, [raw_tty]
    lea rsi, [old_tty]
    mov edx, 64
    C memcpy
    lea rdi, [raw_tty]
    C cfmakeraw
    mov byte [raw_tty+C_VTIME], 0
    mov byte [raw_tty+C_VMIN], 1
    lea rax, [signal_handler]
    mov [sigact], rax
%macro INSTALL 1
    mov edi, %1
    lea rsi, [sigact]
    xor edx, edx
    C sigaction
    test eax, eax
    jnz .return
%endmacro
    INSTALL 1                       ; SIGHUP
    INSTALL 2                       ; SIGINT
    INSTALL 3                       ; SIGQUIT
    INSTALL 13                      ; SIGPIPE
    INSTALL 15                      ; SIGTERM
    INSTALL 28                      ; SIGWINCH
    xor edi, edi
    xor esi, esi
    lea rdx, [raw_tty]
    C tcsetattr
    test eax, eax
    jnz .return
    mov byte [terminal_raw], 1
    mov edi, 1
    lea rsi, [start_screen]
    call print_string
    test eax, eax
    jz .return
    call restore_terminal
    mov eax, -1
.return:
    RETURN

signal_handler:
    cmp edi, 28
    jne .stop
    mov byte [resize_pending], 1
    ret
.stop:
    mov [stop_signal], dil
    ret

restore_terminal:
    ENTER
    cmp byte [terminal_raw], 0
    je .return
    mov edi, 1
    lea rsi, [end_screen]
    call print_string
.retry:
    xor edi, edi
    xor esi, esi
    lea rdx, [old_tty]
    C tcsetattr
    test eax, eax
    jz .return
    C __errno_location
    cmp dword [rax], EINTR
    je .retry
.return:
    RETURN

terminal_size:
    ENTER
    mov byte [resize_pending], 0
    xor edi, edi
    mov esi, TIOCGWINSZ
    lea rdx, [winsize]
    xor eax, eax
    C ioctl
    test eax, eax
    jnz .defaults
    mov eax, 24
    mov edx, 80
    movzx ecx, word [winsize]
    test ecx, ecx
    cmovnz eax, ecx
    movzx ecx, word [winsize+2]
    test ecx, ecx
    cmovnz edx, ecx
    jmp .clamp
.defaults:
    mov eax, 24
    mov edx, 80
.clamp:
    mov ecx, MAX_ROWS
    cmp eax, ecx
    cmova eax, ecx
    mov ecx, MAX_COLS
    cmp edx, ecx
    cmova edx, ecx
    mov [rows], eax
    mov [cols], edx
    mov byte [need_draw], 1
    RETURN

; Return the logical document length in RAX. No other registers modified.
text_size:
    mov eax, CAP
    sub rax, [hi]
    add rax, [lo]
    ret

; byte_at(offset) -> unsigned byte or -1 at EOF. Clobbers RAX, RDX only.
byte_at:
    mov rax, rdi
    cmp rax, [lo]
    jb .lookup
    sub rax, [lo]
    add rax, [hi]
    cmp rax, CAP
    jae .eof
.lookup:
    lea rdx, [buffer]
    movzx eax, byte [rdx+rax]
    ret
.eof:
    mov eax, -1
    ret

; decode(offset) -> EAX Unicode scalar, EDX byte count (0 at EOF).
; Invalid bytes are rendered individually as '?' and remain unchanged on disk.
decode:
    ENTER
    call byte_at
    test eax, eax
    js .eof
    cmp eax, 0x80
    jb .single
    cmp eax, 0xc2
    jb .invalid
    cmp eax, 0xe0
    jb .two
    cmp eax, 0xf0
    jb .three
    cmp eax, 0xf5
    jae .invalid
    and eax, 7
    mov ecx, 4
    mov esi, 0x10000
    jmp .multi
.three:
    and eax, 15
    mov ecx, 3
    mov esi, 0x800
    jmp .multi
.two:
    and eax, 31
    mov ecx, 2
    mov esi, 0x80
.multi:
    mov r8d, eax
    mov r9d, 1
.next:
    inc rdi
    call byte_at
    mov edx, eax
    and edx, -64
    cmp edx, 0x80
    jne .invalid
    and eax, 63
    shl r8d, 6
    or r8d, eax
    inc r9d
    cmp r9d, ecx
    jb .next
    mov eax, r8d
    cmp eax, esi
    jb .invalid
    cmp eax, 0x10ffff
    ja .invalid
    lea edx, [rax-0xd800]
    cmp edx, 0x7ff
    jbe .invalid
    mov edx, ecx
    RETURN
.eof:
    xor edx, edx
    RETURN
.invalid:
    mov eax, -2
.single:
    mov edx, 1
    RETURN

; next_char and prev_char return logical edit positions. CRLF is one newline.
next_char:
    ENTER
    call byte_at
    cmp eax, 13
    jne .decode
    inc rdi
    call byte_at
    dec rdi
    cmp eax, 10
    jne .decode
    lea rax, [rdi+2]
    RETURN
.decode:
    mov [rbp-8], rdi
    call decode
    mov rax, [rbp-8]
    add rax, rdx
    RETURN

prev_char:
    ENTER
    xor eax, eax
    test rdi, rdi
    jz .return
    dec rdi
    mov [rbp-8], rdi
    call byte_at
    cmp eax, 10
    jne .utf
    test rdi, rdi
    jz .fallback
    dec rdi
    call byte_at
    cmp eax, 13
    je .found
    jmp .fallback
.utf:
    mov ecx, 3
.scan:
    and eax, 0xc0
    cmp eax, 0x80
    jne .verify
    test rdi, rdi
    jz .fallback
    dec rdi
    call byte_at
    dec ecx
    jnz .scan
.verify:
    mov [rbp-16], rdi
    call decode
    mov rdi, [rbp-16]
    lea rax, [rdi+rdx-1]
    cmp rax, [rbp-8]
    je .found
.fallback:
    mov rax, [rbp-8]
    RETURN
.found:
    mov rax, rdi
.return:
    RETURN

; Move the gap to a logical offset, moving only the bytes crossed.
move_gap:
    ENTER
    mov [rbp-8], rdi
    mov rdx, rdi
    sub rdx, [lo]
    jz .done
    js .left
    mov [rbp-16], rdx
    lea rax, [buffer]
    mov rdi, [lo]
    add rdi, rax
    mov rsi, [hi]
    add rsi, rax
    jmp .copy
.left:
    mov [rbp-16], rdx
    neg rdx
    lea rax, [buffer]
    lea rsi, [rax+rdi]
    add rax, [hi]
    sub rax, rdx
    mov rdi, rax
.copy:
    C memmove
    mov rdx, [rbp-16]
    add [hi], rdx
    mov rax, [rbp-8]
    mov [lo], rax
.done:
    RETURN

; line_start(offset): search backward on each live side of the gap.
line_start:
    ENTER
    mov rdx, rdi
    sub rdx, [lo]
    jbe .left
    lea rdi, [buffer]
    add rdi, [hi]
    mov [rbp-8], rdi
    mov esi, 10
    C memrchr
    test rax, rax
    jz .whole_left
    sub rax, [rbp-8]
    add rax, [lo]
    inc rax
    RETURN
.whole_left:
    mov rdi, [lo]
.left:
    mov rdx, rdi
    lea rdi, [buffer]
    mov esi, 10
    C memrchr
    test rax, rax
    jz .return
    lea rdx, [buffer]
    sub rax, rdx
    inc rax
.return:
    RETURN

; line_end(offset): logical newline position, or file length at EOF.
line_end:
    ENTER
    mov rdx, [lo]
    sub rdx, rdi
    jbe .right
    lea rax, [buffer]
    add rdi, rax
    mov esi, 10
    C memchr
    test rax, rax
    jnz .found_left
    mov rdi, [lo]
.right:
    sub rdi, [lo]
    add rdi, [hi]
    mov edx, CAP
    sub rdx, rdi
    lea rax, [buffer]
    add rdi, rax
    mov esi, 10
    C memchr
    test rax, rax
    jz .eof
    sub rax, [hi]
    add rax, [lo]
.found_left:
    lea rdx, [buffer]
    sub rax, rdx
    RETURN
.eof:
    call text_size
    RETURN

; editable_end(newline) excludes the CR in a CRLF pair.
editable_end:
    ENTER
    mov [rbp-8], rdi
    call byte_at
    cmp eax, 10
    jne .same
    test rdi, rdi
    jz .same
    dec rdi
    call byte_at
    cmp eax, 13
    jne .same
    mov rax, rdi
    RETURN
.same:
    mov rax, [rbp-8]
    RETURN

; Align a byte column to a character boundary. Invalid sequences stay editable.
align_position:
    ENTER
    mov [rbp-8], rdi
    call byte_at
    mov ecx, 3
.scan:
    and eax, 0xc0
    cmp eax, 0x80
    jne .check
    test rdi, rdi
    jz .same
    dec rdi
    call byte_at
    dec ecx
    jnz .scan
.check:
    mov [rbp-16], rdi
    call decode
    mov rax, [rbp-16]
    lea rdx, [rax+rdx]
    cmp rdx, [rbp-8]
    jbe .same
    RETURN
.same:
    mov rax, [rbp-8]
    RETURN

; move_vertical(direction): preserve a byte column across short lines.
move_vertical:
    ENTER
    mov [rbp-8], edi
    mov rdi, [lo]
    call line_start
    mov [rbp-16], rax
    cmp qword [vertical_goal], -1
    jne .find
    mov rdx, [lo]
    sub rdx, rax
    mov [vertical_goal], rdx
.find:
    mov rdi, rax
    cmp dword [rbp-8], 0
    jg .down
    test rdi, rdi
    jz .return
    dec rdi
    call line_start
    jmp .target
.down:
    call line_end
    mov [rbp-24], rax
    call text_size
    cmp rax, [rbp-24]
    je .return
    mov rax, [rbp-24]
    inc rax
.target:
    mov [rbp-16], rax
    mov rdi, rax
    call line_end
    mov rdi, rax
    call editable_end
    mov rdi, [rbp-16]
    add rdi, [vertical_goal]
    cmp rdi, rax
    cmova rdi, rax
    call align_position
    mov rdi, rax
    call move_gap
.return:
    RETURN

; Key dispatch returns 1 only when the caller should leave the editor.
; The parser keeps its state across reads, so split keys and pastes work.
handle_key:
    ENTER
    cmp byte [paste_active], 0
    jne .paste
    cmp byte [escape_state], 1
    je .after_esc
    cmp byte [escape_state], 2
    je .csi
    cmp byte [escape_state], 3
    je .ss3
    cmp edi, 17                    ; Ctrl+Q
    je .quit
    mov byte [quit_armed], 0
    mov byte [need_draw], 1
    mov qword [status], 0
    cmp edi, 27
    je .start_esc
    mov qword [vertical_goal], -1
    cmp edi, 19                    ; Ctrl+S
    je .save
    cmp edi, 127
    je .backspace
    cmp edi, 8
    je .backspace
    jmp .insert
.start_esc:
    mov byte [escape_state], 1
    jmp .stay
.after_esc:
    mov byte [escape_state], 0
    cmp edi, '['
    je .start_csi
    cmp edi, 'O'
    jne .literal_after_esc
    mov byte [escape_state], 3
    jmp .stay
.literal_after_esc:
    cmp edi, 27
    je .start_esc
    cmp edi, 17
    je .quit
    cmp edi, 19
    je .save
    jmp .stay
.start_csi:
    mov byte [escape_state], 2
    mov dword [escape_digits], 0
    mov byte [escape_modifier], 0
    jmp .stay
.csi:
    cmp edi, 27
    je .start_esc
    cmp edi, 0x40
    jae .csi_final
    cmp edi, '0'
    jb .csi_param
    cmp edi, '9'
    ja .csi_param
    cmp byte [escape_modifier], 0
    jne .stay
    mov eax, [escape_digits]
    cmp eax, 1000
    ja .stay
    imul eax, eax, 10
    lea eax, [rax+rdi-'0']
    mov [escape_digits], eax
    jmp .stay
.csi_param:
    mov byte [escape_modifier], 1
    jmp .stay
.csi_final:
    mov byte [escape_state], 0
    cmp edi, '~'
    jne .motion
    mov eax, [escape_digits]
    cmp eax, 200
    je .paste_begin
    cmp eax, 3
    je .delete
    cmp eax, 5
    je .page_up
    cmp eax, 6
    je .page_down
    cmp eax, 1
    je .home
    cmp eax, 7
    je .home
    cmp eax, 4
    je .end
    cmp eax, 8
    je .end
    jmp .stay
.ss3:
    mov byte [escape_state], 0
.motion:
    cmp edi, 'A'
    je .up
    cmp edi, 'B'
    je .down
    cmp edi, 'C'
    je .right
    cmp edi, 'D'
    je .left
    cmp edi, 'H'
    je .home
    cmp edi, 'F'
    je .end
    jmp .stay
.paste_begin:
    mov qword [vertical_goal], -1
    mov byte [paste_active], 1
    mov byte [paste_match], 0
    mov byte [paste_cr], 0
    jmp .stay
.paste:
    movzx eax, byte [paste_match]
    lea rdx, [paste_end]
    cmp dil, [rdx+rax]
    je .paste_match
    mov byte [paste_match], 0
    cmp edi, 27
    je .paste_match_start
    cmp edi, 10
    jne .paste_mark_cr
    cmp byte [paste_cr], 0
    je .paste_mark_cr
    mov byte [paste_cr], 0
    jmp .stay
.paste_mark_cr:
    cmp edi, 13
    sete byte [paste_cr]
    jmp .insert
.paste_match_start:
    mov byte [paste_match], 1
    jmp .stay
.paste_match:
    inc eax
    mov [paste_match], al
    cmp eax, 6
    jne .stay
    mov byte [paste_active], 0
    jmp .stay
.insert:
    cmp edi, 13
    je .newline
    cmp edi, 10
    je .newline
    cmp edi, 9
    je .insert_byte
    cmp edi, 32
    jb .stay
    cmp edi, 127
    je .stay
.insert_byte:
    mov rax, [lo]
    cmp rax, [hi]
    jae .full
    lea rdx, [buffer]
    mov [rdx+rax], dil
    inc qword [lo]
    jmp .edited
.newline:
    mov rax, [lo]
    mov rdx, [hi]
    sub rdx, rax
    movzx ecx, byte [prefer_crlf]
    cmp rdx, rcx
    jbe .full
    lea rdx, [buffer]
    test ecx, ecx
    jz .lf
    mov byte [rdx+rax], 13
    inc rax
.lf:
    mov byte [rdx+rax], 10
    inc rax
    mov [lo], rax
    jmp .edited
.backspace:
    mov rdi, [lo]
    test rdi, rdi
    jz .stay
    call prev_char
    mov [lo], rax
    jmp .edited
.delete:
    mov rdi, [lo]
    call next_char
    sub rax, [lo]
    jz .stay
    add [hi], rax
.edited:
    mov byte [changed], 1
    mov byte [need_draw], 1
    jmp .stay
.full:
    MSG full_msg
    mov byte [need_draw], 1
    jmp .stay
.save:
    cmp byte [changed], 0
    jne .do_save
    cmp byte [is_new], 0
    jne .do_save
    MSG saved_msg
    jmp .saved
.do_save:
    call save_file
.saved:
    mov byte [need_draw], 1
    jmp .stay
.quit:
    cmp byte [changed], 0
    je .exit
    cmp byte [quit_armed], 0
    jne .exit
    mov byte [quit_armed], 1
    MSG quit_msg
    mov byte [need_draw], 1
    jmp .stay
.exit:
    mov eax, 1
    RETURN
.left:
    mov rdi, [lo]
    call prev_char
    jmp .move
.right:
    mov rdi, [lo]
    call next_char
    jmp .move
.home:
    mov rdi, [lo]
    call line_start
    jmp .move
.end:
    mov rdi, [lo]
    call line_end
    mov rdi, rax
    call editable_end
.move:
    mov rdi, rax
    call move_gap
    mov qword [vertical_goal], -1
    jmp .redraw
.up:
    mov edi, -1
    jmp .vertical
.down:
    mov edi, 1
.vertical:
    call move_vertical
    jmp .redraw
.page_up:
    mov edi, -1
    jmp .page
.page_down:
    mov edi, 1
.page:
    mov [rbp-16], edi
    mov eax, [rows]
    dec eax
    jnz .page_count
    inc eax
.page_count:
    mov [rbp-24], eax
.page_loop:
    mov edi, [rbp-16]
    call move_vertical
    dec dword [rbp-24]
    jnz .page_loop
.redraw:
    mov byte [need_draw], 1
.stay:
    xor eax, eax
    RETURN

; Frame construction. Caller bounds text by terminal cells (max four bytes
; per cell), so the fixed frame has room for all rows and escape sequences.
append_char:
    mov rax, [out_len]
    lea rdx, [frame]
    mov [rdx+rax], dil
    inc qword [out_len]
    ret

append_string:
    mov rax, [out_len]
    lea rdx, [frame]
    add rdx, rax
.loop:
    mov cl, [rdi]
    test cl, cl
    jz .done
    mov [rdx], cl
    inc rdi
    inc rdx
    inc rax
    jmp .loop
.done:
    mov [out_len], rax
    ret

; Append unsigned decimal terminal coordinates (at most four digits).
append_num:
    ENTER
    lea rsi, [rbp-1]
    mov byte [rsi], 0
    mov eax, edi
    mov ecx, 10
.digit:
    xor edx, edx
    div ecx
    add dl, '0'
    dec rsi
    mov [rsi], dl
    test eax, eax
    jnz .digit
    mov rdi, rsi
    call append_string
    RETURN

; One screen line. Args: starting byte, exclusive end, 1-based screen row.
; A zero row disables cursor tracking. The terminal sees only safe glyphs.
draw_line:
    ENTER
    mov [rbp-8], rdi
    mov [rbp-16], rsi
    mov [rbp-24], edx
    mov dword [rbp-28], 0          ; screen cells used
.loop:
    mov eax, [rbp-28]
    cmp eax, [cols]
    jae .return
    mov rdi, [rbp-8]
    cmp rdi, [lo]
    jne .end_check
    mov edx, [rbp-24]
    test edx, edx
    jz .end_check
    inc eax
    mov [cursor_x], eax
    mov [cursor_y], edx
.end_check:
    cmp rdi, [rbp-16]
    jae .return
    call decode
    mov [rbp-32], edx
    test eax, eax
    js .replace
    cmp eax, 9
    je .tab
    cmp eax, 32
    jb .replace
    cmp eax, 127
    jb .ascii
    cmp eax, 160
    jb .replace
    cmp eax, 0x202a                ; directional overrides and isolates
    jb .width
    cmp eax, 0x202e
    jbe .replace
    cmp eax, 0x2066
    jb .width
    cmp eax, 0x2069
    jbe .replace
.width:
    mov edi, eax
    C wcwidth
    test eax, eax
    jle .replace
    mov edx, [rbp-28]
    add edx, eax
    cmp edx, [cols]
    ja .return
    mov [rbp-28], edx
    mov rax, [rbp-8]
    mov [rbp-40], rax
.emit_utf:
    mov rdi, [rbp-40]
    call byte_at
    mov edi, eax
    call append_char
    inc qword [rbp-40]
    dec dword [rbp-32]
    jnz .emit_utf
    mov rax, [rbp-40]
    mov [rbp-8], rax
    jmp .loop
.replace:
    mov eax, '?'
.ascii:
    mov edi, eax
    call append_char
    inc dword [rbp-28]
.advance:
    mov eax, [rbp-32]
    add [rbp-8], rax
    jmp .loop
.tab:
    mov eax, [rbp-28]
    and eax, 7
    mov ecx, 8
    sub ecx, eax
    mov [rbp-40], ecx
.spaces:
    mov edi, ' '
    call append_char
    inc dword [rbp-28]
    mov eax, [rbp-28]
    cmp eax, [cols]
    jae .return
    dec dword [rbp-40]
    jnz .spaces
    jmp .advance
.return:
    RETURN

; Copy at most the remaining status cells. The source is trusted ASCII.
status_part:
    mov rax, [out_len]
    lea rdx, [frame]
    add rdx, rax
.loop:
    test esi, esi
    jz .done
    mov cl, [rdi]
    test cl, cl
    jz .done
    mov [rdx], cl
    inc rdi
    inc rdx
    inc rax
    dec esi
    jmp .loop
.done:
    mov [out_len], rax
    ret

; Take the nearest line at or above the previous top that still fits the
; cursor. Redraw only after an input batch, in one write in the usual case.
draw:
    ENTER
    mov byte [need_draw], 0
    mov byte [rbp-45], 0            ; horizontal retry count
    mov eax, [rows]
    cmp eax, 1
    je .height
    dec eax
.height:
    mov [rbp-8], eax                ; text height
    mov rdi, [lo]
    call line_start
    mov [rbp-16], rax               ; cursor line start
    mov ecx, [rbp-8]
    dec ecx
    mov [rbp-44], ecx
.creep:
    cmp rax, [view_top]
    jbe .top_found
    cmp dword [rbp-44], 0
    je .top_found
    lea rdi, [rax-1]
    call line_start
    dec dword [rbp-44]
    jmp .creep
.top_found:
    mov [view_top], rax
    mov rax, [view_x]
    cmp rax, [rbp-16]
    jb .reset_x
    cmp rax, [lo]
    jbe .frame
.reset_x:
    mov rax, [rbp-16]
    mov [view_x], rax
.frame:
    mov qword [out_len], 0
    mov dword [cursor_y], 0
    lea rdi, [frame_begin]
    call append_string
    mov rax, [view_top]
    mov [rbp-24], rax               ; current row logical start, -1 after EOF
    mov dword [rbp-28], 1           ; screen row
.row:
    lea rdi, [clear_line]
    call append_string
    mov rdi, [rbp-24]
    test rdi, rdi
    js .row_finish
    call line_end
    mov [rbp-40], rax               ; raw newline position
    mov rdi, rax
    call editable_end
    mov rsi, rax
    mov rdi, [rbp-24]
    xor edx, edx
    cmp rdi, [rbp-16]
    jne .paint_line
    mov edx, [rbp-28]
    mov rdi, [view_x]
.paint_line:
    call draw_line
    call text_size
    cmp rax, [rbp-40]
    je .eof
    mov rax, [rbp-40]
    inc rax
    mov [rbp-24], rax
    jmp .row_finish
.eof:
    mov qword [rbp-24], -1
.row_finish:
    mov eax, [rbp-28]
    cmp eax, [rows]
    je .finish
    lea rdi, [crlf]
    call append_string
    inc dword [rbp-28]
    mov eax, [rbp-28]
    cmp eax, [rbp-8]
    jbe .row
    lea rdi, [status_begin]
    call append_string
    mov esi, [cols]
    mov rdi, [status]
    test rdi, rdi
    jz .hints
    call status_part
    lea rdi, [status_gap]
    call status_part
.hints:
    lea rdi, [controls]
    call status_part
    cmp byte [is_new], 0
    je .dirty
    lea rdi, [new_file]
    call status_part
.dirty:
    cmp byte [changed], 0
    je .reset_status
    lea rdi, [modified]
    call status_part
.reset_status:
    lea rdi, [status_end]
    call append_string
.finish:
    cmp dword [cursor_y], 0
    jne .cursor
    ; First recenter by half a screen of bytes. Tabs can take eight
    ; cells each, so use that bound if the cursor still does not fit.
    mov eax, [cols]
    dec eax
    mov cl, 1
    cmp byte [rbp-45], 0
    je .offset
    mov cl, 3
.offset:
    shr eax, cl
    inc byte [rbp-45]
    mov rdi, [lo]
    sub rdi, rax
    cmp rdi, [rbp-16]
    cmovl rdi, [rbp-16]
    call align_position
    cmp byte [rbp-45], 3
    jb .shift
    mov rax, [lo]
    cmp rax, [view_x]
    je .fallback_cursor
.shift:
    mov [view_x], rax
    jmp .frame
.fallback_cursor:
    mov dword [cursor_y], 1
    mov dword [cursor_x], 1
.cursor:
    lea rdi, [esc_csi]
    call append_string
    mov edi, [cursor_y]
    call append_num
    mov edi, ';'
    call append_char
    mov edi, [cursor_x]
    call append_num
    mov edi, 'H'
    call append_char
    lea rdi, [cursor_show]
    call append_string
    mov edi, 1
    lea rsi, [frame]
    mov rdx, [out_len]
    call write_all
    RETURN

section .note.GNU-stack noalloc noexec nowrite progbits
