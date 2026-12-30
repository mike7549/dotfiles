#!/usr/bin/bash
# Turns the desktop's displays off/on around a Moonshine stream.
# Usage: moonshine-display.sh off|on
#
# Moonshine renders in its own compositor, so no dummy output is needed. This uses
# DPMS because KWin refuses to disable the last remaining output. Local mouse or
# keyboard input wakes the displays, so a crash can't leave them stuck off.
#
# Always exits 0 once called correctly: a failing pre_command stops the launch.
set -uo pipefail

STATE="${1:-}"
if [[ "$STATE" != "on" && "$STATE" != "off" ]]; then
    echo "Usage: $0 off|on" >&2
    exit 2
fi

# Moonshine passes the streamed application's environment; use the desktop's instead
RUNTIME_DIR="/run/user/$(id -u)"
export XDG_RUNTIME_DIR="$RUNTIME_DIR"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$RUNTIME_DIR/bus"
DISPLAY_NAME=$(systemctl --user show-environment | sed -n 's/^WAYLAND_DISPLAY=//p')

if [[ -z "$DISPLAY_NAME" || ! -S "$RUNTIME_DIR/$DISPLAY_NAME" ]]; then
    echo "No desktop session running, leaving displays alone"
    exit 0
fi

if env -u DISPLAY WAYLAND_DISPLAY="$DISPLAY_NAME" QT_QPA_PLATFORM=wayland LC_ALL=C.UTF-8 \
    timeout 10 kscreen-doctor --dpms "$STATE"; then
    echo "Displays turned $STATE"
else
    echo "WARNING: could not turn displays $STATE" >&2
fi
exit 0
