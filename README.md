# Textembly

A plain-text editor built to be as fast and as small as possible.

The editor and all of its file handling are written in x86-64 assembly, and
the whole program is a single file of about 19 KB. It opens in about a
millisecond and saves safely. There is an optional window version built on the lightweight
[FLTK](https://www.fltk.org/) toolkit.

## How fast

Measured on an Intel i9-14900K running Linux: the time from launching the
editor until the file's text is on screen, the median of many runs. The
window versions ran in KDE's KWin on Wayland.

| Opening | Textembly | nano 9.3 | vim 9.2 |
| --- | --- | --- | --- |
| a small file | **~1 ms** | ~3 ms | ~10 ms |
| a 50 MiB file | **12 ms** | 112 ms | 39 ms |
| memory, 50 MiB file | **53 MiB** | 112 MiB | 76 MiB |

| Window version | Textembly window | Kate 26.08 |
| --- | --- | --- |
| time to first frame | **24 ms** | 88 ms |
| memory | **29 MiB** | 97 MiB |

## Install

On Arch Linux, from the [AUR](https://aur.archlinux.org/packages/textembly):

```sh
yay -S textembly           # terminal editor
yay -S textembly-window    # window version
```

Anywhere else, ready-made programs for x86-64 Linux are on the
[Releases page](https://github.com/cristocola/textembly/releases).

```sh
chmod +x textembly
./textembly notes.txt
```

The terminal editor needs nothing else (glibc 2.34 or newer, which every
current distribution has). The window version also needs FLTK 1.4
from your distribution.

## Build from source

You need NASM, Make and a C compiler; for the window also a C++17 compiler and
FLTK 1.4; for the tests Python 3.

### Terminal editor

```sh
make
./textembly notes.txt
```

An absent file starts as an empty document and is created on the first save.
Use `./textembly -- --help` to edit a file literally named `--help`.

| Key | Action |
| --- | --- |
| Arrows, Home, End, Page Up, Page Down | Move through the file |
| Type, paste, Enter, Tab | Insert text |
| Backspace, Delete | Remove the previous or next character |
| Ctrl+S | Save to the current path |
| Ctrl+Q | Quit. Press again to discard unsaved edits. |

### Window

```sh
make window
./textembly-window notes.txt
```

Click to place the cursor or drag to select. **Save** or **Ctrl+S** writes the
file. **Ctrl+Q** or the close button asks before discarding edits; Escape does
not close. Copy, paste and undo follow FLTK's shortcuts. Without a path a file
picker opens. File loading and saving go through the same assembly core as the
terminal editor. The window opens ASCII and valid UTF-8 with LF or CRLF
endings; use the terminal editor for anything else.

Long lines wrap at the window's edge, between words where they can. Wrapping
changes only the display, never the saved file. Files over 2 MiB are shown
unwrapped, because wrapping them would slow every keystroke.

On Wayland, FLTK's title-bar plugin (libdecor) would load GTK 3, so under KDE
the window switches that plugin off and KWin draws the title bar.

## Open With

`make install` installs `textembly` into `~/.local/bin` and registers a
**Textembly** entry for plain text and Markdown in your user applications
directory, so a file manager's **Open With** menu can open a file in a
terminal. `make install-window` registers the same entry for the window
instead. Neither changes your default application. Set `PREFIX` to install
elsewhere.

## File handling

Textembly handles one regular file up to 64 MiB. It supports ASCII and UTF-8,
with a UTF-8 locale for Unicode display. Existing line endings are preserved,
and Enter follows the first line ending in the file. A new file uses LF.
Control bytes, invalid UTF-8, and glyphs whose terminal width cannot be used
appear as `?` and are preserved unless edited. Movement is by Unicode code
point, so a compound glyph can take several keystrokes. Use a terminal with
at least two rows for the status line.

A save writes and syncs a temporary sibling before installing it. For existing
files, replacement is atomic and keeps ordinary permission bits. Newly created
files use mode `0600`. Files with NUL bytes and symlinks are rejected. Saving is
also refused for multiply linked files and when a change on disk is detected.
The check is best effort, so avoid editing the same file in two programs at
once. The editor does not preserve ownership, extended attributes, or ACLs.
It syncs file contents, but does not sync the containing directory.

## Implementation and tests

`textembly.asm` holds the gap buffer, UTF-8 traversal, terminal input and
rendering, and file I/O. Insertion and deletion at the cursor do not shift the
rest of the document. The renderer batches each viewport into one output
buffer and the process waits for input while idle. Built with `-D WINDOW_CORE`,
the same file exports the load and save functions that `textembly-window.cpp`
calls.

`make check` drives the real terminal editor through a pseudoterminal and
checks its output, the saved bytes, and that the terminal is restored. The
window has no automated test.

## License

Textembly is the original work of Cristo Cola, licensed under the
[Apache License 2.0](LICENSE). If you redistribute it or a work based on it,
the license asks you to keep the attribution in [NOTICE](NOTICE).
