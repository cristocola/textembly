"""Drive the actual editor through a pseudoterminal and inspect its output."""
import errno
import fcntl
import os
from pathlib import Path
import pty
import select
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import termios
import time
from contextlib import contextmanager

EXE = str(Path(sys.argv[1]).resolve())
FRAME = b"\x1b[?25h"
SAVE, QUIT = b"\x13", b"\x11"
LEFT, RIGHT = b"\x1b[D", b"\x1b[C"
DOWN = b"\x1b[B"
HOME, END = b"\x1b[H", b"\x1b[F"


class Editor:
    def __init__(self, master, slave, proc):
        self.master = master
        self.slave = slave
        self.proc = proc
        self.pending = bytearray()

    def read_until(self, marker):
        deadline = time.monotonic() + 3
        while marker not in self.pending:
            remaining = max(0, deadline - time.monotonic())
            if not select.select([self.master], [], [], remaining)[0]:
                raise AssertionError(f"Missing {marker!r}, output: {self.pending[-400:]!r}")
            try:
                self.pending.extend(os.read(self.master, 65536))
            except OSError as error:
                if error.errno != errno.EIO:
                    raise
                raise AssertionError(f"Editor exited: {self.pending[-400:]!r}") from error
        end = self.pending.index(marker) + len(marker)
        output = bytes(self.pending[:end])
        del self.pending[:end]
        return output

    def type(self, keys):
        os.write(self.master, keys)

    def close(self, status=0):
        assert self.proc.wait(timeout=3) == status

    def resize(self, rows, cols):
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        self.proc.send_signal(signal.SIGWINCH)


@contextmanager
def open_editor(path, rows=12, cols=100):
    master, slave = pty.openpty()
    before = termios.tcgetattr(slave)
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    env = dict(os.environ, LC_ALL="C.UTF-8", TERM="xterm-256color")
    proc = subprocess.Popen([EXE, path], stdin=slave, stdout=slave, stderr=slave, env=env)
    try:
        yield Editor(master, slave, proc)
        assert termios.tcgetattr(slave) == before, "Terminal attributes were not restored"
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        os.close(slave)
        os.close(master)


def verify(root):
    path = root / "a file.txt"
    path.write_bytes("alpha\r\ncafé\r\nlast".encode())
    path.chmod(0o640)
    with open_editor(path) as editor:
        assert "café".encode() in editor.read_until(FRAME)
        editor.type(DOWN + END + b"\x7f!\rnew" + SAVE)
        assert b"Saved" in editor.read_until(FRAME)
        assert path.read_bytes() == b"alpha\r\ncaf!\r\nnew\r\nlast"
        assert stat.S_IMODE(path.stat().st_mode) == 0o640
        editor.type(HOME + b"\x7f" + SAVE)
        assert b"Saved" in editor.read_until(FRAME)
        assert path.read_bytes() == b"alpha\r\ncaf!new\r\nlast"
        editor.type(b"X" + QUIT)
        assert b"Ctrl+Q again" in editor.read_until(FRAME)
        assert editor.proc.poll() is None
        editor.type(QUIT)
        editor.close()
    assert path.read_bytes() == b"alpha\r\ncaf!new\r\nlast"

    fresh = root / "fresh.txt"
    with open_editor(fresh) as editor:
        assert b"[new]" in editor.read_until(FRAME)
        editor.type(b"\x1b[200~paste\r\nline" + SAVE + QUIT + b"\x1b[20")
        editor.read_until(FRAME)
        assert not fresh.exists()
        editor.type(b"1~" + LEFT + b"\x1b[3~" + SAVE)
        assert b"Saved" in editor.read_until(FRAME)
        assert fresh.read_bytes() == b"paste\nlin"
        editor.type(QUIT)
        editor.close()

    with open_editor(path) as editor:
        editor.read_until(FRAME)
        path.write_bytes(b"written by another program\n")
        editor.type(b"x" + SAVE)
        assert b"File changed on disk" in editor.read_until(FRAME)
        editor.type(QUIT * 2)
        editor.close()
    assert path.read_bytes() == b"written by another program\n"
    raced = root / "raced.txt"
    with open_editor(raced) as editor:
        editor.read_until(FRAME)
        raced.write_bytes(b"keep this")
        editor.type(b"new data" + SAVE)
        assert b"Save failed" in editor.read_until(FRAME)
        editor.type(QUIT * 2)
        editor.close()
    assert raced.read_bytes() == b"keep this"
    assert not list(root.glob(".textembly-*"))

    utf = root / "unicode.txt"
    utf.write_text("abc\n😀!\n", encoding="utf-8")
    with open_editor(utf) as editor:
        editor.read_until(FRAME)
        editor.type(END + DOWN + RIGHT + b"\x7f" + SAVE)
        assert b"Saved" in editor.read_until(FRAME)
        editor.type(QUIT)
        editor.close()
    assert utf.read_bytes() == b"abc\n!\n"

    lines = root / "scroll.txt"
    lines.write_bytes(b"one\ntwo\nthree\nfour\nfive\n" + b"a" * 240 + b"end\n")
    with open_editor(lines, rows=4, cols=20) as editor:
        first = editor.read_until(FRAME)
        assert b"three" in first and b"four" not in first
        editor.type(b"\x1b[6~")
        assert b"four" in editor.read_until(FRAME)
        editor.type(DOWN * 2 + END)
        assert b"end" in editor.read_until(FRAME)
        editor.resize(9, 100)
        editor.read_until(FRAME)
        editor.proc.terminate()
        editor.close(128 + signal.SIGTERM)

    raw = root / "control.txt"
    raw.write_bytes(b"a\x1b[31mb\x07c\n")
    with open_editor(raw) as editor:
        assert b"a?[31mb?c" in editor.read_until(FRAME)
        editor.type(QUIT)
        editor.close()
    assert raw.read_bytes() == b"a\x1b[31mb\x07c\n"

    for name, message in [("binary", b"regular text file"), ("oversize", b"64 MiB"),
                          ("fifo", b"regular text file"), ("symlink", b"cannot open")]:
        path = root / name
        if name == "binary":
            path.write_bytes(b"text\0binary")
        elif name == "oversize":
            with path.open("wb") as output:
                output.truncate(64 * 1024 * 1024 + 1)
        elif name == "fifo":
            os.mkfifo(path)
        else:
            path.symlink_to(raw)
        with open_editor(path) as editor:
            editor.read_until(message)
            editor.close(1)


with tempfile.TemporaryDirectory() as directory:
    verify(Path(directory))
print("Textembly PTY smoke tests passed")
