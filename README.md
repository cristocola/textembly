# Textembly

Textembly is a blazing fast plain text editor for Linux. Its file core is
written in x86-64 assembly so that a file opens as quickly as possible. A
10 MB file is on screen in 65 ms, about 4 times faster than with the next
editor in the benchmark below.

It is made for the everyday work of looking through folders. You open a text
file or a Markdown file to skim it. Sometimes you change a line and save it.
Textembly shows the text exactly as it is stored in the file.

![Textembly with a note open](docs/screenshot.png)

## Performance

![Time to open a file in 8 editors](docs/bench-open.png)

*Figure 1. Time from launch until the file is on screen.*

![Memory and disk space of 8 editors](docs/bench-footprint.png)

*Figure 2. Memory with a 1 MB file open, and disk space with dependencies.*

Each editor opened 4 files between 10 KB and 50 MB, 5 times each. Each
launch started a new process in a clean Arch Linux container with its own X
server (Xvfb). The time runs from the launch to the last drawing in the
window. A second without further drawing confirms that the editor is ready.
A desktop compositor adds a few milliseconds to each window. `make bench`
repeats the measurement on your machine.

## Install

This command installs Textembly for your user on most Linux distributions:

```sh
curl -fsSL https://github.com/cristocola/textembly/releases/latest/download/install.sh | sh
```

The installer checks the download against its checksum and puts the program
in `~/.local/bin`. Textembly then appears in the applications menu and in the
Open With menu of the file manager. At the end the installer offers to make
it the default app for text and Markdown files. Where curl is missing,
`wget -qO-` takes the place of `curl -fsSL`.

The download runs on x86-64 with glibc 2.34 or newer and has FLTK built in.
That includes Ubuntu from 22.04 and Debian from 12. This command removes it
again:

```sh
curl -fsSL https://github.com/cristocola/textembly/releases/latest/download/install.sh | sh -s -- --uninstall
```

On Arch Linux, install it from the [AUR](https://aur.archlinux.org/packages/textembly):

```sh
yay -S textembly
```

This command makes it the default app for text and Markdown files:

```sh
xdg-mime default textembly.desktop text/plain text/markdown
```

## Use

`textembly notes.txt` opens a file. Without a path a file picker opens. A new
path starts an empty file that the first save creates.

| Key | Action |
| --- | --- |
| Ctrl+S | Save the file |
| Ctrl+F | Go to the find box |
| F3 or Enter | Select the next match. The search ignores case and continues from the top. |
| Alt+Z | Wrap long lines at the window edge, or switch wrapping off |
| Ctrl+Q | Close the window, with a question first if there are unsaved changes |
| Escape | Return to the text |
| Ctrl+Z | Undo |
| Ctrl+X, Ctrl+C, Ctrl+V | Cut, copy and paste |

The toolbar shows the first 5 as buttons with their keys. Files up to 4 MiB
open with long lines wrapped. Larger files open unwrapped because FLTK
measures the whole text again on each keystroke while wrapping. Alt+Z
switches wrapping on for them as well.

## Design

**File core.** `textembly.asm` holds about 520 lines of x86-64 assembly that
load, check and save the file. Textembly opens ASCII and UTF-8 text up to 64 MiB
and keeps the file's LF or CRLF line endings. The core checks the encoding and
the line endings in a single pass, which takes 4 ms for a 10 MB file. Other
files open a dialog that names the problem, and the file stays as it is.

**Saving.** A save writes the text to a temporary file next to the original
and syncs it to disk. A single atomic rename then puts it in place. After a crash
the old version or the new one is complete on disk. Before the rename
Textembly checks that the file on disk is still the one it opened. When
another program has changed it, the save stops and that version stays. The
saved file keeps its permission bits, and a new file gets mode `0600`.
Symbolic links and files with several hard links stay untouched because a
rename would split them from their other names.

**Window.** `textembly.cpp` builds the window with FLTK 1.4, a small C++
toolkit. The program is 35 KB and links directly to 4 shared libraries. The
download from the Releases page has FLTK built in and is 1.2 MB. Under
KDE on Wayland the title bar comes from KWin, which keeps GTK out of the
process.

## Build and test

| Needed for | Arch Linux packages |
| --- | --- |
| Building | `nasm` `make` `gcc` `fltk` |
| Tests | `python` `xorg-server-xvfb` `xdotool` `imagemagick` |
| Release and install checks | `docker` |

```sh
make                 # builds ./textembly
make check           # tests the assembly file core
make check-window    # drives the real window in a private X server
make docker-check    # runs both in a clean Arch Linux container
make release         # builds the release files in dist/ on Ubuntu 22.04
make install-check   # installs the release on 7 distributions and runs it on Wayland
make bench           # measures 8 editors and redraws the figures in docs/
make install         # installs into ~/.local with an Open With entry
```

`tests/core.py` calls the assembly core on real files. It covers line endings
and permissions as well as races with other programs. `tests/window.py`
starts the program in a private X server and types into it with xdotool. It
checks the saved bytes and the dialogs. For wrapping it reads the pixels on
screen. `bench/run.py` measures the editors and `bench/charts.py` draws the
figures.

`tests/install-check.sh` runs the install command from this README in a clean
container. It opens files through `xdg-open` and `gio open` and checks that
Textembly shows them. A damaged download has to stop the install.
`tests/wayland-check.sh` runs the release in Sway and in Weston. Weston leaves
the title bar to the program as GNOME does.

| Distribution | Versions in `make install-check` |
| --- | --- |
| Ubuntu | 22.04 and 24.04 |
| Debian | 12 and 13 |
| Fedora | 42 |
| openSUSE | Tumbleweed |
| Arch Linux | current |

## License

Textembly is the original work of Cristo Cola, licensed under the
[Apache License 2.0](LICENSE). If you redistribute it or a work based on it,
the license asks you to keep the attribution in [NOTICE](NOTICE).
