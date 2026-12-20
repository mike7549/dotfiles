#!/usr/bin/bash
# Restores the normal display layout before the PC sleeps/hibernates.
#
# Runs as a user service (sunshine-sleep-watch.service), because a system-sleep
# hook runs as root after the user session is frozen and can't reach KWin.
# A logind "delay" lock holds off sleep until sunshine-undo is done
# (at most InhibitDelayMaxSec, 5s by default).
set -uo pipefail

LOCK_PID=""

take_lock() {
    [[ -n "$LOCK_PID" ]] && return
    systemd-inhibit --what=sleep --mode=delay --who="Sunshine" \
        --why="Restore display layout before sleep" sleep infinity &
    LOCK_PID=$!
}

release_lock() {
    [[ -z "$LOCK_PID" ]] && return
    kill "$LOCK_PID" 2>/dev/null
    wait "$LOCK_PID" 2>/dev/null
    LOCK_PID=""
}

trap release_lock EXIT
trap 'exit 0' TERM INT

take_lock

while IFS= read -r line; do
    case "$line" in
        *"Manager.PrepareForSleep (true,)"*)
            timeout 4 sunshine-undo </dev/null || echo "WARNING: sunshine-undo failed"
            release_lock
            ;;
        *"Manager.PrepareForSleep (false,)"*)
            take_lock
            ;;
    esac
done < <(exec gdbus monitor --system --dest org.freedesktop.login1 --object-path /org/freedesktop/login1)

echo "ERROR: lost connection to logind"
exit 1
