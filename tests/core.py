#!/usr/bin/env python3
"""Checks the assembly file core (textembly.asm) through its C interface."""
import ctypes
import errno
import os
import stat
import sys
import tempfile
from pathlib import Path

LIMIT = 64 * 1024 * 1024
LF, CRLF, MIXED = range(3)                                  # core_endings
SAVED, FAILED, CHANGED, HARD_LINKS, TOO_LARGE = range(5)    # core_save


class FileData(ctypes.Structure):
    _fields_ = [("data", ctypes.c_void_p), ("size", ctypes.c_size_t)]


core = ctypes.CDLL(os.path.abspath(sys.argv[1]), use_errno=True)
core.core_open.argtypes = [ctypes.c_char_p]
core.core_data.restype = FileData
core.core_save.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
core.core_path.restype = ctypes.c_char_p
core.core_state.restype = FileData


def open_file(path):
    return core.core_open(bytes(path))


def loaded():
    data = core.core_data()
    return ctypes.string_at(data.data, data.size) if data.size else b""


def save(content):
    ctypes.set_errno(0)
    return core.core_save(content, len(content))


def mode(path):
    return stat.S_IMODE(path.stat().st_mode)


def verify(root):
    plain = root / "a file.txt"
    plain.write_bytes("alpha\ncafé\nlast".encode())
    plain.chmod(0o640)
    assert open_file(plain) == 0
    assert loaded() == "alpha\ncafé\nlast".encode()
    assert core.core_endings() == LF and core.core_is_new() == 0 and core.core_unchanged() == 1
    assert save(b"alpha\nedited\n") == SAVED
    assert plain.read_bytes() == b"alpha\nedited\n"
    assert mode(plain) == 0o640
    assert core.core_unchanged() == 1
    assert save(b"saved twice\n") == SAVED, "a second save must find our own file"
    assert plain.read_bytes() == b"saved twice\n"

    fresh = root / "fresh.txt"
    assert open_file(fresh) == 0 and core.core_is_new() == 1 and loaded() == b""
    assert not fresh.exists()
    before = os.umask(0o027)
    try:
        assert save(b"new\n") == SAVED and core.core_is_new() == 0
        assert os.umask(0o027) == 0o027, "the umask is left as it was"
    finally:
        os.umask(before)
    assert fresh.read_bytes() == b"new\n"
    assert mode(fresh) == 0o640, "a new file follows the umask"
    os.chdir(root)
    assert open_file(b"relative.txt") == 0 and save(b"here\n") == SAVED
    assert (root / "relative.txt").read_bytes() == b"here\n"
    assert open_file(root / "no such folder" / "x.txt") == 0 and core.core_is_new() == 1
    assert save(b"x") == FAILED and ctypes.get_errno() == errno.ENOENT

    raced = root / "raced.txt"
    assert open_file(raced) == 0 and core.core_is_new() == 1
    raced.write_bytes(b"keep this")
    assert save(b"new data") == CHANGED
    assert raced.read_bytes() == b"keep this"

    changed = root / "changed.txt"
    changed.write_bytes(b"old\n")
    assert open_file(changed) == 0 and core.core_is_new() == 0
    changed.write_bytes(b"written by another program\n")
    assert core.core_unchanged() == 0
    assert save(b"mine\n") == CHANGED
    assert changed.read_bytes() == b"written by another program\n"
    assert open_file(changed) == 0 and save(b"mine\n") == SAVED, "opening again allows the save"
    changed.unlink()
    assert save(b"mine\n") == CHANGED and not changed.exists()

    # core_state: a look at another file can be undone, and then the first
    # document saves again. A failed open alone never allows a save.
    plain.write_bytes(b"first\n")
    assert open_file(plain) == 0
    state = core.core_state()
    kept = ctypes.string_at(state.data, state.size)
    (root / "binary to look at").write_bytes(b"\0")
    assert open_file(root / "binary to look at") == 2
    assert save(b"x") == CHANGED
    ctypes.memmove(state.data, kept, state.size)
    assert core.core_path() == bytes(plain)
    assert save(b"first, edited\n") == SAVED and plain.read_bytes() == b"first, edited\n"

    linked = root / "linked.txt"
    linked.write_bytes(b"shared\n")
    os.link(linked, root / "other name.txt")
    assert open_file(linked) == 0
    assert save(b"x") == HARD_LINKS
    assert linked.read_bytes() == b"shared\n"

    # A symbolic link opens and saves the file it points to, and stays a link.
    (root / "folder of links").mkdir()
    link = root / "folder of links" / "link.txt"
    link.symlink_to("../a file.txt")
    assert open_file(link) == 0 and loaded() == b"first, edited\n"
    assert core.core_path() == bytes(plain)
    assert save(b"through the link\n") == SAVED
    assert link.is_symlink() and plain.read_bytes() == b"through the link\n"
    dangling = root / "dangling"
    dangling.symlink_to("nothing here")
    ctypes.set_errno(0)
    assert open_file(dangling) == 1 and ctypes.get_errno() == errno.ELOOP

    locked = root / "locked.txt"
    locked.write_bytes(b"protected\n")
    locked.chmod(0o444)
    assert open_file(locked) == 0
    if os.geteuid() != 0:
        assert save(b"x") == FAILED and ctypes.get_errno() == errno.EACCES
        assert locked.read_bytes() == b"protected\n"
        closed = root / "closed folder"
        closed.mkdir()
        (closed / "file.txt").write_bytes(b"in here\n")
        closed.chmod(0o555)
        assert open_file(closed / "file.txt") == 0
        assert save(b"x") == FAILED and ctypes.get_errno() == errno.EACCES
        closed.chmod(0o755)

    others = [group for group in os.getgroups() if group != os.getegid()]
    if others:
        shared = root / "shared.txt"
        shared.write_bytes(b"ours\n")
        os.chown(shared, -1, others[0])
        shared.chmod(0o664)
        assert open_file(shared) == 0 and save(b"still ours\n") == SAVED
        assert shared.stat().st_gid == others[0] and mode(shared) == 0o664

    exact = root / "exact.txt"
    exact.write_bytes(b"a" * LIMIT)
    assert open_file(exact) == 0 and len(loaded()) == LIMIT
    assert save(b"b" * (LIMIT + 1)) == TOO_LARGE
    assert exact.stat().st_size == LIMIT

    for name, expected in [("binary", 2), ("oversize", 2), ("fifo", 2),
                           ("folder", 2)]:
        path = root / name
        if name == "binary":
            path.write_bytes(b"text\0binary")
        elif name == "oversize":
            with path.open("wb") as output:
                output.truncate(LIMIT + 1)
        elif name == "fifo":
            os.mkfifo(path)
        else:
            path.mkdir()
        assert open_file(path) == expected, name

    assert open_file(b"") == 1
    assert open_file(b"x" * 4096) == 1

    text = root / "text.txt"
    text.write_bytes(b"x" * 1000)  # leaves something behind the shorter texts below
    assert open_file(text) == 0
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
            (b"\x80", 3)]:
        text.write_bytes(content)
        assert open_file(text) == expected, content
        assert loaded() == content, "the bytes are there to look at"
        data = core.core_data()
        assert ctypes.string_at(data.data + data.size, 1) == b"\0", "a zero byte ends the text"
    for content, expected in [
            (b"", LF), (b"no line break", LF), (b"one\ntwo\n", LF),
            (b"one\r\ntwo\r\n", CRLF), (b"\r\n", CRLF),
            (b"one\r\ntwo\n", MIXED), (b"one\ntwo\r\n", MIXED),
            (b"one\rtwo\n", MIXED), (b"end\r", MIXED), (b"\r\r\n", MIXED)]:
        text.write_bytes(content)
        assert open_file(text) == 0 and core.core_endings() == expected, content
        assert loaded() == content
    assert not list(root.rglob(".textembly-*")), "no temporary files left behind"


with tempfile.TemporaryDirectory() as directory:
    verify(Path(directory))
print("Textembly core tests passed")
