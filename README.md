# Textembly

Textembly is a blazing fast plain text editor for Linux. Its file core is
written in x86-64 assembly so that a file opens as quickly as possible. A
10 MB file is on screen in 54 ms, about 5 times faster than with the next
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

Each editor opened 4 files between 10 KB and 50 MB, 5 times each. Where a
launch takes less than 0.3 s it ran 25 times, because short times vary more.
Each launch started a new process in a clean Arch Linux container with its own
X server (Xvfb). The time runs from the launch to the last drawing in the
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

`textembly notes.txt` opens a file. Without a path Textembly opens an empty
page that is ready to write on, and the first save asks for a name. A new path
starts an empty file that the first save creates.

| Key | Action |
| --- | --- |
| Ctrl+S | Save the file |
| Ctrl+F | Go to the find box |
| F3 or Enter | Select the next match. The search ignores case and continues from the top. |
| Alt+Z | Wrap long lines at the window edge, or switch wrapping off |
| Alt+D | Switch between a dark and a light window. The next start keeps the choice. |
| Ctrl+Q | Close the window, with a question first if there are unsaved changes |
| Escape | Return to the text |
| Ctrl+Z | Undo |
| Ctrl+X, Ctrl+C, Ctrl+V | Cut, copy and paste |
| Ctrl+Shift+C, Ctrl+Shift+V | Copy and paste, as in a terminal |

Long lines wrap at the window edge. Files over 4 MiB open unwrapped so that
typing stays quick, and Alt+Z wraps them as well.

**Changes from outside.** When another program saves the open file, the window
shows the new text and keeps your place in it. If you have unsaved edits, they
stay and the title says that the file changed on disk. Ctrl+S then offers to
save your text as a copy or to overwrite the other version.

**Read only files.** A file that you have no permission to change opens for
reading and the title says so. Text in an older encoding such as Windows 1252
opens the same way. You can search it and copy from it.

**Line endings.** Textembly keeps the LF or CRLF line endings of a file. If a
file mixes the two, the first save asks which one to use.

## Design

The program has two parts. `textembly.asm` loads, checks and saves the file.
`textembly.cpp` is the window, built with the FLTK toolkit. The download and
the Arch package use FLTK with 4 fixes for Wayland, kept in
`release/fltk-wayland.patch`.

A save writes the text to a temporary file next to the original and syncs it
to disk. A single atomic rename then puts it in place, so after a crash the
old version or the new one is complete on disk. The saved file keeps its
owner, group and permission bits. If a save fails, a dialog names the reason
and offers to save a copy. Saving works the same way on USB sticks with FAT or
exFAT and on NTFS drives.

Textembly opens UTF-8 text up to 64 MiB. A symbolic link opens the file it
points to and stays a link.

## Build and test

| Needed for | Arch Linux packages |
| --- | --- |
| Building | `nasm` `make` `gcc` `fltk` |
| Tests | `python` `xorg-server-xvfb` `xdotool` `imagemagick` |
| Release and install checks | `docker` |

```sh
make                 # builds ./textembly
make check           # calls the assembly file core on real files
make check-window    # types into the real window in private X servers
make docker-check    # runs both in a clean Arch Linux container
make release         # builds the release files in dist/
make install-check   # runs the install command above on the distributions below
make bench           # measures the editors and redraws the figures in docs/
make install         # installs into ~/.local with an Open With entry
```

`make` and `make install` use the FLTK of your system. Copy can stop working
on Wayland in a program built that way.

`make install-check` also opens files from the applications menu and through
the default app. It then runs the release on Wayland in Sway and in Weston.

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
