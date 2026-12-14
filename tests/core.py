#!/usr/bin/env python3
"""Checks the assembly file core (textembly.asm) through its C interface."""
import ctypes
import os
import stat
import sys
import tempfile
from pathlib import Path

LIMIT = 64 * 1024 * 1024


class FileData(ctypes.Structure):
    _fields_ = [("data", ctypes.c_void_p), ("size", ctypes.c_size_t)]


core = ctypes.CDLL(os.path.abspath(sys.argv[1]))
core.core_open.argtypes = [ctypes.c_char_p]
core.core_data.restype = FileData
core.core_save.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
core.core_save.restype = ctypes.c_char_p


def open_file(path):
    return core.core_open(bytes(path))


def loaded():
    data = core.core_data()
    return ctypes.string_at(data.data, data.size) if data.size else b""


def save(content):
    message = core.core_save(content, len(content))
    return message.decode() if message else None


def verify(root):
    plain = root / "a file.txt"
    plain.write_bytes("alpha\ncafé\nlast".encode())
    plain.chmod(0o640)
    assert open_file(plain) == 0
    assert loaded() == "alpha\ncafé\nlast".encode()
    assert core.core_crlf() == 0 and core.core_is_new() == 0
    assert save(b"alpha\nedited\n") is None
    assert plain.read_bytes() == b"alpha\nedited\n"
    assert stat.S_IMODE(plain.stat().st_mode) == 0o640
    assert save(b"saved twice\n") is None, "a second save must find our own file"
    assert plain.read_bytes() == b"saved twice\n"

    windows = root / "crlf.txt"
    windows.write_bytes(b"one\r\ntwo\r\n")
    assert open_file(windows) == 0 and core.core_crlf() == 1
    one_line = root / "one line.txt"
    one_line.write_bytes(b"no newline")
    assert open_file(one_line) == 0 and core.core_crlf() == 0, "each open starts fresh"

    fresh = root / "fresh.txt"
    assert open_file(fresh) == 0 and core.core_is_new() == 1 and loaded() == b""
    assert not fresh.exists()
    assert save(b"new\n") is None and core.core_is_new() == 0
    assert fresh.read_bytes() == b"new\n"
    assert stat.S_IMODE(fresh.stat().st_mode) == 0o600

    raced = root / "raced.txt"
    assert open_file(raced) == 0 and core.core_is_new() == 1
    raced.write_bytes(b"keep this")
    assert save(b"new data") == "Save failed. Your edits are still open."
    assert raced.read_bytes() == b"keep this"

    changed = root / "changed.txt"
    changed.write_bytes(b"old\n")
    assert open_file(changed) == 0 and core.core_is_new() == 0
    changed.write_bytes(b"written by another program\n")
    assert save(b"mine\n") == "The file changed on disk. Save cancelled."
    assert changed.read_bytes() == b"written by another program\n"

    linked = root / "linked.txt"
    linked.write_bytes(b"shared\n")
    os.link(linked, root / "other name.txt")
    assert open_file(linked) == 0
    assert save(b"x") == "Save cancelled: the file has multiple hard links."
    assert linked.read_bytes() == b"shared\n"

    exact = root / "exact.txt"
    exact.write_bytes(b"a" * LIMIT)
    assert open_file(exact) == 0 and len(loaded()) == LIMIT
    assert save(b"b" * (LIMIT + 1)) == "Files are limited to 64 MiB."
    assert exact.stat().st_size == LIMIT

    for name, expected in [("binary", 2), ("oversize", 2), ("fifo", 2),
                           ("folder", 2), ("symlink", 1)]:
        path = root / name
        if name == "binary":
            path.write_bytes(b"text\0binary")
        elif name == "oversize":
            with path.open("wb") as output:
                output.truncate(LIMIT + 1)
        elif name == "fifo":
            os.mkfifo(path)
        elif name == "folder":
            path.mkdir()
        else:
            path.symlink_to(plain)
        assert open_file(path) == expected, name

    assert open_file(b"") == 1
    assert open_file(b"x" * 4096) == 1

    text = root / "text.txt"
    for content, expected in [
            ("ascii, é, €, 𝄞\n".encode(), 0),
            (b"caf\xe9\n", 3),                    # Latin-1, not UTF-8
            (b"\xc0\xaf", 3),                     # overlong slash
            (b"\xe0\x80\xaf", 3),                 # overlong, 3 bytes
            (b"\xed\xa0\x80", 3),                 # surrogate U+D800
            (b"\xf4\x90\x80\x80", 3),             # above U+10FFFF
            (b"\xf5\x80\x80\x80", 3),
            (b"ok \xe2\x82", 3),                  # cut off at the end
            (b"\xe2\x28\xa1", 3),                 # bad continuation byte
            (b"\x80", 3),
            (b"one\r\ntwo\r\n", 0),
            (b"one\r\ntwo\n", 4),                 # LF in a CRLF file
            (b"one\ntwo\r\n", 4),                 # CRLF in an LF file
            (b"one\rtwo\n", 4),                   # lone CR
            (b"end\r", 4),
            (b"\r\n", 0)]:
        text.write_bytes(content)
        assert open_file(text) == expected, content
    assert open_file(text) == 0 and core.core_crlf() == 1 and loaded() == b"\r\n"
    assert not list(root.glob(".textembly-*")), "no temporary files left behind"


with tempfile.TemporaryDirectory() as directory:
    verify(Path(directory))
print("Textembly core tests passed")
