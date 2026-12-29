#!/usr/bin/env bash
# Usage: game-display-session LAYOUT HDR COMMAND [ARGS...]
# Runs COMMAND on the display layout LAYOUT (empty leaves the layout alone) and,
# if HDR is "true", with HDR on. On exit, undoes only what it changed.
set -euo pipefail

layout="$1"
hdr="$2"
shift 2

child=""
hdr_changed=false
previous_layout=""

# Steam's library overrides are for the game; they can break the Nix-built tools.
tool() {
    env -u LD_LIBRARY_PATH -u LD_PRELOAD "$@"
}

# shellcheck disable=SC2329 # Invoked by the EXIT trap.
restore() {
    trap '' HUP INT TERM
    # HDR first: hdr-toggle acts on the primary output of the active layout.
    if [[ "$hdr_changed" == true ]]; then
        tool hdr-toggle disable || echo "game-display-session: could not turn HDR back off" >&2
    fi
    if [[ -n "$previous_layout" ]]; then
        tool display-layout "$previous_layout" || echo "game-display-session: could not restore layout '$previous_layout'" >&2
    fi
}

# shellcheck disable=SC2329 # Invoked by the signal trap.
stop() {
    [[ -n "$child" ]] || exit 143
    kill -TERM "$child" 2>/dev/null || true
}

trap restore EXIT
trap stop HUP INT TERM

if [[ -n "$layout" ]]; then
    # A live state matching no layout has no name to go back to.
    current=$(tool display-layout current) || current=""
    if [[ "$current" != "$layout" ]]; then
        previous_layout="$current"
        tool display-layout "$layout"
    fi
fi

if [[ "$hdr" == true ]]; then
    if ! hdr_state=$(tool hdr-toggle status); then
        echo "game-display-session: leaving HDR alone: $hdr_state" >&2
    elif [[ "$hdr_state" == disabled ]]; then
        hdr_changed=true
        tool hdr-toggle enable
    fi
fi

# In the background so that a signal reaches the command at once; bash would
# otherwise hold it until the command exits.
"$@" <&0 &
child=$!
status=0
wait "$child" || status=$?
# A trapped signal ends `wait` early, before the command is gone.
while kill -0 "$child" 2>/dev/null; do
    status=0
    wait "$child" || status=$?
done
exit "$status"
