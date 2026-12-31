#!/usr/bin/env bash
# Usage: game-display-session LAYOUT HDR COMMAND [ARGS...]
# Runs COMMAND on the display layout LAYOUT (empty leaves the layout alone) and,
# if HDR is "true", "500", or "1000", with HDR enabled (and in that mode).
# On exit, undoes only what it changed.
set -euo pipefail

# Steam's library overrides are for the game; they can break the Nix-built tools.
tool() {
    env -u LD_LIBRARY_PATH -u LD_PRELOAD "$@"
}

lock_held=false
lock_fd=""
lock_display() {
    [[ "$lock_held" == true ]] && return 0
    exec {lock_fd}>"${XDG_RUNTIME_DIR:-/tmp}/game-display-session-${UID}.lock"
    flock "$lock_fd"
    lock_held=true
}
unlock_display() {
    [[ "$lock_held" == true ]] || return 0
    exec {lock_fd}>&-
    lock_held=false
}

do_restore() {
    local do_hdr="$1"
    local prev_hdr_mode="$2"
    local prev_layout="$3"
    trap '' HUP INT TERM
    lock_display
    # HDR first: hdr-toggle acts on the primary output of the active layout.
    if [[ "$do_hdr" == true ]]; then
        tool hdr-toggle disable || echo "game-display-session: could not turn HDR back off" >&2
    elif [[ -n "$prev_hdr_mode" ]]; then
        tool hdr-toggle "$prev_hdr_mode" || echo "game-display-session: could not restore HDR mode '$prev_hdr_mode'" >&2
    fi
    if [[ -n "$prev_layout" ]]; then
        local attempt restored=false
        for attempt in 1 2 3; do
            if tool display-layout "$prev_layout"; then
                restored=true
                break
            fi
            [[ "$attempt" == 3 ]] || sleep "${GDS_RESTORE_RETRY_SECONDS:-1}"
        done
        if [[ "$restored" != true ]]; then
            echo "game-display-session: could not restore layout '$prev_layout'" >&2
        fi
    fi
    unlock_display
}

if [[ "${1:-}" == --restore-after ]]; then
    # Runs inside a transient systemd user unit so Steam's subreaper SIGKILL
    # cannot interrupt display/HDR restoration.
    waitpid -e "$2" 2>/dev/null || true
    do_restore "$3" "$4" "$5"
    exit 0
fi

layout="$1"
hdr="$2"
shift 2

child=""
hdr_changed=false
previous_hdr_mode=""
previous_layout=""
watcher_started=false
watcher_pid=""

# shellcheck disable=SC2329 # Invoked by the EXIT trap.
restore() {
    trap '' HUP INT TERM
    if [[ "$watcher_started" == true ]]; then
        # Wait for the out-of-tree restore unit on normal exit; if Steam
        # SIGKILLs us during its 2s stop timeout, the unit keeps running.
        if [[ -n "$watcher_pid" && "$watcher_pid" != 0 ]]; then
            waitpid -e "$watcher_pid" 2>/dev/null || true
        fi
        return 0
    fi
    do_restore "$hdr_changed" "$previous_hdr_mode" "$previous_layout"
}

# shellcheck disable=SC2329 # Invoked by the signal trap.
stop() {
    [[ -n "$child" ]] || exit 143
    kill -TERM "$child" 2>/dev/null || true
}

trap restore EXIT
trap stop HUP INT TERM

lock_display

if [[ -n "$layout" ]]; then
    # A live state matching no layout has no name to go back to.
    current=$(tool display-layout current) || current=""
    if [[ "$current" != "$layout" ]]; then
        previous_layout="$current"
        tool display-layout "$layout"
    fi
fi

if [[ "$hdr" != false ]]; then
    if ! hdr_state=$(tool hdr-toggle status); then
        echo "game-display-session: leaving HDR alone: $hdr_state" >&2
    elif [[ "$hdr_state" == disabled ]]; then
        hdr_changed=true
        if [[ "$hdr" == true ]]; then
            tool hdr-toggle enable
        else
            tool hdr-toggle "$hdr"
        fi
    elif [[ "$hdr" != true ]]; then
        current_hdr_mode=$(tool hdr-toggle mode 2>/dev/null || true)
        if [[ "$current_hdr_mode" != "$hdr" ]]; then
            if [[ "$current_hdr_mode" == 500 || "$current_hdr_mode" == 1000 ]]; then
                previous_hdr_mode="$current_hdr_mode"
            fi
            tool hdr-toggle "$hdr"
        fi
    fi
fi

unlock_display

# In the background so that a signal reaches the command at once; bash would
# otherwise hold it until the command exits.
"$@" <&0 &
child=$!

# Run restoration in a transient systemd user unit so Steam's subreaper
# (steam-runtime-supervisor --terminate-when-signaled, 2s SIGKILL timeout)
# cannot kill the restore before HDR and layout switch back.
if [[ "$hdr_changed" == true || -n "$previous_hdr_mode" || -n "$previous_layout" ]] \
    && [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" || -S "${XDG_RUNTIME_DIR:-}/bus" ]] \
    && command -v systemd-run >/dev/null 2>&1; then
    self=$(realpath -- "$0")
    watcher_unit="game-display-session-restore-$$"
    if tool systemd-run --user --quiet --collect --unit="$watcher_unit" -- \
        "$BASH" "$self" --restore-after "$child" "$hdr_changed" "$previous_hdr_mode" "$previous_layout"; then
        watcher_started=true
        watcher_pid=$(tool systemctl --user show -p MainPID --value "$watcher_unit" 2>/dev/null || true)
    fi
fi

status=0
wait "$child" || status=$?
# A trapped signal ends `wait` early, before the command is gone.
while kill -0 "$child" 2>/dev/null; do
    status=0
    wait "$child" || status=$?
done
exit "$status"
