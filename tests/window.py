#!/usr/bin/env python3
"""Drives the Textembly window with xdotool.

Usage: window.py TEXTEMBLY [CHECK...]

Each check opens the real program on a real file, types like a person, and
then looks at the saved bytes, the process, or the pixels on screen. The
checks run side by side, each in a process with an X server (Xvfb) and a home
folder of its own. The session bus is unset, so nothing here can reach the
desktop the tests are started from.
"""
import concurrent.futures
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


def brightness(window, x, y, width, height):
    """The mean of an area, from 0 for black to 1 for white."""
    return float(subprocess.run(
        ["import", "-window", window, "-crop", f"{width}x{height}+{x}+{y}",
         "-colorspace", "gray", "-format", "%[fx:mean]", "info:"],
        capture_output=True, text=True, env=ENV, check=True).stdout)


def ink(window, x, y, width, height):
    """True when a white area holds dark pixels, that is, drawn text."""
    return brightness(window, x, y, width, height) < 0.99


class Window:
    """The program started on one path, or with the arguments given."""

    def __init__(self, path=None, arguments=None):
        self.before = visible_windows()
        self.proc = subprocess.Popen([PROGRAM, *(["--", str(path)] if arguments is None else arguments)], env=ENV,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.id = self.new_window("the window")
        self.focus()

    def new_window(self, what, known=()):
        found = set()
        wait_until(lambda: found.update(visible_windows() - self.before - set(known)) or found, what)
        time.sleep(0.3)  # its first frame
        return found.pop()

    def focus(self):
        """Give the window the keyboard, as a desktop does for a new window."""
        xdotool("windowfocus", "--sync", self.id)

    def key(self, *keys):
        xdotool("key", "--delay", "30", *keys)
        time.sleep(0.1)

    def type(self, text):
        xdotool("type", "--delay", "20", text)
        time.sleep(0.1)

    def title(self):
        return " ".join(xdotool("getwindowname", self.id))

    def shows(self, *words):
        """Waits for the title to say all of the words."""
        wait_until(lambda: all(word in self.title() for word in words), f"{words} in the title")

    def dialog(self):
        """The id of the open dialog, focused as a desktop would focus it."""
        dialog = self.new_window("a dialog", known=[self.id])
        xdotool("windowfocus", "--sync", dialog)
        return dialog

    def answer(self, *keys):
        """Answers the open dialog. Return takes its default button, Escape
        cancels, and Tab moves from the default to the button on its left."""
        dialog = self.dialog()
        xdotool("key", "--delay", "30", *keys)
        wait_until(lambda: dialog not in visible_windows(), "the dialog to close")

    def choose_file(self, path):
        """Types a path into the open file picker."""
        picker = self.dialog()
        xdotool("key", "ctrl+a")
        xdotool("type", "--delay", "20", str(path))
        xdotool("key", "Return")
        wait_until(lambda: picker not in visible_windows(), "the file picker to close")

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


def check_copy_keys(root):
    path, copy = root / "notes.txt", root / "copy.txt"
    path.write_bytes(b"alpha beta\n")
    with Window(path) as window, Window(copy) as other:
        window.focus()
        window.key("ctrl+a", "ctrl+shift+c")
        other.focus()
        other.key("ctrl+shift+v", "ctrl+s")
        wait_until(lambda: copy.exists() and copy.read_bytes() == b"alpha beta\n", "Ctrl+Shift+C and V")


def check_copy_menu(root):
    """Right-click on the empty part of the window, then Copy: it takes what was
    selected before."""
    path = root / "notes.txt"
    path.write_bytes(b"alpha beta\n")
    with Window(path) as window:
        window.key("ctrl+a")
        xdotool("mousemove", "--window", window.id, "300", "200", "click", "3")
        menu = window.new_window("the menu", known=[window.id])
        size = dict(line.split("=") for line in xdotool("getwindowgeometry", "--shell", menu))
        # Copy is the middle one of the three entries.
        xdotool("mousemove", "--window", menu, str(int(size["WIDTH"]) // 2),
                str(int(size["HEIGHT"]) // 2))
        xdotool("click", "1")
        wait_until(lambda: menu not in visible_windows(), "the menu to close")
        window.key("ctrl+End", "ctrl+v", "ctrl+s")
        wait_until(lambda: path.read_bytes() == b"alpha beta\n" * 2, "the copied text, pasted")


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


def check_start_empty(root):
    """Without a file, as from the applications menu: an empty page that takes
    text at once. The first save asks for a name."""
    taken, path = root / "taken.txt", root / "first.txt"
    taken.write_bytes(b"do not lose this\n")
    with Window(arguments=["--"]) as window:
        window.shows("Untitled")
        window.type("hello")
        window.shows("Untitled", "unsaved")
        window.key("ctrl+s")
        window.choose_file(taken)
        window.answer("Return", "Escape")       # it exists: Enter does not replace it
        assert taken.read_bytes() == b"do not lose this\n"
        window.answer("Return")                 # Choose another name
        window.choose_file(path)
        wait_until(lambda: path.exists() and path.read_bytes() == b"hello", "the first save")
        window.shows("first.txt")
        window.focus()
        window.key("ctrl+End")
        window.type(" again")
        window.key("ctrl+s")                    # now it has a name
        wait_until(lambda: path.read_bytes() == b"hello again", "the second save")
        window.key("ctrl+q")
        assert window.exit_code() == 0


def check_close_untitled(root):
    """Enter saves in the question about unsaved text, and Escape stays."""
    path = root / "kept.txt"
    with Window(arguments=[]) as window:
        window.key("ctrl+q")
        assert window.exit_code() == 0, "an empty page closes without a question"
    with Window(arguments=[]) as window:
        window.type("ab")
        window.key("BackSpace", "BackSpace", "ctrl+q")
        assert window.exit_code() == 0, "and so does one that is empty again"
    with Window(arguments=[]) as window:
        window.type("keep me")
        window.key("ctrl+q")
        window.answer("Escape")
        assert window.alive()
        window.focus()
        window.key("ctrl+q")
        window.answer("Return")
        window.answer("Escape")                 # no name
        assert window.alive(), "without a name the text stays open"
        window.focus()
        window.key("ctrl+q")
        window.answer("Return")
        window.choose_file(path)
        assert window.exit_code() == 0
        assert path.read_bytes() == b"keep me"
    with Window(arguments=[]) as window:
        window.type("throw away")
        window.key("ctrl+q")
        window.answer("Tab", "Tab", "space")    # Discard
        assert window.exit_code() == 0


def check_cannot_open(root):
    for path in [root / "no such folder" / "x.txt", root]:
        with Window(path) as window:
            xdotool("key", "Return")  # the only window is the alert
            assert window.exit_code() == 1
    assert subprocess.run([PROGRAM, "--wrong"], env=ENV, stderr=subprocess.DEVNULL).returncode == 1


def check_read_only(root):
    latin1 = root / "latin1.txt"
    latin1.write_bytes(b"caf\xe9\n")
    protected = root / "protected.txt"
    protected.write_bytes(b"keep\n")
    protected.chmod(0o444)
    copy = root / "copy.txt"
    for path, note in [(protected, "(read-only)"), (latin1, "(read-only: not UTF-8)")]:
        content = path.read_bytes()
        with Window(path) as window:
            window.shows(note)
            window.type("no")
            window.key("ctrl+a", "ctrl+c", "ctrl+v", "BackSpace", "ctrl+s")
            window.shows(note)
            # What was copied arrives in another window, as UTF-8.
            with Window(copy) as other:
                other.key("ctrl+a", "ctrl+v", "ctrl+s")
                wait_until(lambda: copy.exists() and copy.read_bytes() == content.decode("latin1").encode(),
                           "the copied text")
            window.focus()
            window.key("ctrl+q")
            assert window.exit_code() == 0
        assert path.read_bytes() == content


def check_mixed_line_endings(root):
    path = root / "mixed.txt"
    for keys, expected in [(["Return"], b"xone\ntwo\nthree\n"),
                           (["Tab", "Tab", "space"], b"xone\r\ntwo\r\nthree\r\n")]:
        path.write_bytes(b"one\r\ntwo\nthree\r\n")
        with Window(path) as window:
            window.type("x")
            window.key("ctrl+s")
            window.answer("Escape")
            window.focus()
            assert path.read_bytes() == b"one\r\ntwo\nthree\r\n", "Cancel saves nothing"
            window.key("ctrl+s")
            window.answer(*keys)
            wait_until(lambda: path.read_bytes() == expected, "the chosen line endings")
            window.focus()
            window.type("y")
            window.key("ctrl+s")  # asked once
            wait_until(lambda: path.read_bytes() == expected.replace(b"x", b"xy"), "the second save")


def check_changed_on_disk(root):
    path, copy = root / "notes.txt", root / "copy.txt"
    path.write_bytes(b"old\n")
    copy.write_bytes(b"already here\n")
    with Window(path) as window:
        window.type("mine ")
        path.write_bytes(b"theirs\n")
        window.shows("unsaved, changed on disk")
        window.key("ctrl+s")
        window.answer("Escape")
        assert path.read_bytes() == b"theirs\n", "Cancel keeps the version on disk"

        window.focus()
        window.key("ctrl+s")
        window.answer("Return")                 # Save a copy
        window.choose_file(copy)
        window.answer("Escape")                 # it exists: do not replace it
        window.answer("Escape")                 # back at the first question
        assert copy.read_bytes() == b"already here\n"

        window.focus()
        window.shows("notes.txt", "unsaved")
        window.key("ctrl+s")
        window.answer("Return")
        window.choose_file(copy)
        window.answer("Return", "Return", "space")  # Enter does nothing; then Replace it
        wait_until(lambda: copy.read_bytes() == b"mine old\n", "the copy")
        assert path.read_bytes() == b"theirs\n"
        window.shows("copy.txt")
        window.focus()
        window.type("still ")
        window.key("ctrl+s")                    # the window now edits the copy
        wait_until(lambda: copy.read_bytes() == b"mine still old\n", "a save to the copy")

    # Enter held down goes through both dialogs and still overwrites nothing.
    path.write_bytes(b"old\n")
    proposed = root / "notes-copy.txt"
    proposed.write_bytes(b"an earlier copy\n")
    with Window(path) as window:
        window.type("mine ")
        path.write_bytes(b"theirs\n")
        window.key("ctrl+s")
        window.dialog()
        xdotool("keydown", "Return")
        time.sleep(2)
        xdotool("keyup", "Return")
        assert path.read_bytes() == b"theirs\n"
        assert proposed.read_bytes() == b"an earlier copy\n"

    path.write_bytes(b"old\n")
    with Window(path) as window:
        window.type("mine ")
        path.write_bytes(b"theirs\n")
        window.key("ctrl+s")
        window.answer("Tab", "Tab", "space")    # Overwrite
        wait_until(lambda: path.read_bytes() == b"mine old\n", "the overwrite")
        window.focus()
        window.type("again ")
        window.key("ctrl+s")
        wait_until(lambda: path.read_bytes() == b"mine again old\n", "the next plain save")


def check_refresh(root):
    path = root / "live.txt"
    lines = [f"line {number}\n" for number in range(300)]
    path.write_text("".join(lines))
    with Window(path) as window:
        window.key("ctrl+End", "Up", "Up")
        shown = (10, 45, 400, 500)
        before = brightness(window.id, *shown)
        lines[0] = "LINE 0\n"
        path.write_text("".join(lines))         # written in place
        time.sleep(0.6)
        assert "(" not in window.title()
        assert brightness(window.id, *shown) == before, "the refresh keeps the place in the text"
        window.type("X")
        window.key("ctrl+s")
        lines[298] = "X" + lines[298]
        wait_until(lambda: path.read_text() == "".join(lines), "the new version with the edit")

        lines[1] = "LINE 1\n"
        other = root / "other.txt"
        other.write_text("".join(lines))
        other.replace(path)                     # a new file in place of the old
        time.sleep(0.6)
        window.type("Y")
        window.key("ctrl+s")
        lines[298] = "XY" + lines[298][1:]
        wait_until(lambda: path.read_text() == "".join(lines), "the replaced file with the edit")

        path.write_bytes(b"\0")                 # not text: keep showing the last text
        window.shows("changed on disk")
        window.type("Z")
        window.key("ctrl+s")
        window.answer("Escape")
        assert path.read_bytes() == b"\0", "nothing is saved over it without a question"


def check_dark(root):
    path = root / "dark.txt"
    path.write_bytes(b"text\n")
    remembered = Path(ENV["XDG_CONFIG_HOME"]) / "textembly" / "dark"
    text_area = (100, 200, 300, 200)
    with Window(path) as window:
        assert brightness(window.id, *text_area) > 0.95 and not remembered.exists()
        window.key("alt+d")
        wait_until(lambda: brightness(window.id, *text_area) < 0.2, "Alt+D to turn dark")
        assert remembered.exists() and "unsaved" not in window.title()
    with Window(path) as window:
        assert brightness(window.id, *text_area) < 0.2, "the next start is dark"
        window.key("alt+d")
        wait_until(lambda: brightness(window.id, *text_area) > 0.95, "Alt+D to turn light")
        assert not remembered.exists()


def check_window_class(root):
    with Window(root / "class.txt") as window:
        assert window.id in xdotool("search", "--classname", "^textembly$"), "the name of the menu entry"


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
        xdotool("key", "Escape")  # Cancel
        wait_until(lambda: question not in visible_windows(), "Escape to cancel")
        window.focus()
        assert window.alive()
        assert path.read_bytes() == b"keep\n"
        window.key("ctrl+s", "ctrl+q")
        assert window.exit_code() == 0
        assert path.read_bytes() == b"xkeep\n"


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


def run(check):
    """One check, in this process."""
    global ENV
    with tempfile.TemporaryDirectory() as directory:
        home, files = Path(directory, "home"), Path(directory, "files")
        home.mkdir()
        files.mkdir()
        os.chdir(files)
        server, display = start_x_server()
        ENV = {key: value for key, value in os.environ.items()
               if key not in ("WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "XDG_CURRENT_DESKTOP")}
        ENV.update(DISPLAY=display, FLTK_BACKEND="x11", HOME=str(home),
                   XDG_CONFIG_HOME=str(home / ".config"))
        try:
            check(files)
        finally:
            server.terminate()
            server.wait()


def run_apart(name):
    return name, subprocess.run([sys.executable, __file__, PROGRAM, name], capture_output=True, text=True)


names = [name for name in dir() if name.startswith("check_")]
if len(sys.argv) == 3:
    run(globals()[sys.argv[2]])
    sys.exit()
failed = False
with concurrent.futures.ThreadPoolExecutor(min(8, os.cpu_count())) as pool:
    for name, result in pool.map(run_apart, sys.argv[2:] or names):
        failed |= result.returncode != 0
        print("FAIL" if result.returncode else "ok  ", name)
        print(result.stderr, end="")
if failed:
    sys.exit("Textembly window tests failed")
print("Textembly window tests passed")
