#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash git jq nix python3
# shellcheck shell=bash
# Behavioral tests for generalized full display-layouts.
# Layouts carry full output lists (priority 1 = primary flag, others 2..N in
# list order); auto row bottom-aligned, explicit position overrides. All
# listed outputs are required: a disconnected output fails before mutation.
# Cycle compares whole managed state with login fallback; managed-absent
# disabled when present, unmanaged untouched.
# DDC stays disabled here (hardware-verified separately). The real script runs
# with the config the module generates, with kscreen-doctor faked on PATH and
# /sys replaced by a fixture tree, so there is no host GPU dependence.
# NIXPKGS overrides the nixpkgs of the flake.
# Run: nix/modules/display-layout/display-layout-test.sh
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
NIXPKGS="${NIXPKGS:-$(nix eval --impure --raw --expr "(builtins.getFlake \"git+file://$(git -C "$HERE" rev-parse --show-toplevel)\").inputs.nixpkgs.outPath")}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
CALLS="$TMP/calls"
COUNT="$TMP/count"
FAIL=0

# mk_frag <file> <display-layout-config-nix>: minimal system evaluating only
# the package's config file, so invalid configs fail at package evaluation.
mk_frag() {
  cat >"$1" <<EOF
(import $NIXPKGS/nixos/lib/eval-config.nix {
  system = "x86_64-linux";
  modules = [
    $HERE/default.nix
    { custom.display-layout = {
$2
    }; }
  ];
}).config.system.build.displayLayout.configFile.text
EOF
}

# eval_frag <frag>: print the generated config. Evaluation only, so that it works
# in a build sandbox, which has no Nix store to write to.
eval_frag() {
  HOME="$TMP" nix --extra-experimental-features nix-command --store dummy:// eval --impure --raw -f "$1"
}

MAIN_CFG='
      enable = true;
      loginLayout = "desk";
      ddc.enable = false;
      layouts = [
        {
          name = "desk";
          outputs = [
            { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; }
            { gpu = "0000:00:0a.0"; output = "DP-2"; }
          ];
          disabledOutputs = [ "DP-4" ];
        }
        {
          name = "desk-alt";
          outputs = [
            { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; }
            { gpu = "0000:00:0a.0"; output = "DP-3"; }
          ];
          disabledOutputs = [ "DP-4" ];
        }
        {
          name = "stage";
          outputs = [
            { gpu = "0000:00:0b.0"; output = "HDMI-A-5"; }
            { gpu = "0000:00:0a.0"; output = "DP-2"; primary = true; }
            { gpu = "0000:00:0a.0"; output = "DP-3"; }
          ];
          disabledOutputs = [ "DP-4" ];
        }
      ];
'

PINNED_CFG='
      enable = true;
      loginLayout = "pinned";
      ddc.enable = false;
      layouts = [
        {
          name = "pinned";
          outputs = [
            { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; position = { x = 0; y = 10; }; }
            { gpu = "0000:00:0a.0"; output = "DP-2"; position = { x = 200; y = 30; }; }
          ];
          disabledOutputs = [ ];
        }
      ];
'
SCALED_CFG='
      enable = true;
      loginLayout = "lo";
      ddc.enable = false;
      layouts = [
        {
          name = "lo";
          outputs = [
            { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; scale = 1; }
            { gpu = "0000:00:0a.0"; output = "DP-2"; }
          ];
          disabledOutputs = [ ];
        }
        {
          name = "hi";
          outputs = [
            { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; scale = 2; }
            { gpu = "0000:00:0a.0"; output = "DP-2"; }
          ];
          disabledOutputs = [ ];
        }
      ];
'

SOLO_CFG='
      enable = true;
      loginLayout = "s1";
      ddc.enable = false;
      layouts = [
        {
          name = "s1";
          outputs = [
            { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; scale = 1; }
          ];
          disabledOutputs = [ ];
        }
        {
          name = "s2";
          outputs = [
            { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; scale = 2; }
          ];
          disabledOutputs = [ ];
        }
      ];
'

mk_frag "$TMP/main.nix" "$MAIN_CFG"
mk_frag "$TMP/pinned.nix" "$PINNED_CFG"
mk_frag "$TMP/scaled.nix" "$SCALED_CFG"
mk_frag "$TMP/solo.nix" "$SOLO_CFG"

for config in main pinned scaled solo; do
  eval_frag "$TMP/$config.nix" >"$TMP/$config.json"
done

setup_fakes() {
  mkdir -p "$TMP/bin"
  cat >"$TMP/bin/kscreen-doctor" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-j" ]]; then
  c=$(cat "$KSCREEN_COUNT" 2>/dev/null || echo 0)
  if [[ "$c" == "0" ]]; then cat "$KSCREEN_PRE"; else cat "$KSCREEN_POST"; fi
  echo $((c + 1)) >"$KSCREEN_COUNT"
  exit 0
fi
echo "kscreen-doctor $*" >>"$KSCREEN_CALLS"
exit "${KSCREEN_SET_EXIT:-0}"
EOF
  cat >"$TMP/bin/ddcutil" <<'EOF'
#!/usr/bin/env bash
echo "ddcutil $*" >>"$KSCREEN_CALLS"
if [[ "$*" == *"getvcp ae"* && -n "${DDC_VCP_AE_SEQ:-}" && -f "$DDC_VCP_AE_SEQ" ]]; then
  idx=$(cat "$DDC_VCP_AE_IDX" 2>/dev/null || echo 0)
  total=$(wc -l <"$DDC_VCP_AE_SEQ")
  line_no=$((idx + 1))
  if ((line_no > total)); then line_no="$total"; fi
  echo $((idx + 1)) >"$DDC_VCP_AE_IDX"
  line=$(sed -n "${line_no}p" "$DDC_VCP_AE_SEQ")
  rc="${line%% *}"
  body="${line#* }"
  [[ "$body" != "$line" ]] && printf '%s\n' "$body"
  exit "$rc"
fi
exit "${DDC_EXIT:-0}"
EOF
  chmod +x "$TMP/bin/"*
  FAKESYS="$TMP/fakesys"
  rm -rf "$FAKESYS"
  mkdir -p "$FAKESYS/bus/pci/devices/0000:00:0a.0/drm/card0/card0-DP-1" \
    "$FAKESYS/bus/pci/devices/0000:00:0a.0/drm/card0/card0-DP-2" \
    "$FAKESYS/bus/pci/devices/0000:00:0a.0/drm/card0/card0-DP-3" \
    "$FAKESYS/bus/pci/devices/0000:00:0b.0/drm/card1/card1-HDMI-A-5" \
    "$FAKESYS/i2c-8"
  ln -s "$FAKESYS/i2c-8" "$FAKESYS/bus/pci/devices/0000:00:0a.0/drm/card0/card0-DP-1/ddc"
  sed "s|/sys/bus|$FAKESYS/bus|g" "$HERE/display-layout.py" >"$TMP/display-layout.py"
}

# fixture <pre-json> <post-json>: reset boundary state
fixture() {
  printf '%s' "$1" >"$TMP/pre.json"
  printf '%s' "$2" >"$TMP/post.json"
  echo 0 >"$COUNT"
  echo 0 >"$TMP/vcp_idx"
  : >"$CALLS"
  rm -f "$TMP/vcp_seq"
  unset KSCREEN_SET_EXIT DDC_EXIT || true
}

# ddc_ae_seq <lines...>: script sequential "<rc> <stdout>" replies for getvcp ae
ddc_ae_seq() {
  printf '%s\n' "$@" >"$TMP/vcp_seq"
  echo 0 >"$TMP/vcp_idx"
}

# run <args...>: run display-layout with ACTIVE_CONFIG and the fakes
run() {
  : >"$CALLS"
  echo 0 >"$COUNT"
  echo 0 >"$TMP/vcp_idx"
  set +e
  OUT=$(PATH="$TMP/bin:$PATH" DISPLAY_LAYOUT_DELAY_SCALE=0 DDC_VCP_AE_SEQ="$TMP/vcp_seq" DDC_VCP_AE_IDX="$TMP/vcp_idx" KSCREEN_PRE="$TMP/pre.json" KSCREEN_POST="$TMP/post.json" KSCREEN_COUNT="$COUNT" KSCREEN_CALLS="$CALLS" python3 "$TMP/display-layout.py" "$ACTIVE_CONFIG" "$@" 2>&1)
  RC=$?
  set -e
}

check() { # <name> <rc-want> <out-needle|!empty> <calls-needle|!calls-needle|!calls>
  local name="$1" rc="$2" needle="$3" calls="$4" ok=1
  [[ "$RC" == "$rc" ]] || ok=0
  if [[ "$needle" == "!empty" ]]; then [[ -n "$OUT" ]] || ok=0
  elif [[ -n "$needle" ]]; then grep -Fq "$needle" <<<"$OUT" || ok=0; fi
  case "$calls" in
    "!calls") [[ -s "$CALLS" ]] && ok=0 ;;
    "!"*) grep -Fq "${calls:1}" "$CALLS" && ok=0 ;;
    *) grep -Fq "$calls" "$CALLS" || ok=0 ;;
  esac
  if [[ "$ok" == "1" ]]; then echo "ok: $name"; else echo "FAIL: $name (rc=$RC out='$OUT' calls='$(tr '\n' ';' <"$CALLS")')"; FAIL=1; fi
}

expect_fail() { # <name> <frag>: package evaluation must reject config
  local name="$1" frag="$2" rc=0 err=""
  set +e
  err=$(eval_frag "$frag" 2>&1 >/dev/null)
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]] && grep -Fq "display-layout" <<<"$err"; then echo "ok: $name";
  else echo "FAIL: $name (rc=$rc err='$(head -c 300 <<<"$err")')"; FAIL=1; fi
}

mk_out() { # <name> <connected> <enabled> <priority> <posx> <posy> <w> <h> [scale]
  local scale="${9:-1}"
  printf '{"name":"%s","connected":%s,"enabled":%s,"priority":%s,"pos":{"x":%s,"y":%s},"size":{"width":%s,"height":%s},"scale":%s,"currentModeId":1,"modes":[{"id":1,"size":{"width":%s,"height":%s}}]}' "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$scale" "$7" "$8"
}

snap() { printf '{"outputs":[%s]}' "$1"; }

# Sizes: DP-1 100x100, DP-2 100x200 tall, DP-3 100x50 short, HDMI 120x80.
# Desk: DP-1(0,100,p1)+DP-2(100,0,p2) maxH200.
DP1_DESK=$(mk_out DP-1 true true 1 0 100 100 100)
DP2_DESK=$(mk_out DP-2 true true 2 100 0 100 200)
DP3_DIS=$(mk_out DP-3 true false 0 0 0 100 50)
HDMI_DIS=$(mk_out HDMI-A-5 true false 0 0 0 120 80)
SPARE_DIS=$(mk_out DP-4 false false 0 0 0 100 100)
UNMANAGED=$(mk_out DP-9 true true 4 500 0 100 100)
PRE_DESK=$(snap "$DP1_DESK,$DP2_DESK,$DP3_DIS,$HDMI_DIS,$SPARE_DIS,$UNMANAGED")

# Desk-alt: DP-1(0,0,p1)+DP-3(100,50,p2) maxH100.
DP1_ALT=$(mk_out DP-1 true true 1 0 0 100 100)
DP2_DIS=$(mk_out DP-2 true false 0 0 0 100 200)
DP3_ALT=$(mk_out DP-3 true true 2 100 50 100 50)
PRE_ALT=$(snap "$DP1_ALT,$DP2_DIS,$DP3_ALT,$HDMI_DIS,$SPARE_DIS,$UNMANAGED")

# Stage 3-monitor middle primary: HDMI(0,120,p2)+DP-2(120,0,p1)+DP-3(220,150,p3) maxH200.
HDMI_STAGE=$(mk_out HDMI-A-5 true true 2 0 120 120 80)
DP2_STAGE=$(mk_out DP-2 true true 1 120 0 100 200)
DP3_STAGE=$(mk_out DP-3 true true 3 220 150 100 50)
DP1_DIS=$(mk_out DP-1 true false 0 0 0 100 100)
PRE_STAGE=$(snap "$DP1_DIS,$DP2_STAGE,$DP3_STAGE,$HDMI_STAGE,$SPARE_DIS,$UNMANAGED")
# Stage HDMI-missing postcondition: HDMI gone, DP-2(0,0,p1)+DP-3(100,150,p2) maxH200.
HDMI_MISSING=$(mk_out HDMI-A-5 false false 0 0 0 120 80)
DP2_NOHDMI=$(mk_out DP-2 true true 1 0 0 100 200)
DP3_NOHDMI=$(mk_out DP-3 true true 2 100 150 100 50)
PRE_STAGE_NOHDMI=$(snap "$DP1_DIS,$DP2_NOHDMI,$DP3_NOHDMI,$HDMI_MISSING,$SPARE_DIS,$UNMANAGED")

# Unknown: DP-1 primary but DP-2+DP-3 both enabled matches no layout.
DP3_EXTRA=$(mk_out DP-3 true true 3 200 0 100 50)
PRE_UNKNOWN=$(snap "$DP1_DESK,$DP2_DESK,$DP3_EXTRA,$HDMI_DIS,$SPARE_DIS,$UNMANAGED")

# Non-primary missing: stage with DP-3 disconnected.
DP3_REQMISS=$(mk_out DP-3 false false 0 0 0 100 50)
PRE_STAGE_REQMISS=$(snap "$DP1_DIS,$DP2_STAGE,$DP3_REQMISS,$HDMI_STAGE,$SPARE_DIS,$UNMANAGED")

# Pinned explicit: DP-1(0,10,p1)+DP-2(200,30,p2).
DP1_PIN=$(mk_out DP-1 true true 1 0 10 100 100)
DP2_PIN=$(mk_out DP-2 true true 2 200 30 100 200)
PRE_PINNED_POST=$(snap "$DP1_PIN,$DP2_PIN,$DP3_DIS,$HDMI_DIS,$SPARE_DIS,$UNMANAGED")
# Scaled hi: DP-1 at scale 2 is logically 50x50, so the row bottom-aligns at
# maxH 200 as DP-1(0,150,p1,s2)+DP-2(50,0,p2,s1). Lo matches desk geometry.
DP1_HI=$(mk_out DP-1 true true 1 0 150 100 100 2)
DP2_HI=$(mk_out DP-2 true true 2 50 0 100 200)
PRE_HI=$(snap "$DP1_HI,$DP2_HI,$DP3_DIS,$HDMI_DIS,$SPARE_DIS,$UNMANAGED")
# Compositor ignored the scale change: hi positions but DP-1 still at scale 1.
DP1_HI_IGNORED=$(mk_out DP-1 true true 1 0 150 100 100)
PRE_HI_IGNORED=$(snap "$DP1_HI_IGNORED,$DP2_HI,$DP3_DIS,$HDMI_DIS,$SPARE_DIS,$UNMANAGED")
# Solo single-output layouts differ only in scale: geometry is (0,0,p1) either way.
DP1_S2=$(mk_out DP-1 true true 1 0 0 100 100 2)
PRE_S1=$(snap "$DP1_ALT,$DP2_DIS,$DP3_DIS,$HDMI_DIS,$SPARE_DIS,$UNMANAGED")
PRE_S2=$(snap "$DP1_S2,$DP2_DIS,$DP3_DIS,$HDMI_DIS,$SPARE_DIS,$UNMANAGED")

setup_fakes

ACTIVE_CONFIG="$TMP/main.json"
fixture "$PRE_DESK" "$PRE_STAGE"; run stage
check "3-monitor auto bottom alignment applies" 0 "" "output.HDMI-A-5.enable"
check "3-monitor leftmost position" 0 "" "output.HDMI-A-5.position.0,120"
check "3-monitor leftmost priority 2" 0 "" "output.HDMI-A-5.priority.2"
check "3-monitor middle primary position" 0 "" "output.DP-2.position.120,0"
check "3-monitor middle primary priority 1" 0 "" "output.DP-2.priority.1"
check "3-monitor third position" 0 "" "output.DP-3.position.220,150"
check "3-monitor third priority" 0 "" "output.DP-3.priority.3"
check "3-monitor disables managed absent" 0 "" "output.DP-1.disable"
check "3-monitor disables configured output" 0 "" "output.DP-4.disable"
check "3-monitor leaves unmanaged untouched" 0 "" "!DP-9"
check "unscaled layout sends no scale args" 0 "" "!scale."

fixture "$PRE_DESK" "$PRE_ALT"; run
check "same-primary cycle desk to desk-alt" 0 "" "output.DP-3.enable"
check "same-primary disables other secondary" 0 "" "output.DP-2.disable"
check "same-primary alt position" 0 "" "output.DP-3.position.100,50"
check "same-primary alt priority" 0 "" "output.DP-3.priority.2"

fixture "$PRE_ALT" "$PRE_STAGE"; run cycle
check "cycle desk-alt to stage" 0 "" "output.HDMI-A-5.enable"

fixture "$PRE_STAGE" "$PRE_DESK"; run cycle
check "3 profile wrap stage to desk" 0 "" "output.DP-1.enable"
check "wrap disables stage primary" 0 "" "!output.HDMI-A-5.enable"
check "wrap disables stage primary via disable" 0 "" "output.HDMI-A-5.disable"

fixture "$PRE_UNKNOWN" "$PRE_DESK"; run
check "unknown whole state falls back to login" 0 "" "output.DP-1.enable"
check "fallback disables extra managed" 0 "" "output.DP-3.disable"
fixture "$PRE_UNKNOWN" "$PRE_UNKNOWN"; run current
check "current fails on unknown state without changes" 1 "matches no configured layout" "!output."
fixture "$PRE_ALT" "$PRE_ALT"; run current
check "current names the live layout without changes" 0 "desk-alt" "!output."

fixture "$PRE_STAGE_REQMISS" "$PRE_STAGE_REQMISS"; run stage
check "non-primary disconnected fails before mutation" 1 "!empty" "!calls"
fixture "$PRE_STAGE" "$PRE_STAGE_NOHDMI"; run stage
check "required output disappearing mid-apply rejected" 1 "!empty" "output.HDMI-A-5.enable"

mv "$FAKESYS/bus/pci/devices/0000:00:0a.0/drm/card0/card0-DP-1" "$FAKESYS/bus/pci/devices/0000:00:0a.0/drm/card0/card0-DP-1.hidden"
fixture "$PRE_DESK" "$PRE_ALT"; run desk-alt
check "wrong gpu refused before mutation" 1 "!empty" "!calls"
mv "$FAKESYS/bus/pci/devices/0000:00:0a.0/drm/card0/card0-DP-1.hidden" "$FAKESYS/bus/pci/devices/0000:00:0a.0/drm/card0/card0-DP-1"

fixture "$PRE_DESK" "$PRE_DESK"; run desk-alt
check "compositor rejection fails visibly" 1 "!empty" "output.DP-3.enable"

ACTIVE_CONFIG="$TMP/pinned.json"
fixture "$PRE_DESK" "$PRE_PINNED_POST"; run pinned
check "explicit position overrides auto" 0 "" "output.DP-1.position.0,10"
check "explicit second position verbatim" 0 "" "output.DP-2.position.200,30"
check "explicit priorities kept" 0 "" "output.DP-1.priority.1"
check "explicit second priority" 0 "" "output.DP-2.priority.2"
check "explicit leaves unmanaged untouched" 0 "" "!DP-9"

ACTIVE_CONFIG="$TMP/scaled.json"
# Lo matches desk geometry; hi halves DP-1 to logical 50x50.
fixture "$PRE_DESK" "$PRE_HI"; run hi
check "target scale applied in same transaction" 0 "" "output.DP-1.scale.2"
check "scaled primary bottom-aligns on target height" 0 "" "output.DP-1.position.0,150"
check "follower x accumulates scaled width" 0 "" "output.DP-2.position.50,0"

check "unscaled follower sends no scale arg" 0 "" "!output.DP-2.scale."
fixture "$PRE_DESK" "$PRE_HI_IGNORED"; run hi
check "ignored scale change fails postcondition" 1 "!empty" "output.DP-1.scale.2"
fixture "$PRE_HI" "$PRE_DESK"; run cycle
check "cycle wraps scaled hi to lo" 0 "" "output.DP-1.position.0,100"
check "cycle restores layout scale" 0 "" "output.DP-1.scale.1"

ACTIVE_CONFIG="$TMP/solo.json"
fixture "$PRE_S2" "$PRE_S1"; run cycle
check "cycle distinguishes scale-only layouts" 0 "" "output.DP-1.scale.1"

mk_frag "$TMP/bad-dup-conn.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; } { gpu = "0000:00:0a.0"; output = "DP-1"; } ]; }
      ];
'
expect_fail "duplicate connector within layout rejected" "$TMP/bad-dup-conn.nix"
mk_frag "$TMP/bad-no-primary.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-1"; } { gpu = "0000:00:0a.0"; output = "DP-2"; } ]; }
      ];
'
expect_fail "primary not set rejected" "$TMP/bad-no-primary.nix"
mk_frag "$TMP/bad-multi-primary.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; } { gpu = "0000:00:0a.0"; output = "DP-2"; primary = true; } ]; }
      ];
'
expect_fail "multiple primaries rejected" "$TMP/bad-multi-primary.nix"
mk_frag "$TMP/bad-collision.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; } ]; disabledOutputs = [ "DP-1" ]; }
      ];
'
expect_fail "enable-disable collision rejected" "$TMP/bad-collision.nix"
mk_frag "$TMP/bad-conn.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "BAD OUTPUT!"; primary = true; } ]; }
      ];
'
expect_fail "malformed connector rejected at package build" "$TMP/bad-conn.nix"
mk_frag "$TMP/bad-gpu.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "nope"; output = "DP-1"; primary = true; } ]; }
      ];
'
expect_fail "malformed gpu rejected at package build" "$TMP/bad-gpu.nix"
mk_frag "$TMP/dup-name.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; } ]; }
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-2"; primary = true; } ]; }
      ];
'
expect_fail "duplicate layout names rejected" "$TMP/dup-name.nix"
mk_frag "$TMP/bad-login.nix" '
      enable = true;
      loginLayout = "ghost";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; } ]; }
      ];
'
expect_fail "missing login layout rejected at package build" "$TMP/bad-login.nix"
mk_frag "$TMP/bad-negpos.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; position = { x = -10; y = 0; }; } ]; }
      ];
'
expect_fail "negative position rejected at package build" "$TMP/bad-negpos.nix"
mk_frag "$TMP/bad-scale.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; scale = 0; } ]; }
      ];
'
expect_fail "non-positive scale rejected at package build" "$TMP/bad-scale.nix"
mk_frag "$TMP/old-globals.nix" '
      enable = true;
      loginLayout = "intel";
      secondaryOutput = "DP-2";
      disabledOutputs = [ "DP-4" ];
      ddc.enable = false;
      ddc.controlLayout = "intel";
      layouts = [
        { name = "intel"; gpu = "0000:00:0a.0"; output = "DP-1"; }
        { name = "nvidia"; gpu = "0000:00:0b.0"; output = "HDMI-A-5"; }
      ];
'
expect_fail "old globals removed" "$TMP/old-globals.nix"

# Mode enforcement: matches closest refresh rate within 1 Hz, detects 60 Hz drift, rejects missing/malformed mode.
mk_frag "$TMP/mode.nix" '
      enable = true;
      loginLayout = "fast";
      ddc.enable = false;
      layouts = [
        {
          name = "fast";
          outputs = [
            { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; mode = "3840x2160@240"; }
            { gpu = "0000:00:0a.0"; output = "DP-2"; mode = "2560x1440@240"; }
          ];
          disabledOutputs = [ ];
        }
      ];
'
eval_frag "$TMP/mode.nix" >"$TMP/mode.json"
ACTIVE_CONFIG="$TMP/mode.json"
DP1_60='{"name":"DP-1","connected":true,"enabled":true,"priority":1,"pos":{"x":0,"y":0},"size":{"width":3840,"height":2160},"scale":1,"currentModeId":"1","modes":[{"id":"1","size":{"width":3840,"height":2160},"refreshRate":60.0},{"id":"2","size":{"width":3840,"height":2160},"refreshRate":240.0}]}'
DP1_240='{"name":"DP-1","connected":true,"enabled":true,"priority":1,"pos":{"x":0,"y":0},"size":{"width":3840,"height":2160},"scale":1,"currentModeId":"2","modes":[{"id":"1","size":{"width":3840,"height":2160},"refreshRate":60.0},{"id":"2","size":{"width":3840,"height":2160},"refreshRate":240.0}]}'
DP2_240='{"name":"DP-2","connected":true,"enabled":true,"priority":2,"pos":{"x":3840,"y":720},"size":{"width":2560,"height":1440},"scale":1,"currentModeId":"10","modes":[{"id":"9","size":{"width":2560,"height":1440},"refreshRate":144.0},{"id":"10","size":{"width":2560,"height":1440},"refreshRate":239.96}]}'
DP1_NO240='{"name":"DP-1","connected":true,"enabled":true,"priority":1,"pos":{"x":0,"y":0},"size":{"width":3840,"height":2160},"scale":1,"currentModeId":"1","modes":[{"id":"1","size":{"width":3840,"height":2160},"refreshRate":60.0}]}'

fixture "$(snap "$DP1_60,$DP2_240")" "$(snap "$DP1_60,$DP2_240")"
run current
check "current rejects layout drifted to 60 Hz" 1 "matches no configured layout" "!calls"

fixture "$(snap "$DP1_60,$DP2_240")" "$(snap "$DP1_240,$DP2_240")"
run fast
check "mode enforced to 240 Hz (matching 240.0 and 239.96)" 0 "" "output.DP-1.mode.2"
check "secondary mode enforced to 239.96 Hz" 0 "" "output.DP-2.mode.10"

fixture "$(snap "$DP1_240,$DP2_240")" "$(snap "$DP1_240,$DP2_240")"
run current
check "current matches once modes are at 240 Hz" 0 "fast" "!calls"

fixture "$(snap "$DP1_NO240,$DP2_240")" "$(snap "$DP1_NO240,$DP2_240")"
run fast
check "missing requested mode fails before mutation" 1 "3840x2160@240" "!calls"

mk_frag "$TMP/bad-mode.nix" '
      enable = true;
      loginLayout = "a";
      ddc.enable = false;
      layouts = [
        { name = "a"; outputs = [ { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; mode = "4k"; } ]; }
      ];
'
expect_fail "malformed mode rejected at package build" "$TMP/bad-mode.nix"

# DDC signal-lock verification and automatic Out-of-Range mode-bounce recovery.
mk_frag "$TMP/ddc-lock.nix" '
      enable = true;
      loginLayout = "intel";
      ddc.enable = true;
      layouts = [
        {
          name = "intel";
          outputs = [
            { gpu = "0000:00:0a.0"; output = "DP-1"; primary = true; mode = "3840x2160@240"; input = 15; }
            { gpu = "0000:00:0a.0"; output = "DP-2"; mode = "2560x1440@240"; }
          ];
          disabledOutputs = [ ];
        }
        {
          name = "nvidia";
          outputs = [
            {
              gpu = "0000:00:0b.0";
              output = "HDMI-A-5";
              primary = true;
              mode = "3840x2160@240";
              input = 17;
              ddcControl = { gpu = "0000:00:0a.0"; output = "DP-1"; };
            }
            { gpu = "0000:00:0a.0"; output = "DP-2"; mode = "2560x1440@240"; }
          ];
          disabledOutputs = [ ];
        }
      ];
'
eval_frag "$TMP/ddc-lock.nix" >"$TMP/ddc-lock.json"
ACTIVE_CONFIG="$TMP/ddc-lock.json"
DP1_DIS_240='{"name":"DP-1","connected":true,"enabled":false,"priority":0,"pos":{"x":0,"y":0},"size":{"width":3840,"height":2160},"scale":1,"currentModeId":"2","preferredModes":["1"],"modes":[{"id":"1","size":{"width":3840,"height":2160},"refreshRate":60.0},{"id":"2","size":{"width":3840,"height":2160},"refreshRate":240.0},{"id":"3","size":{"width":3840,"height":2160},"refreshRate":120.0}]}'
DP1_ON_240='{"name":"DP-1","connected":true,"enabled":true,"priority":1,"pos":{"x":0,"y":0},"size":{"width":3840,"height":2160},"scale":1,"currentModeId":"2","preferredModes":["1"],"modes":[{"id":"1","size":{"width":3840,"height":2160},"refreshRate":60.0},{"id":"2","size":{"width":3840,"height":2160},"refreshRate":240.0},{"id":"3","size":{"width":3840,"height":2160},"refreshRate":120.0}]}'
HDMI_ON_240='{"name":"HDMI-A-5","connected":true,"enabled":true,"priority":1,"pos":{"x":0,"y":0},"size":{"width":3840,"height":2160},"scale":1,"currentModeId":"88","preferredModes":["87"],"modes":[{"id":"87","size":{"width":3840,"height":2160},"refreshRate":60.0},{"id":"88","size":{"width":3840,"height":2160},"refreshRate":240.0}]}'
HDMI_DIS_240='{"name":"HDMI-A-5","connected":true,"enabled":false,"priority":0,"pos":{"x":0,"y":0},"size":{"width":3840,"height":2160},"scale":1,"currentModeId":"88","preferredModes":["87"],"modes":[{"id":"87","size":{"width":3840,"height":2160},"refreshRate":60.0},{"id":"88","size":{"width":3840,"height":2160},"refreshRate":240.0}]}'

# Healthy switch locks cleanly on VCP 0xae without bouncing.
fixture "$(snap "$DP1_DIS_240,$HDMI_ON_240,$DP2_240")" "$(snap "$DP1_ON_240,$HDMI_DIS_240,$DP2_240")"
ddc_ae_seq "0 VCP AE C 24050 65535"
run intel
check "healthy DDC switch locks without bounce" 0 "" "ddcutil --bus 8 --terse getvcp ae"
check "healthy DDC switch does not bounce to 60 Hz" 0 "" "!output.DP-1.mode.1"

# Slow input switch settles on a later poll without bouncing.
fixture "$(snap "$DP1_DIS_240,$HDMI_ON_240,$DP2_240")" "$(snap "$DP1_ON_240,$HDMI_DIS_240,$DP2_240")"
ddc_ae_seq "1 DDC communication failed" "0 VCP AE C 50 65535" "0 VCP AE C 24050 65535"
run intel
check "monitor settling on later poll skips bounce" 0 "" "!output.DP-1.mode.1"

# Out-of-Range (0.50 Hz) after nvidia -> intel switch recovers via preferred 60 Hz -> 240 Hz bounce.
fixture "$(snap "$DP1_DIS_240,$HDMI_ON_240,$DP2_240")" "$(snap "$DP1_ON_240,$HDMI_DIS_240,$DP2_240")"
ddc_ae_seq \
  "0 VCP AE C 50 65535" \
  "0 VCP AE C 50 65535" \
  "0 VCP AE C 50 65535" \
  "0 VCP AE C 6050 65535" \
  "0 VCP AE C 24050 65535"
run intel
check "out-of-range switch logs recovery bounce" 0 "bouncing via mode 1" "kscreen-doctor output.DP-1.mode.1"
check "out-of-range switch restores 240 Hz after bounce" 0 "" "kscreen-doctor output.DP-1.mode.2"

# Re-running the active layout while stuck in Out-of-Range also recovers via mode bounce.
fixture "$(snap "$DP1_ON_240,$HDMI_DIS_240,$DP2_240")" "$(snap "$DP1_ON_240,$HDMI_DIS_240,$DP2_240")"
ddc_ae_seq \
  "0 VCP AE C 50 65535" \
  "0 VCP AE C 50 65535" \
  "0 VCP AE C 50 65535" \
  "0 VCP AE C 6050 65535" \
  "0 VCP AE C 24050 65535"
run intel
check "already-active stuck output recovers on re-apply" 0 "bouncing via mode 1" "kscreen-doctor output.DP-1.mode.1"

# MCCS 0xffff (655.35 Hz) sentinel is also treated as out-of-range and recovered.
fixture "$(snap "$DP1_DIS_240,$HDMI_ON_240,$DP2_240")" "$(snap "$DP1_ON_240,$HDMI_DIS_240,$DP2_240")"
ddc_ae_seq \
  "0 VCP AE C 65535 65535" \
  "0 VCP AE C 65535 65535" \
  "0 VCP AE C 65535 65535" \
  "0 VCP AE C 6050 65535" \
  "0 VCP AE C 24050 65535"
run intel
check "MCCS 0xffff out-of-range sentinel triggers bounce" 0 "bouncing via mode 1" "kscreen-doctor output.DP-1.mode.1"

# Persistent unlock after exhausting bounce attempts fails visibly.
fixture "$(snap "$DP1_DIS_240,$HDMI_ON_240,$DP2_240")" "$(snap "$DP1_ON_240,$HDMI_DIS_240,$DP2_240")"
ddc_ae_seq "0 VCP AE C 50 65535"
run intel
check "persistent out-of-range fails visibly after bounces" 1 "failed to lock at 240.0 Hz" "kscreen-doctor output.DP-1.mode.1"

# Monitor without VCP 0xae support skips verification cleanly.
fixture "$(snap "$DP1_DIS_240,$HDMI_ON_240,$DP2_240")" "$(snap "$DP1_ON_240,$HDMI_DIS_240,$DP2_240")"
ddc_ae_seq "1 VCP AE ERR"
run intel
check "unsupported VCP 0xae skips bounce cleanly" 0 "" "!output.DP-1.mode.1"

# Unreadable DDC bus warns without failing or bouncing.
fixture "$(snap "$DP1_DIS_240,$HDMI_ON_240,$DP2_240")" "$(snap "$DP1_ON_240,$HDMI_DIS_240,$DP2_240")"
ddc_ae_seq "1 DDC communication failed for monitor on bus /dev/i2c-8"
run intel
check "unreadable DDC warns without bouncing" 0 "could not verify signal lock" "!output.DP-1.mode.1"

exit "$FAIL"
