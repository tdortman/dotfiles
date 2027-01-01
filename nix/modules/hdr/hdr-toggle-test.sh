#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash jq
# shellcheck shell=bash
# Regression tests for hdr-toggle.sh: HDR must follow the Plasma primary
# output (kscreenctl "primary"), never a hardcoded connector.
# Run: nix/modules/hdr/hdr-toggle-test.sh
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="${HDR_TOGGLE_UNDER_TEST:-$HERE/hdr-toggle.sh}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
CALLS="$TMP/calls"
FAIL=0

mkdir "$TMP/bin"
cat >"$TMP/bin/kscreenctl" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == "list-outputs --json" ]]; then
  [[ "${KSCREEN_J_FAIL:-0}" == "1" ]] && { echo "kscreenctl: backend gone" >&2; exit 1; }
  cat "$KSCREEN_JSON"
  exit 0
fi
echo "$*" >>"$KSCREEN_CALLS"
[[ -n "${KSCREEN_SET_ERR:-}" ]] && echo "$KSCREEN_SET_ERR" >&2
if [[ "${KSCREEN_SET_EXIT:-0}" == "0" && "$2" == "set-hdr-and-wcg" ]]; then
  val="$3"
  tmp=$(jq --arg name "$1" --argjson v "$val" 'map(if .name == $name then .hdr = $v else . end)' "$KSCREEN_JSON")
  printf '%s' "$tmp" >"$KSCREEN_JSON"
fi
exit "${KSCREEN_SET_EXIT:-0}"
EOF
cat >"$TMP/bin/display-layout" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "current" ]]; then
  [[ -s "$LAYOUT_FILE" ]] || exit 1
  exec cat "$LAYOUT_FILE"
fi
echo "display-layout $*" >>"$KSCREEN_CALLS"
printf '%s\n' "$1" >"$LAYOUT_FILE"
EOF
cat >"$TMP/bin/mo32u24-hdr-mode" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "status" ]]; then
  echo "${MONITOR_MODE_STATUS:-500}"
  exit "${MONITOR_MODE_EXIT:-0}"
fi
echo "mo32u24-hdr-mode $*" >>"$KSCREEN_CALLS"
[[ -n "${MONITOR_MODE_ERR:-}" ]] && echo "$MONITOR_MODE_ERR" >&2
if [[ -n "${HOTPLUG_DROP_HDR_OUTPUT:-}" ]]; then
  tmp=$(jq --arg name "$HOTPLUG_DROP_HDR_OUTPUT" 'map(if .name == $name then .hdr = false else . end)' "$KSCREEN_JSON")
  printf '%s' "$tmp" >"$KSCREEN_JSON"
fi
if [[ -n "${HOTPLUG_JUMP_LAYOUT:-}" ]]; then
  printf '%s\n' "$HOTPLUG_JUMP_LAYOUT" >"$LAYOUT_FILE"
fi
exit "${MONITOR_MODE_EXIT:-0}"
EOF
cat >"$TMP/bin/kscreen-doctor" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-o" && -n "${KSCREEN_PEAK_NITS:-}" ]]; then
  cat <<OUT
Output: 1 eDP-1 uuid-edp
	Peak brightness: ${KSCREEN_PEAK_NITS} nits
Output: 2 HDMI-A-1 uuid-hdmi
	Peak brightness: ${KSCREEN_PEAK_NITS} nits
OUT
fi
EOF
chmod +x "$TMP/bin/kscreenctl" "$TMP/bin/kscreen-doctor" "$TMP/bin/display-layout" "$TMP/bin/mo32u24-hdr-mode"
export PATH="$TMP/bin:$PATH"

# configure <defaultOutput> <defaultIcc> [monitorModeOutputs] [monitorDefaultMode] [sdrBrightness]
configure() { export DEFAULT_OUTPUT="$1" DEFAULT_ICC_PROFILE="$2" MONITOR_HDR_MODE_OUTPUTS="${3:-}" MONITOR_HDR_DEFAULT_MODE="${4:-}" HDR_SDR_BRIGHTNESS="${5:-}"; }

fixture() {
  printf '%s' "$1" >"$TMP/snap.json"
  : >"$CALLS"
  : >"$TMP/layout"
  unset KSCREEN_J_FAIL KSCREEN_SET_EXIT KSCREEN_SET_ERR KSCREEN_PEAK_NITS MONITOR_MODE_EXIT MONITOR_MODE_ERR MONITOR_MODE_STATUS HOTPLUG_DROP_HDR_OUTPUT HOTPLUG_JUMP_LAYOUT || true
}

# run <XDG_CURRENT_DESKTOP or - to unset> <args...>
run() {
  local sess="$1"; shift
  : >"$CALLS"
  set +e
  if [[ "$sess" == "-" ]]; then
    OUT=$(env -u XDG_CURRENT_DESKTOP LAYOUT_FILE="$TMP/layout" KSCREEN_JSON="$TMP/snap.json" KSCREEN_CALLS="$CALLS" bash -e -u "$SCRIPT" "$@" 2>&1)
  else
    OUT=$(env -u DESKTOP_SESSION LAYOUT_FILE="$TMP/layout" XDG_CURRENT_DESKTOP="$sess" KSCREEN_JSON="$TMP/snap.json" KSCREEN_CALLS="$CALLS" bash -e -u "$SCRIPT" "$@" 2>&1)
  fi
  RC=$?
  set -e
}

check() { # <name> <rc-want> <out-needle> <calls-needle|!calls-needle|!calls>
  local name="$1" rc="$2" needle="$3" calls="$4" ok=1
  [[ "$RC" == "$rc" ]] || ok=0
  [[ -z "$needle" ]] || grep -Fq "$needle" <<<"$OUT" || ok=0
  case "$calls" in
    "!calls") [[ -s "$CALLS" ]] && ok=0 ;;
    "!"*) grep -Fq "${calls:1}" "$CALLS" && ok=0 ;;
    *) grep -Fq "$calls" "$CALLS" || ok=0 ;;
  esac
  if [[ "$ok" == "1" ]]; then echo "ok: $name"; else echo "FAIL: $name (rc=$RC out='$OUT' calls='$(tr '\n' ';' <"$CALLS")')"; FAIL=1; fi
}

INTEL_PRIMARY='[{"name":"eDP-1","connected":true,"enabled":true,"primary":true,"capabilities":["hdr","wcg"],"hdr":false},{"name":"HDMI-A-1","connected":true,"enabled":true,"primary":false,"capabilities":["hdr","wcg"],"hdr":false}]'
NVIDIA_PRIMARY='[{"name":"eDP-1","connected":true,"enabled":true,"primary":false,"capabilities":["hdr","wcg"],"hdr":false},{"name":"HDMI-A-1","connected":true,"enabled":true,"primary":true,"capabilities":["hdr","wcg"],"hdr":true}]'
NO_PRIMARY='[{"name":"eDP-1","connected":true,"enabled":true,"primary":false,"capabilities":["hdr","wcg"],"hdr":false},{"name":"HDMI-A-1","connected":true,"enabled":false,"primary":true,"capabilities":["hdr","wcg"],"hdr":true}]'
INCAPABLE_PRIMARY='[{"name":"eDP-1","connected":true,"enabled":true,"primary":true,"capabilities":["wcg"],"hdr":false}]'
SECONDARY_HDR_ON='[{"name":"eDP-1","connected":true,"enabled":true,"primary":false,"capabilities":["hdr","wcg"],"hdr":true},{"name":"HDMI-A-1","connected":true,"enabled":true,"primary":true,"capabilities":["hdr","wcg"],"hdr":true}]'

configure "" ""
fixture "$INTEL_PRIMARY"; run KDE enable
check "enable follows Intel primary" 0 "" "eDP-1 set-hdr-and-wcg true"
fixture "$NVIDIA_PRIMARY"; run KDE disable
check "disable follows NVIDIA primary after switch" 0 "" "HDMI-A-1 set-hdr-and-wcg false"
fixture "$NVIDIA_PRIMARY"; run KDE status
check "status reports the primary without changes" 0 "enabled" "!calls"
fixture "$INTEL_PRIMARY"; run KDE enable HDMI-A-1
check "explicit CLI output beats primary" 0 "" "HDMI-A-1 set-hdr-and-wcg true"
fixture "$NO_PRIMARY"; run KDE enable eDP-1
check "explicit output needs no primary" 0 "" "eDP-1 set-hdr-and-wcg true"
fixture "$NO_PRIMARY"; run KDE enable
check "absent or disabled primary fails, no fallback" 1 "" "!calls"
fixture "$INCAPABLE_PRIMARY"; run KDE enable
check "HDR-incapable primary refused" 1 "" "!calls"
fixture "$INTEL_PRIMARY"; run KDE enable NOPE-1
check "unknown output refused" 1 "" "!calls"
fixture "$INTEL_PRIMARY"; KSCREEN_J_FAIL=1 run KDE enable
check "kscreenctl list failure surfaces" 1 "kscreenctl" "!calls"
fixture "$INTEL_PRIMARY"; KSCREEN_SET_EXIT=3 KSCREEN_SET_ERR="kscreenctl: backend exploded" run KDE enable
check "set failure propagates with stderr" 3 "backend exploded" "eDP-1 set-hdr-and-wcg true"
fixture "$NVIDIA_PRIMARY"; run KDE disable HDMI-A-1 /custom.icc
check "explicit ICC honored" 0 "" "HDMI-A-1 set-icc-profile /custom.icc"
fixture "$NVIDIA_PRIMARY"; KSCREEN_SET_EXIT=3 run KDE disable HDMI-A-1 /custom.icc
check "failed HDR disable skips ICC" 3 "" "!set-icc-profile"
run - help
check "help works outside desktop" 0 "Usage:" "!calls"
fixture "$INTEL_PRIMARY"; run GNOME enable
check "non-plasma session refused" 1 "" "!calls"
fixture "$INTEL_PRIMARY"; run KDEX:GNOME enable
check "KDE prefix is not KDE" 1 "" "!calls"
fixture "$INTEL_PRIMARY"; run X-Generic:KDE enable
check "KDE anywhere in desktop list accepted" 0 "" "eDP-1 set-hdr-and-wcg true"

configure "" "/def.icc"
fixture "$NVIDIA_PRIMARY"; run KDE disable
check "default ICC applies to resolved default" 0 "" "HDMI-A-1 set-icc-profile /def.icc"
fixture "$SECONDARY_HDR_ON"; run KDE disable HDMI-A-1
check "explicit CLI matching primary gets default ICC" 0 "" "HDMI-A-1 set-icc-profile /def.icc"
fixture "$SECONDARY_HDR_ON"; run KDE disable eDP-1
check "default ICC kept off explicit output" 0 "" "!set-icc-profile"

configure "eDP-1" "/def.icc"
fixture "$SECONDARY_HDR_ON"; run KDE disable eDP-1
check "explicit CLI matching config default gets default ICC" 0 "" "eDP-1 set-icc-profile /def.icc"

configure "HDMI-A-1" ""
fixture "$INTEL_PRIMARY"; run KDE enable
check "explicit config default honored" 0 "" "HDMI-A-1 set-hdr-and-wcg true"

configure "" "" ""
fixture "$INTEL_PRIMARY"; run KDE 500
check "500 refused when monitorMode unconfigured" 1 "not configured" "!calls"

configure "" "" "eDP-1,HDMI-A-1"
fixture "$INTEL_PRIMARY"; run KDE 500
check "500 enables HDR first then switches monitor" 0 "" "eDP-1 set-hdr-and-wcg true"
check "500 calls mo32u24-hdr-mode" 0 "" "mo32u24-hdr-mode 500 eDP-1"
fixture "$NVIDIA_PRIMARY"; run KDE 1000
check "1000 skips kscreenctl when HDR already enabled" 0 "" "!set-hdr-and-wcg"
check "1000 calls mo32u24-hdr-mode 1000" 0 "" "mo32u24-hdr-mode 1000 HDMI-A-1"
fixture "$INTEL_PRIMARY"; KSCREEN_SET_EXIT=3 run KDE 1000
check "failed HDR enable skips monitor switch" 3 "" "!mo32u24-hdr-mode"
fixture "$NVIDIA_PRIMARY"; MONITOR_MODE_EXIT=1 MONITOR_MODE_ERR="mo32u24-hdr-mode: failed" run KDE 1000
check "monitor switch failure propagates" 1 "mo32u24-hdr-mode: failed" "mo32u24-hdr-mode 1000 HDMI-A-1"

configure "" "" "HDMI-A-1"
fixture "$INTEL_PRIMARY"; run KDE 500
check "500 refused on non-matching output" 1 "not configured for output 'eDP-1'" "!calls"

configure "" "" "eDP-1,HDMI-A-1" "500"
fixture "$INTEL_PRIMARY"; run KDE enable
check "enable enforces default 500 on configured output" 0 "" "mo32u24-hdr-mode 500 eDP-1"
fixture "$INTEL_PRIMARY"; run KDE toggle
check "toggle on enforces default 500" 0 "" "mo32u24-hdr-mode 500 eDP-1"
fixture "$NVIDIA_PRIMARY"; run KDE toggle
check "toggle off skips monitor mode helper" 0 "" "!mo32u24-hdr-mode"
fixture "$NVIDIA_PRIMARY"; MONITOR_MODE_STATUS=1000 run KDE mode
check "mode reports current monitor HDR mode" 0 "1000" "!calls"

# KWin EDID hotplug reconciliation: layout jump and hdr=false reload both get repaired.
configure "" "" "eDP-1,HDMI-A-1" "500"
fixture "$NVIDIA_PRIMARY"
printf 'nvidia\n' >"$TMP/layout"
HOTPLUG_JUMP_LAYOUT=intel HOTPLUG_DROP_HDR_OUTPUT=HDMI-A-1 run KDE 1000
check "reconciles layout after EDID hotplug jump" 0 "" "display-layout nvidia"
check "re-enables HDR if new EDID UUID loaded hdr=false" 0 "" "HDMI-A-1 set-hdr-and-wcg true"

# Stale KWin EDID peak brightness on NVIDIA HDMI gets overridden to match active mode.
fixture "$NVIDIA_PRIMARY"; KSCREEN_PEAK_NITS=519 run KDE 1000
check "stale 519 nits peak in 1000 mode applies 1037 override" 0 "" "HDMI-A-1 set-max-peak-brightness-override 1037"
fixture "$NVIDIA_PRIMARY"; KSCREEN_PEAK_NITS=1037 run KDE 1000
check "matching 1037 nits EDID leaves override cleared" 0 "" "!set-max-peak-brightness-override 1037"
fixture "$NVIDIA_PRIMARY"; KSCREEN_PEAK_NITS=1037 run KDE 500
check "stale 1037 nits peak in 500 mode applies 519 override" 0 "" "HDMI-A-1 set-max-peak-brightness-override 519"
check "unset HDR_SDR_BRIGHTNESS skips set-sdr-brightness" 0 "" "!set-sdr-brightness"

# Configured HDR_SDR_BRIGHTNESS applies on both enable and EDID mode switches.
configure "" "" "eDP-1,HDMI-A-1" "500" "203"
fixture "$INTEL_PRIMARY"; run KDE enable
check "enable applies configured SDR brightness" 0 "" "eDP-1 set-sdr-brightness 203"
fixture "$NVIDIA_PRIMARY"; run KDE 1000
check "mode switch applies configured SDR brightness" 0 "" "HDMI-A-1 set-sdr-brightness 203"


exit "$FAIL"
