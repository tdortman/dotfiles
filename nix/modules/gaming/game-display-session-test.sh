#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash util-linux
# shellcheck shell=bash
# Tests for game-display-session.sh with stateful display-layout and hdr-toggle
# fakes, since the real ones change the monitors.
# Run: nix/modules/gaming/game-display-session-test.sh
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAIL=0
export STATE="$TMP"
export XDG_RUNTIME_DIR="$TMP/run"
unset DBUS_SESSION_BUS_ADDRESS
mkdir -p "$TMP/bin" "$TMP/systemd-bin" "$XDG_RUNTIME_DIR"

cat >"$TMP/bin/display-layout" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == current ]]; then
    [[ -s "$STATE/layout" ]] || exit 1
    exec cat "$STATE/layout"
fi
echo "layout $1" >>"$STATE/calls"
if [[ "$1" == "${LAYOUT_FAIL_ONCE:-}" && ! -e "$STATE/failed_once" ]]; then
    touch "$STATE/failed_once"
    exit 1
fi
[[ "$1" != "${LAYOUT_FAIL:-}" ]] || exit 1
[[ -z "${LAYOUT_DELAY:-}" ]] || sleep "$LAYOUT_DELAY"
echo "$1" >"$STATE/layout"
EOF
cat >"$TMP/bin/hdr-toggle" <<'EOF'
#!/usr/bin/env bash
[[ -z "${HDR_FAIL:-}" ]] || { echo "Bailing."; exit 1; }
[[ "$1" != status ]] || exec cat "$STATE/hdr"
if [[ "$1" == mode ]]; then
    [[ -s "$STATE/hdr_mode" ]] || exit 1
    exec cat "$STATE/hdr_mode"
fi
echo "hdr $1 on $(cat "$STATE/layout")" >>"$STATE/calls"
[[ -z "${HDR_DELAY:-}" ]] || sleep "$HDR_DELAY"
case "$1" in
enable | disable)
    echo "${1}d" >"$STATE/hdr"
    ;;
500 | 1000)
    echo "enabled" >"$STATE/hdr"
    echo "$1" >"$STATE/hdr_mode"
    ;;
esac
EOF
cat >"$TMP/bin/game" <<'EOF'
#!/usr/bin/env bash
echo "game $*" >>"$STATE/calls"
echo "$$" >"$STATE/game.pid"
trap 'echo "game stopped" >>"$STATE/calls"; exit 9' TERM
[[ "${1:-}" != hang ]] || while :; do sleep 0.05; done
exit "${GAME_EXIT:-0}"
EOF
cat >"$TMP/systemd-bin/systemd-run" <<'EOF'
#!/usr/bin/env bash
unit=""
while [[ $# -gt 0 ]]; do
    case "$1" in
    --unit=*) unit="${1#--unit=}"; shift ;;
    --) shift; break ;;
    *) shift ;;
    esac
done
# Detach into a separate session so killing the game wrapper does not kill the watcher.
setsid "$@" </dev/null >/dev/null 2>>"$STATE/watcher.err" &
echo "$!" >"$STATE/unit-${unit}.pid"
EOF
cat >"$TMP/systemd-bin/systemctl" <<'EOF'
#!/usr/bin/env bash
unit="${*: -1}"
cat "$STATE/unit-${unit}.pid" 2>/dev/null || echo 0
EOF
chmod +x "$TMP/bin/"* "$TMP/systemd-bin/"*

wait_for() { # <desc> <cmd...>
    local desc="$1"
    shift
    for _ in $(seq 1 100); do
        if "$@"; then
            return 0
        fi
        sleep 0.05
    done
    echo "FAIL: timed out waiting for $desc" >&2
    [[ ! -s "$TMP/watcher.err" ]] || cat "$TMP/watcher.err" >&2
    return 1
}

check() { # <name> <rc-want> <calls-want, "; "-separated>
    local calls
    calls=$(paste -sd';' "$TMP/calls" | sed 's/;/; /g')
    if [[ "$RC" == "$2" && "$calls" == "$3" ]]; then
        echo "ok: $1"
    else
        echo "FAIL: $1 (rc=$RC calls='$calls')"
        [[ ! -s "$TMP/watcher.err" ]] || cat "$TMP/watcher.err" >&2
        FAIL=1
    fi
}

setup() { # <layout> <hdr state> [hdr mode]
    echo "$1" | sed '/^$/d' >"$TMP/layout"
    echo "$2" >"$TMP/hdr"
    if [[ -n "${3:-}" ]]; then
        echo "$3" >"$TMP/hdr_mode"
    else
        rm -f "$TMP/hdr_mode"
    fi
    : >"$TMP/calls"
    rm -f "$TMP/game.pid" "$TMP"/unit-*.pid "$TMP/watcher.err" "$TMP/failed_once"
}

run() {
    RC=0
    PATH="$TMP/bin:$PATH" bash "$HERE/game-display-session.sh" "$@" 2>/dev/null || RC=$?
}

setup intel disabled; GAME_EXIT=7 run nvidia true game "a b"
check "switches, then restores HDR before layout, keeps exit status" 7 \
    "layout nvidia; hdr enable on nvidia; game a b; hdr disable on nvidia; layout intel"

setup intel disabled; run nvidia false game
check "SDR leaves HDR alone" 0 "layout nvidia; game ; layout intel"

setup nvidia enabled; run nvidia true game
check "changes nothing that is already set" 0 "game "

setup "" disabled; run nvidia false game
check "unnamed previous state is not restored" 0 "layout nvidia; game "

setup intel disabled; run "" false game
check "no layout configured" 0 "game "

setup intel disabled; HDR_FAIL=1 run nvidia true game
check "unavailable HDR toggling does not block the game" 0 "layout nvidia; game ; layout intel"

setup intel disabled; LAYOUT_FAIL=nvidia run nvidia true game
check "failed switch goes back and does not start the game" 1 "layout nvidia; layout intel"

setup intel disabled
PATH="$TMP/bin:$PATH" bash "$HERE/game-display-session.sh" nvidia true game hang &
pid=$!
wait_for "game start" grep -q '^game hang' "$TMP/calls"
sleep 0.2
kill -TERM "$pid"
RC=0
wait "$pid" || RC=$?
check "SIGTERM stops the game, then restores" 9 \
    "layout nvidia; hdr enable on nvidia; game hang; game stopped; hdr disable on nvidia; layout intel"

# Out-of-tree restore via systemd-run survives SIGKILL of the wrapper and game.
setup intel disabled
DBUS_SESSION_BUS_ADDRESS=fake PATH="$TMP/systemd-bin:$TMP/bin:$PATH" \
    bash "$HERE/game-display-session.sh" nvidia true game hang &
pid=$!
wait_for "systemd watcher" test -s "$TMP/unit-game-display-session-restore-${pid}.pid"
wait_for "game pid" test -s "$TMP/game.pid"
watcher_pid=$(cat "$TMP/unit-game-display-session-restore-${pid}.pid")
game_pid=$(cat "$TMP/game.pid")
kill -KILL "$pid" "$game_pid"
RC=0
wait "$pid" 2>/dev/null || RC=$?
waitpid -e "$watcher_pid"
check "SIGKILL of wrapper and game still restores via systemd watcher" 137 \
    "layout nvidia; hdr enable on nvidia; game hang; hdr disable on nvidia; layout intel"

# A new session launched while a slow out-of-tree restore is running waits for
# the restore lock rather than racing against it.
setup intel disabled
DBUS_SESSION_BUS_ADDRESS=fake LAYOUT_DELAY=0.25 PATH="$TMP/systemd-bin:$TMP/bin:$PATH" \
    bash "$HERE/game-display-session.sh" nvidia true game hang &
pid=$!
wait_for "systemd watcher" test -s "$TMP/unit-game-display-session-restore-${pid}.pid"
wait_for "game pid" test -s "$TMP/game.pid"
watcher_pid=$(cat "$TMP/unit-game-display-session-restore-${pid}.pid")
game_pid=$(cat "$TMP/game.pid")
kill -KILL "$pid" "$game_pid"
wait "$pid" 2>/dev/null || true
wait_for "restore start" grep -q '^hdr disable on nvidia$' "$TMP/calls"
RC=0
DBUS_SESSION_BUS_ADDRESS=fake PATH="$TMP/systemd-bin:$TMP/bin:$PATH" \
    bash "$HERE/game-display-session.sh" nvidia true game second 2>/dev/null || RC=$?
waitpid -e "$watcher_pid"
check "next session serializes behind in-flight restore" 0 \
    "layout nvidia; hdr enable on nvidia; game hang; hdr disable on nvidia; layout intel; layout nvidia; hdr enable on nvidia; game second; hdr disable on nvidia; layout intel"

# Explicit HDR mode (500 / 1000) from SDR enables in that mode and disables on exit.
setup intel disabled 500; run nvidia 1000 game
check "1000 mode from SDR enables 1000 and disables on exit" 0 \
    "layout nvidia; hdr 1000 on nvidia; game ; hdr disable on nvidia; layout intel"

# Explicit HDR mode when HDR was already enabled switches mode and restores previous mode on exit.
setup nvidia enabled 500; run nvidia 1000 game
check "1000 mode from enabled 500 restores 500 without disabling HDR" 0 \
    "hdr 1000 on nvidia; game ; hdr 500 on nvidia"

setup nvidia enabled 1000; run nvidia 1000 game
check "already in requested HDR mode changes nothing" 0 "game "

# SIGKILL while in upgraded HDR mode still restores previous HDR mode via systemd watcher.
setup nvidia enabled 500
DBUS_SESSION_BUS_ADDRESS=fake PATH="$TMP/systemd-bin:$TMP/bin:$PATH" \
    bash "$HERE/game-display-session.sh" nvidia 1000 game hang &
pid=$!
wait_for "systemd watcher" test -s "$TMP/unit-game-display-session-restore-${pid}.pid"
wait_for "game pid" test -s "$TMP/game.pid"
watcher_pid=$(cat "$TMP/unit-game-display-session-restore-${pid}.pid")
game_pid=$(cat "$TMP/game.pid")
kill -KILL "$pid" "$game_pid"
RC=0
wait "$pid" 2>/dev/null || RC=$?
waitpid -e "$watcher_pid"
check "SIGKILL restores previous HDR mode via systemd watcher" 137 \
    "hdr 1000 on nvidia; game hang; hdr 500 on nvidia"

setup intel disabled; GDS_RESTORE_RETRY_SECONDS=0 LAYOUT_FAIL_ONCE=intel run nvidia false game
check "transient layout restore failure retries and succeeds" 0 \
    "layout nvidia; game ; layout intel; layout intel"

exit "$FAIL"
