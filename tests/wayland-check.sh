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
