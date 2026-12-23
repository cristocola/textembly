#!/bin/sh
# distro-check.sh BASE: builds the container for one distribution and runs
# tests/install-check.sh in it. BASE "wayland" runs tests/wayland-check.sh in
# a Debian with Sway and Weston. `make install-check` starts all of them side
# by side, so the output comes in one piece at the end.
set -eu
cd "$(dirname "$0")/.."
case $1 in
    wayland) base=debian:13 extra="sway weston grim wtype wl-clipboard" check=wayland-check.sh ;;
    *) base=$1 extra="" check=install-check.sh ;;
esac
image=textembly-distro:$(echo "$1" | tr ':/' '--')
output=$(
    docker build -q --build-arg BASE="$base" --build-arg EXTRA="$extra" -t "$image" \
        -f tests/distro.Dockerfile tests 2>&1 >/dev/null &&
    docker run --rm --init --network none -v "$PWD/dist":/dist:ro -v "$PWD/tests":/tests:ro \
        "$image" sh "/tests/$check" 2>&1
) && failed=0 || failed=1
printf '%s\n' "$output"
exit $failed
