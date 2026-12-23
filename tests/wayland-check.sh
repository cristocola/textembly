#!/bin/sh
# Runs the release program from /dist on Wayland in two compositors: Sway,
# which draws the title bar, and Weston nested in Sway, which leaves the title
# bar to the program as GNOME does. Screenshots go to /out when it is mounted.
set -eu
pass() { printf '  ok    %s\n' "$*"; }
fail() { printf '  FAIL  %s\n' "$*" >&2; exit 1; }
printf 'Wayland\n'

export XDG_RUNTIME_DIR=/tmp/runtime
mkdir -m 700 "$XDG_RUNTIME_DIR"
unset DISPLAY
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT

wait_socket() {
    for _ in $(seq 100); do [ -S "$XDG_RUNTIME_DIR/$1" ] && return 0; sleep 0.1; done
    fail "compositor socket $1 did not appear"
}

# Starts the program on a compositor and checks that it keeps running.
run_on() {
    compositor=$1 display=$2 file=/tmp/$1.txt
    printf 'Textembly on %s.\nA second line of text.\n' "$compositor" > "$file"
    WAYLAND_DISPLAY=$display /dist/textembly "$file" > "/tmp/$compositor.log" 2>&1 &
    pid=$!
    sleep 2
    kill -0 "$pid" 2>/dev/null || fail "$compositor: the program exited: $(cat "/tmp/$compositor.log")"
    [ ! -s "/tmp/$compositor.log" ] || fail "$compositor: $(cat "/tmp/$compositor.log")"
    if [ -d /out ] && [ -w /out ]; then grim "/out/wayland-$compositor.png"; fi
}

printf 'output HEADLESS-1 resolution 1100x700\ndefault_border normal\n' > /tmp/sway.conf
WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
    sway -c /tmp/sway.conf > /tmp/sway-server.log 2>&1 &
wait_socket wayland-1
export WAYLAND_DISPLAY=wayland-1

run_on sway wayland-1
swaymsg -s "$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock)" -t get_tree | grep -q '"name": "sway.txt — Textembly"' ||
    fail "sway lists no Textembly window"
swaymsg -s "$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock)" -t get_tree | grep -q '"app_id": "textembly"' ||
    fail "the window does not carry the name of its menu entry"
kill "$pid"
pass "Sway shows the window with its own title bar"

weston --backend=wayland --renderer=pixman --socket=wl-nested --width=800 --height=500 \
    > /tmp/weston-server.log 2>&1 &
wait_socket wl-nested
sleep 1
run_on weston wl-nested
pass "Weston shows the window with the title bar Textembly draws"

# Last, on Sway: copy and paste, with another program writing the clipboard
# while Textembly keeps the keyboard. A compositor refuses a request that
# carries an old serial.
export WAYLAND_DISPLAY=wayland-1
# Headless Sway has a keyboard only while wtype runs, and a window that gets
# one anew gets a fresh serial with it, which would hide the fault. So one
# wtype stays for the whole test.
wtype -s 600000 &
sleep 0.5
clip() { timeout 3 wl-paste -n 2>/dev/null || true; }
# One key for each run of wtype: it numbers the keys of a run from 9, and FLTK
# takes the key codes 10 to 19 for the digit keys.
press() { wtype "$@"; sleep 0.4; }
ctrl() { press -M ctrl -k "$1" -m ctrl; }
ctrl_shift() { press -M ctrl -M shift -k "$1" -m shift -m ctrl; }
other() { wl-copy 'another program'; sleep 0.4; }
expect() {
    [ "$(clip)" = "$1" ] && return
    gone=
    kill -0 "$pid" 2>/dev/null || gone=", and the program is gone: $(tail -n 3 /tmp/clip.log)"
    fail "$2: the clipboard holds '$(clip | head -c 60)'$gone"
}
open_text() {
    /dist/textembly /tmp/clip.txt > /tmp/clip.log 2>&1 &
    pid=$!
    sleep 2
}
printf 'alpha' > /tmp/clip.txt
open_text
ctrl a
other; ctrl c; expect alpha "Ctrl+C"
other; ctrl_shift c; expect alpha "Shift+Ctrl+C"
other; ctrl Insert; expect alpha "Ctrl+Insert"
other; ctrl x; expect alpha "Ctrl+X"
ctrl z
ctrl f; press 'lph'; press -k Return
other; ctrl c; expect lph "Ctrl+C in the find box"
press -k Escape
wl-copy 'from another program'; sleep 0.4
ctrl a; ctrl_shift v; ctrl s
[ "$(cat /tmp/clip.txt)" = 'from another program' ] || fail "Shift+Ctrl+V: the file holds '$(cat /tmp/clip.txt)'"
kill "$pid"
pass "copy, cut and paste work after another program has used the clipboard"

# The keyboard of the last wtype is gone, so the next window opens with no
# keyboard in use. Its first copy then reads a large file.
head -c 3000000 /dev/zero | tr '\0' a > /tmp/clip.txt
open_text
kill -0 "$pid" 2>/dev/null || fail "a window opened with no keyboard in use: $(tail -n 3 /tmp/clip.log)"
pass "a window opens while no keyboard is in use"

# A reader may stop early. That sends a signal that must not end the program.
ctrl a; ctrl c
# A file of this size keeps the window busy for a moment before the copy is out.
size=0
for _ in $(seq 20); do
    size=$(clip | wc -c)
    [ "$size" = 3000000 ] && break
    sleep 0.5
done
[ "$size" = 3000000 ] || fail "Ctrl+C on a large file: the clipboard holds $size bytes"
timeout 5 wl-paste -n 2>/dev/null | head -c 10 >/dev/null || true
sleep 1
kill -0 "$pid" 2>/dev/null || {
    wait "$pid" && status=0 || status=$?
    fail "a reader that stopped early ended the program (status $status): $(tail -n 3 /tmp/clip.log)"
}
kill "$pid"
pass "a reader that stops early does no harm"
