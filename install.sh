#!/bin/sh
# Installs Textembly for the current user: the program goes to
# ~/.local/bin/textembly and an entry goes to the applications menu.
#
#   curl -fsSL https://github.com/cristocola/textembly/releases/latest/download/install.sh | sh
#
# Options:
#   --default      also make Textembly the default app for text and Markdown files
#   --no-default   install without asking about the default app
#   --uninstall    remove Textembly and its default app settings
set -eu

base_url=${TEXTEMBLY_BASE_URL:-https://github.com/cristocola/textembly/releases/latest/download}
bin_dir=$HOME/.local/bin
app_dir=${XDG_DATA_HOME:-$HOME/.local/share}/applications
mime_list=${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list

say() { printf '%s\n' "$*"; }
fail() { printf 'Textembly install: %s\n' "$*" >&2; exit 1; }

fetch() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 2 -o "$2" "$1"
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O "$2" "$1"
    else
        fail "curl or wget is needed to download Textembly."
    fi
}

refresh_menu() {
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database -q "$app_dir" 2>/dev/null || true
    fi
}

uninstall() {
    rm -f "$bin_dir/textembly" "$app_dir/textembly.desktop"
    if [ -f "$mime_list" ]; then
        sed -i -E '/^[^=]+=textembly\.desktop;?$/d' "$mime_list"
    fi
    refresh_menu
    say "Textembly is removed."
}

default=ask
case ${1:-} in
    --default) default=yes ;;
    --no-default) default=no ;;
    --uninstall) uninstall; exit 0 ;;
    "") ;;
    *) fail "unknown option $1. The options are --default, --no-default and --uninstall." ;;
esac

[ "$(uname -s)" = Linux ] || fail "Textembly runs on Linux."
[ "$(uname -m)" = x86_64 ] || fail "the download is for x86-64 computers. On $(uname -m), build Textembly from source."
case $bin_dir in
    *[\"\`\$%\\]*)
        fail "the path $bin_dir contains a character that a menu entry cannot hold." ;;
    *[!A-Za-z0-9/._+-]*) exec_path="\"$bin_dir/textembly\"" ;;
    *) exec_path="$bin_dir/textembly" ;;
esac

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
say "Downloading Textembly."
fetch "$base_url/SHA256SUMS" "$tmp/SHA256SUMS"
for file in textembly textembly.desktop; do
    fetch "$base_url/$file" "$tmp/$file"
    expected=$(awk -v f="$file" '$2 == f { print $1 }' "$tmp/SHA256SUMS")
    actual=$(sha256sum "$tmp/$file" | cut -d ' ' -f 1)
    [ -n "$expected" ] && [ "$expected" = "$actual" ] ||
        fail "the download of $file does not match its checksum. Please run the installer again."
done

chmod 755 "$tmp/textembly"
missing=$(ldd "$tmp/textembly" 2>/dev/null | awk '/=> not found/ { print $1 }' | tr '\n' ' ')
[ -z "$missing" ] ||
    fail "Textembly needs these libraries: $missing. Install them with your package manager and run the installer again."
version=$("$tmp/textembly" --version 2>&1) || fail "the program does not start on this system: $version"

mkdir -p "$bin_dir" "$app_dir"
cp "$tmp/textembly" "$bin_dir/.textembly.new"
mv -f "$bin_dir/.textembly.new" "$bin_dir/textembly"
sed "s|^Exec=.*|Exec=$exec_path -- %f|" "$tmp/textembly.desktop" > "$app_dir/textembly.desktop"
refresh_menu
say "Installed $version in $bin_dir."
say "Textembly is in the applications menu and in the Open With menu of your file manager."

if [ "$default" = ask ]; then
    default=no
    if (: < /dev/tty) 2>/dev/null; then
        printf 'Open text and Markdown files with Textembly by default? [y/N] ' > /dev/tty
        read -r answer < /dev/tty || answer=
        case $answer in [Yy]*) default=yes ;; esac
    fi
fi
if [ "$default" = yes ]; then
    mkdir -p "$(dirname "$mime_list")"
    if ! command -v xdg-mime >/dev/null 2>&1; then
        say "The default app stays as it is because xdg-mime is missing. It comes with the xdg-utils package."
    elif xdg-mime default textembly.desktop text/plain text/markdown 2>/dev/null; then
        say "Text and Markdown files now open in Textembly."
    else
        say "xdg-mime could not make Textembly the default app. Open With in the file manager can set it."
    fi
fi

case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *) say "To start textembly from a terminal, add $bin_dir to your PATH." ;;
esac
