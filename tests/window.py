#!/usr/bin/env python3
"""Drives the Textembly window in a private X server (Xvfb) with xdotool.

Each check opens the real program on a real file, types like a person, and
then looks at the saved bytes, the process, or the pixels on screen. The X
server is private and the session bus is unset, so nothing here can reach
the desktop the tests are started from.
"""
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PROGRAM = os.path.abspath(sys.argv[1])


def wait_until(condition, what, timeout=10):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if condition():
            return
        time.sleep(0.02)
    raise AssertionError(f"timed out waiting for {what}")


def xdotool(*args):
    result = subprocess.run(["xdotool", *args], capture_output=True, text=True, env=ENV)
    return result.stdout.split()


def visible_windows():
    return set(xdotool("search", "--onlyvisible", "--class", ""))


def ink(window, x, y, width, height):
    """True when the area holds dark pixels, that is, drawn text."""
    mean = subprocess.run(
        ["import", "-window", window, "-crop", f"{width}x{height}+{x}+{y}",
         "-colorspace", "gray", "-format", "%[fx:mean]", "info:"],
        capture_output=True, text=True, env=ENV, check=True).stdout
    return float(mean) < 0.99


class Window:
    def __init__(self, path):
        self.before = visible_windows()
        self.proc = subprocess.Popen([PROGRAM, "--", str(path)], env=ENV,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        found = set()
        wait_until(lambda: found.update(visible_windows() - self.before) or found, "the window")
        self.id = found.pop()
        time.sleep(0.2)  # the first frame
        self.focus()

    def focus(self):
        """Give the window the keyboard, as a desktop does for a new window."""
        xdotool("windowfocus", "--sync", self.id)

    def key(self, *keys):
        xdotool("key", "--window", self.id, "--delay", "30", *keys)
        time.sleep(0.1)

    def type(self, text):
        xdotool("type", "--window", self.id, "--delay", "20", text)
        time.sleep(0.1)

    def title(self):
        return " ".join(xdotool("getwindowname", self.id))

    def dialog(self):
        """The id of the open dialog, focused as a desktop would focus it."""
        found = set()
        ours = lambda: visible_windows() - self.before - {self.id}
        wait_until(lambda: found.update(ours()) or found, "a dialog")
        dialog = found.pop()
        time.sleep(0.3)  # its first frame
        xdotool("windowfocus", "--sync", dialog)
        return dialog

    def alive(self):
        time.sleep(0.3)
        return self.proc.poll() is None

    def exit_code(self):
        wait_until(lambda: self.proc.poll() is not None, "the program to exit")
        return self.proc.returncode

    def __enter__(self):
        return self

    def __exit__(self, *error):
        if self.proc.poll() is None:
            self.proc.kill()
        self.proc.wait()


def check_type_and_save(root):
    path = root / "notes.txt"
    path.write_bytes(b"first line\nsecond\n")
    with Window(path) as window:
        window.type("HELLO ")
        assert "(unsaved)" in window.title()
        window.key("ctrl+s")
        wait_until(lambda: path.read_bytes() == b"HELLO first line\nsecond\n", "the save")
        assert "(unsaved)" not in window.title()
        window.key("ctrl+q")
        assert window.exit_code() == 0


def check_crlf_kept(root):
    path = root / "windows.txt"
    path.write_bytes(b"a\r\nb\r\n")
    with Window(path) as window:
        window.key("End", "Return")
        window.type("c")
        window.key("ctrl+s")
        wait_until(lambda: path.read_bytes() == b"a\r\nc\r\nb\r\n", "the CRLF save")


def check_new_file(root):
    path = root / "new.txt"
    with Window(path) as window:
        window.type("new")
        window.key("ctrl+s")
        wait_until(lambda: path.exists() and path.read_bytes() == b"new", "the new file")


def check_find(root):
    path = root / "find.txt"
    path.write_bytes(b"alpha beta gamma beta\n")
    with Window(path) as window:
        window.key("ctrl+f")
        window.type("BETA")       # case does not matter
        window.key("Return", "Escape")
        window.type("Z")          # replaces the selected match
        window.key("F3")          # next match
        window.type("Y")
        window.key("ctrl+f")
        window.type("nothing like it")
        window.key("Return", "Escape", "F3", "ctrl+s")  # not found: no change
        wait_until(lambda: path.read_bytes() == b"alpha Z gamma Y\n", "the found words replaced")


def check_find_wraps_around(root):
    path = root / "wrap around.txt"
    path.write_bytes(b"one two one\n")
    with Window(path) as window:
        window.key("ctrl+End", "ctrl+f")
        window.type("one")
        window.key("Return", "Escape")
        window.type("1")
        window.key("ctrl+s")
        wait_until(lambda: path.read_bytes() == b"1 two one\n", "the search to start over")


def check_shortcuts_from_find_box(root):
    path = root / "shortcuts.txt"
    path.write_bytes(b"text\n")
    with Window(path) as window:
        window.type("more ")
        window.key("ctrl+f", "ctrl+s")
        wait_until(lambda: path.read_bytes() == b"more text\n", "Ctrl+S from the find box")
        window.key("ctrl+q")
        assert window.exit_code() == 0


def check_wrap(root):
    line = " ".join(["word"] * 600)
    small = root / "long line.txt"
    small.write_text(line + "\n")
    below_first_row = (10, 62, 500, 50)
    with Window(small) as window:
        wait_until(lambda: ink(window.id, *below_first_row), "the long line to wrap")
        window.key("alt+z")
        wait_until(lambda: not ink(window.id, *below_first_row), "Alt+Z to unwrap")
        window.key("alt+z")
        wait_until(lambda: ink(window.id, *below_first_row), "Alt+Z to wrap again")

    big = root / "big.txt"
    filler = (("y" * 99 + "\n") * 43000).encode()
    big.write_bytes((line + "\n" * 40).encode() + filler)
    assert big.stat().st_size > 4 * 1024 * 1024
    with Window(big) as window:
        time.sleep(0.5)
        assert not ink(window.id, *below_first_row), "files over 4 MiB open unwrapped"
        window.key("alt+z")
        wait_until(lambda: ink(window.id, *below_first_row), "Alt+Z to wrap a big file")


def check_quit_asks_first(root):
    path = root / "unsaved.txt"
    path.write_bytes(b"keep\n")
    with Window(path) as window:
        window.key("Escape")
        assert window.alive(), "Escape must not close the window"
        window.type("x")
        window.key("ctrl+q")
        question = window.dialog()
        assert window.alive()
        xdotool("key", "--window", question, "Escape")  # Cancel
        wait_until(lambda: question not in visible_windows(), "Escape to cancel")
        window.focus()
        assert window.alive()
        assert path.read_bytes() == b"keep\n"
        window.key("ctrl+s", "ctrl+q")
        assert window.exit_code() == 0
        assert path.read_bytes() == b"xkeep\n"


def check_refuses_invalid_text(root):
    path = root / "latin1.txt"
    path.write_bytes(b"caf\xe9\n")
    with Window(path) as window:
        alert = window.id  # the only window is the alert
        time.sleep(0.3)
        xdotool("key", "--window", alert, "Return")
        assert window.exit_code() == 1
    assert path.read_bytes() == b"caf\xe9\n"


def start_x_server():
    read_end, write_end = os.pipe()
    server = subprocess.Popen(
        ["Xvfb", "-displayfd", str(write_end), "-screen", "0", "1000x700x24", "-nolisten", "tcp"],
        pass_fds=[write_end], stderr=subprocess.DEVNULL)
    os.close(write_end)
    number = b""
    while not number.endswith(b"\n"):
        chunk = os.read(read_end, 16)
        if not chunk:
            raise AssertionError("Xvfb did not start")
        number += chunk
    os.close(read_end)
    return server, ":" + number.decode().strip()


with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    home = root / "home"
    home.mkdir()
    server, display = start_x_server()
    ENV = {key: value for key, value in os.environ.items()
           if key not in ("WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "XDG_CURRENT_DESKTOP")}
    ENV.update(DISPLAY=display, FLTK_BACKEND="x11", HOME=str(home),
               XDG_CONFIG_HOME=str(home / ".config"))
    try:
        for check in [check_type_and_save, check_crlf_kept, check_new_file, check_find,
                      check_find_wraps_around, check_shortcuts_from_find_box, check_wrap,
                      check_quit_asks_first, check_refuses_invalid_text]:
            folder = root / check.__name__
            folder.mkdir()
            check(folder)
            print(f"ok  {check.__name__}")
    finally:
        server.terminate()
        server.wait()
print("Textembly window tests passed")
