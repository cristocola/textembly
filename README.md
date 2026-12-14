# Textembly

A plain-text editor window for Linux: raw text, nothing else on screen, fast
to open, and careful with your files.

Files are loaded and saved by a small core written in x86-64 assembly; the
window is the lightweight [FLTK](https://www.fltk.org/) toolkit. Text looks
the way it is stored: no line numbers, no colours, no Markdown or Org
rendering.

## How fast

The whole program is 39 KB. Measured on an Intel i9-14900K in KDE's KWin on
Wayland, from launch until the text is on screen (median of many runs):

| | Textembly | Kate 26.08 |
| --- | --- | --- |
| time to first frame | **24 ms** | 88 ms |
| memory | **29 MiB** | 97 MiB |

Those figures are for version 0.2.0. Side by side in the same X server,
0.3.0 opens in the same time and uses slightly less memory.

## Install

On Arch Linux, from the [AUR](https://aur.archlinux.org/packages/textembly):

```sh
yay -S textembly
```

Anywhere else, a ready-made program for x86-64 Linux is on the
[Releases page](https://github.com/cristocola/textembly/releases). It needs
FLTK 1.4 from your distribution and glibc 2.34 or newer.

```sh
chmod +x textembly
./textembly notes.txt
```

## Use

```sh
textembly notes.txt
```

Without a file, a file picker opens. An absent file starts empty and is
created on the first save. Use `textembly -- --help` to open a file literally
named `--help`.

The toolbar shows each command with its key:

| Button | Key | What it does |
| --- | --- | --- |
| Save | Ctrl+S | Saves the file |
| Find | Ctrl+F | Goes to the find box, with its last search selected |
| Next | F3 | Selects the next match, ignoring case, and starts over from the top after the last one. Enter in the find box does the same; Escape returns to the text. |
| Wrap | Alt+Z | Wraps long lines at the window's edge, or stops wrapping |
| Quit | Ctrl+Q | Closes the window, asking first if there are unsaved changes |

Undo, cut, copy, paste and select all are FLTK's usual keys (Ctrl+Z, Ctrl+X,
Ctrl+C, Ctrl+V, Ctrl+A). Escape never closes the window.

Files up to 4 MiB open with long lines wrapped. While wrapping, FLTK
re-measures the whole text on every keystroke, so bigger files open
unwrapped to keep typing instant; Wrap still turns it on for them.

## File handling

Textembly edits one file of up to 64 MiB: ASCII or UTF-8 text with LF or CRLF
line endings, kept as they were. Files with invalid UTF-8, mixed line
endings or NUL bytes are refused rather than changed.

A save writes and syncs a temporary file next to the original, then puts it
in place with one atomic rename, so a crash never leaves half a file. It
keeps the file's permission bits; a new file gets mode `0600`. Saving is
refused when the file changed on disk since it was opened or last saved, and
for files with several hard links. Symbolic links are not opened. Ownership,
extended attributes and ACLs are not preserved, and the containing folder is
not synced.

On Wayland, FLTK's title-bar plugin (libdecor) would load GTK 3, so under KDE
Textembly switches that plugin off and KWin draws the title bar.

## Build and test

You need NASM, Make, a C++17 compiler and FLTK 1.4; for the tests also
Python 3, Xvfb, xdotool and ImageMagick.

```sh
make                 # builds ./textembly
make check           # tests the assembly file core
make check-window    # drives the real window in a private X server
make docker-check    # both, in a clean Arch Linux container
make install         # into ~/.local, with an Open With entry
```

`textembly.asm` is the file core: it loads a file, checks it and saves it
safely. `textembly.cpp` is the window, which hands the text to FLTK's editor
and back. `tests/core.py` calls the core directly on real files: line
endings, permissions, races with other programs, hard links, size limits and
refused file types. `tests/window.py` starts the program in its own Xvfb
server, types into it with xdotool and checks the saved bytes, the dialogs
and, for wrapping, the pixels on screen. `make docker-check` runs both in a
fresh Arch Linux container with the repository mounted read-only.

## License

Textembly is the original work of Cristo Cola, licensed under the
[Apache License 2.0](LICENSE). If you redistribute it or a work based on it,
the license asks you to keep the attribution in [NOTICE](NOTICE).
