#!/bin/sh
# Runs in a container from tests/distro.Dockerfile with the release files
# mounted at /dist. It installs Textembly the way the README tells a user to,
# opens files through the desktop's default app and uninstalls it again.
set -eu
# shellcheck source=/dev/null
. /etc/os-release
name=$PRETTY_NAME
pass() { printf '  ok    %s\n' "$*"; }
fail() { printf '  FAIL  %s\n' "$*" >&2; exit 1; }
printf '%s\n' "$name"

cd "$HOME"
python3 -m http.server 8000 --bind 127.0.0.1 --directory /dist >/dev/null 2>&1 &
mkdir -p /tmp/broken && cp /dist/* /tmp/broken/ && printf 'x' >> /tmp/broken/textembly
python3 -m http.server 8001 --bind 127.0.0.1 --directory /tmp/broken >/dev/null 2>&1 &
Xvfb :99 -screen 0 1024x768x24 -nolisten tcp >/dev/null 2>&1 &
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
export DISPLAY=:99
python3 - <<'EOF'
import time, urllib.request
for _ in range(100):
    try:
        urllib.request.urlopen("http://127.0.0.1:8000/SHA256SUMS")
        urllib.request.urlopen("http://127.0.0.1:8001/SHA256SUMS")
        break
    except OSError:
        time.sleep(0.1)
EOF

# The one-line install from the README, with curl or with wget.
download() {
    if command -v curl >/dev/null 2>&1; then curl -fsSL "$1"; else wget -qO- "$1"; fi
}
tool=$(command -v curl >/dev/null 2>&1 && echo curl || echo wget)
version=$(/dist/textembly --version)

if download http://127.0.0.1:8001/install.sh |
        TEXTEMBLY_BASE_URL=http://127.0.0.1:8001 sh -s -- --default > broken.log 2>&1; then
    fail "a download with the wrong checksum installed"
fi
grep -q "does not match its checksum" broken.log || fail "checksum message: $(cat broken.log)"
[ ! -e .local/bin/textembly ] || fail "a download with the wrong checksum left a program behind"
pass "a damaged download stops the install"

download http://127.0.0.1:8000/install.sh |
    TEXTEMBLY_BASE_URL=http://127.0.0.1:8000 sh -s -- --default > install.log 2>&1 ||
    fail "install: $(cat install.log)"
grep -q "Installed $version" install.log || fail "install output: $(cat install.log)"
[ "$(.local/bin/textembly --version)" = "$version" ] || fail "the installed program"
pass "installed $version with $tool"

desktop-file-validate .local/share/applications/textembly.desktop || fail "the menu entry is not valid"
pass "the menu entry is valid"

for type in text/plain text/markdown; do
    [ "$(xdg-mime query default $type)" = textembly.desktop ] || fail "xdg-mime default for $type"
    gio mime $type 2>/dev/null | grep -q "^Default application.*textembly.desktop" ||
        fail "gio default for $type: $(gio mime $type 2>&1)"
done
pass "Textembly is the default app for text/plain and text/markdown"

# Opens a file with a launcher and checks that the installed program shows it.
open_with() {
    launcher=$1 file=$2
    $launcher "$file" > open.log 2>&1 &
    window=$(timeout 10 xdotool search --sync --name "^$file " | head -n 1)
    [ -n "$window" ] || fail "$launcher $file shows no window: $(cat open.log)"
    pid=$(xdotool getwindowpid "$window")
    [ "$(readlink "/proc/$pid/exe")" = "$HOME/.local/bin/textembly" ] ||
        fail "$launcher $file started $(readlink "/proc/$pid/exe")"
    kill "$pid"
    timeout 5 sh -c "while xdotool getwindowname $window >/dev/null 2>&1; do sleep 0.1; done" ||
        fail "the window of $file stays open"
    pass "$launcher $file opens it in Textembly"
}
printf '# Notes\n\nA first line of text.\n' > 'notes with spaces.md'
printf 'A plain text file.\n' > plain.txt
open_with xdg-open 'notes with spaces.md'
open_with xdg-open plain.txt
open_with 'gio open' plain.txt

# From the applications menu there is no file: the file picker opens.
gio launch .local/share/applications/textembly.desktop > menu.log 2>&1 &
window=$(timeout 10 xdotool search --sync --name '^Open a text file$' | head -n 1)
[ -n "$window" ] || fail "the menu entry shows no file picker: $(cat menu.log)"
kill "$(xdotool getwindowpid "$window")"
[ ! -e -- ] || fail "the menu entry made a file named --"
pass "the menu entry without a file opens the file picker"

TEXTEMBLY_BASE_URL=http://127.0.0.1:8000 sh -c "$(download http://127.0.0.1:8000/install.sh)" \
    > again.log 2>&1 < /dev/null || fail "second install: $(cat again.log)"
[ "$(xdg-mime query default text/plain)" = textembly.desktop ] || fail "the second install changed the default"
pass "a second install over the first works"

(
    export HOME="/tmp/home with space"
    mkdir -p "$HOME" && cd "$HOME"
    download http://127.0.0.1:8000/install.sh |
        TEXTEMBLY_BASE_URL=http://127.0.0.1:8000 sh -s -- --default > install.log 2>&1 ||
        fail "install into $HOME: $(cat install.log)"
    desktop-file-validate .local/share/applications/textembly.desktop || fail "the menu entry in $HOME"
    printf 'A plain text file.\n' > plain.txt
    open_with 'gio launch .local/share/applications/textembly.desktop' plain.txt
)
pass "a home folder with a space in its name works"

download http://127.0.0.1:8000/install.sh | sh -s -- --uninstall > uninstall.log 2>&1 ||
    fail "uninstall: $(cat uninstall.log)"
[ ! -e .local/bin/textembly ] && [ ! -e .local/share/applications/textembly.desktop ] ||
    fail "uninstall left files behind"
! grep -q textembly .config/mimeapps.list 2>/dev/null || fail "uninstall left $(cat .config/mimeapps.list)"
pass "uninstall removes the program, the menu entry and the default"
