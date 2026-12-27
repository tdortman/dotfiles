#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash
# shellcheck shell=bash
# Tests for game-display-session.sh with stateful display-layout and hdr-toggle
# fakes, since the real ones change the monitors.
# Run: nix/modules/nixos/gaming/game-display-session-test.sh
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAIL=0
export STATE="$TMP"
mkdir "$TMP/bin"

cat >"$TMP/bin/display-layout" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == current ]]; then
    [[ -s "$STATE/layout" ]] || exit 1
    exec cat "$STATE/layout"
fi
echo "layout $1" >>"$STATE/calls"
[[ "$1" != "${LAYOUT_FAIL:-}" ]] || exit 1
echo "$1" >"$STATE/layout"
EOF
cat >"$TMP/bin/hdr-toggle" <<'EOF'
#!/usr/bin/env bash
[[ -z "${HDR_FAIL:-}" ]] || { echo "Bailing."; exit 1; }
[[ "$1" != status ]] || exec cat "$STATE/hdr"
echo "hdr $1 on $(cat "$STATE/layout")" >>"$STATE/calls"
echo "${1}d" >"$STATE/hdr"
EOF
cat >"$TMP/bin/game" <<'EOF'
#!/usr/bin/env bash
echo "game $*" >>"$STATE/calls"
trap 'echo "game stopped" >>"$STATE/calls"; exit 9' TERM
[[ "${1:-}" != hang ]] || while :; do sleep 0.05; done
exit "${GAME_EXIT:-0}"
EOF
chmod +x "$TMP/bin/"*

check() { # <name> <rc-want> <calls-want, "; "-separated>
    local calls
    calls=$(paste -sd';' "$TMP/calls" | sed 's/;/; /g')
    if [[ "$RC" == "$2" && "$calls" == "$3" ]]; then
        echo "ok: $1"
    else
        echo "FAIL: $1 (rc=$RC calls='$calls')"
        FAIL=1
    fi
}

setup() { # <layout> <hdr state>
    echo "$1" | sed '/^$/d' >"$TMP/layout"
    echo "$2" >"$TMP/hdr"
    : >"$TMP/calls"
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
until grep -q '^game hang' "$TMP/calls"; do sleep 0.05; done
sleep 0.2
kill -TERM "$pid"
RC=0
wait "$pid" || RC=$?
check "SIGTERM stops the game, then restores" 9 \
    "layout nvidia; hdr enable on nvidia; game hang; game stopped; hdr disable on nvidia; layout intel"

exit "$FAIL"
