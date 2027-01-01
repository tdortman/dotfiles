#!/usr/bin/env bash

# DEFAULT_OUTPUT, DEFAULT_ICC_PROFILE, MONITOR_HDR_MODE_OUTPUTS, and
# MONITOR_HDR_DEFAULT_MODE come from runtimeEnv in default.nix; empty means unset.

TOGGLE="${1:-toggle}"
EXPLICIT_OUTPUT="${2:-}"
EXPLICIT_ICC_PROFILE="${3:-}"

show_usage() {
    cat <<EOF
Usage:
$(basename "$0") [enable|disable|toggle|500|1000|mode|status|help] [output] [ICC profile]

KDE Plasma desktop HDR toggler. Utilises kscreenctl.
'status' prints whether HDR is 'enabled' or 'disabled' and changes nothing.
'mode' prints the configured monitor's HDR mode (e.g. '500', '1000', 'sdr').
'500' and '1000' enable HDR if off and switch a configured monitor to
500-nit (True Black 500) or Peak 1000 mode.
To be used with launch wrapper scripts or command lines such as Steam or Lutris.

Steam:
'$(basename "$0") enable; %command%; $(basename "$0") disable'

Lutris:
Pre-launch script: '$(basename "$0") enable'
Post-exit script: '$(basename "$0") disable'

If [output] is omitted, the configured default output is used, or the
current primary output when no default is configured.
See 'kscreenctl list-outputs' to list available outputs.
To disable this script globally, run: 'export DISABLE_HDR_TOGGLING=true'.
EOF
}

# Help must work without a desktop session.
case "$TOGGLE" in
help | h | -h | --help)
    show_usage
    exit 0
    ;;
esac

# This is KDE Plasma 6 only for now. XDG_CURRENT_DESKTOP is a colon-separated
# list; unlike DESKTOP_SESSION it reaches terminals started outside the session (e.g. tern).
if [[ ":${XDG_CURRENT_DESKTOP:-}:" != *:KDE:* ]] || [[ "${DISABLE_HDR_TOGGLING:-false}" == "true" ]]; then
    echo "Plasma desktop not active or DISABLE_HDR_TOGGLING has been set to true. Bailing."
    exit 1
fi

# Single kscreenctl snapshot for primary resolution and HDR state.
# Pinned schema (kscreen 6.8.0 kscreenctl list-outputs --json): a top-level
# array where "primary" marks the Plasma primary and "capabilities" lists
# "hdr" on HDR-capable outputs.
if ! KSCREEN_SNAPSHOT=$(kscreenctl list-outputs --json); then
    echo "hdr-toggle: kscreenctl list-outputs failed, cannot read output state." >&2
    exit 1
fi

PRIMARY_OUTPUT=$(jq -r '[.[] | select(.connected == true and .enabled == true and .primary == true) | .name] | first // empty' <<<"$KSCREEN_SNAPSHOT")

if [[ -n "$EXPLICIT_OUTPUT" ]]; then
    OUTPUT="$EXPLICIT_OUTPUT"
elif [[ -n "$DEFAULT_OUTPUT" ]]; then
    OUTPUT="$DEFAULT_OUTPUT"
elif [[ -n "$PRIMARY_OUTPUT" ]]; then
    OUTPUT="$PRIMARY_OUTPUT"
else
    echo "hdr-toggle: no enabled, connected primary output found; pass an output explicitly." >&2
    exit 1
fi

RESOLVED_DEFAULT="${DEFAULT_OUTPUT:-$PRIMARY_OUTPUT}"

MATCHED_STATES=$(jq -r --arg name "$OUTPUT" '.[] | select(.name == $name) | if any(.capabilities[]?; . == "hdr") then (if .hdr then "enabled" else "disabled" end) else "incapable" end' <<<"$KSCREEN_SNAPSHOT")
OUTPUT_HDR_STATE="${MATCHED_STATES%%$'\n'*}"

if [[ -z "$OUTPUT_HDR_STATE" ]]; then
    echo "hdr-toggle: output '$OUTPUT' not found. See 'kscreenctl list-outputs' for available outputs." >&2
    exit 1
fi

if [[ "$OUTPUT_HDR_STATE" == "incapable" ]]; then
    echo "Output $OUTPUT reports HDR is incapable or not supported. Quitting..." >&2
    exit 1
fi

# The default ICC profile applies only to the resolved default output and
# only when set; an explicit profile always wins. Empty means skip ICC.
ICC_PROFILE=""
if [[ -n "$EXPLICIT_ICC_PROFILE" ]]; then
    ICC_PROFILE="$EXPLICIT_ICC_PROFILE"
elif [[ -n "$DEFAULT_ICC_PROFILE" && -n "$RESOLVED_DEFAULT" && "$OUTPUT" == "$RESOLVED_DEFAULT" ]]; then
    ICC_PROFILE="$DEFAULT_ICC_PROFILE"
fi

hdr_disable() {
    echo "$OUTPUT: Toggling HDR off"
    kscreenctl "$OUTPUT" set-hdr-and-wcg false
    # kscreenctl runs one command per call, so the SDR profile is a second apply.
    if [[ -n "$ICC_PROFILE" ]]; then
        kscreenctl "$OUTPUT" set-icc-profile "$ICC_PROFILE"
    fi
}

apply_sdr_brightness() {
    if [[ -n "${HDR_SDR_BRIGHTNESS:-}" ]]; then
        kscreenctl "$OUTPUT" set-sdr-brightness "$HDR_SDR_BRIGHTNESS"
    fi
}

hdr_enable() {
    echo "$OUTPUT: Toggling HDR on"
    kscreenctl "$OUTPUT" set-hdr-and-wcg true
    apply_sdr_brightness
}

output_supports_monitor_mode() {
    [[ -n "${MONITOR_HDR_MODE_OUTPUTS:-}" && ",${MONITOR_HDR_MODE_OUTPUTS}," == *",${OUTPUT},"* ]]
}

read_kwin_peak_nits() {
    command -v kscreen-doctor >/dev/null 2>&1 || return 1
    kscreen-doctor -o 2>/dev/null \
        | sed 's/\x1b\[[0-9;]*m//g' \
        | awk -v out="$OUTPUT" '
            /^Output:/ { active = ($3 == out) }
            active && /Peak brightness:/ {
                for (i = 1; i <= NF; i++) {
                    if ($i == "brightness:" && (i + 1) <= NF) {
                        print $(i + 1)
                        exit
                    }
                }
            }
        '
}

sync_kwin_peak_brightness() {
    local mode="$1"
    local want_nits cur_nits
    case "$mode" in
    500) want_nits=519 ;;
    1000) want_nits=1037 ;;
    *) return 0 ;;
    esac

    # Clear any prior override first so we see KWin's actual EDID-derived peak.
    kscreenctl "$OUTPUT" set-max-peak-brightness-override none >/dev/null 2>&1 || true

    cur_nits=$(read_kwin_peak_nits || true)
    [[ "$cur_nits" =~ ^[0-9]+$ ]] || return 0

    if { [[ "$mode" == 1000 ]] && ((cur_nits < 800)); } \
        || { [[ "$mode" == 500 ]] && ((cur_nits > 700)); }; then
        # NVIDIA DRM can update sysfs EDID without emitting a hotplug uevent to KWin;
        # override KWin's peak luminance so gamescope/ColorPipeline see the active mode.
        echo "$OUTPUT: KWin still reports ${cur_nits} nits; overriding peak brightness to ${want_nits} nits"
        kscreenctl "$OUTPUT" set-max-peak-brightness-override "$want_nits"
    fi
}

reconcile_after_edid_hotplug() {
    local prev_layout="$1"
    local mode="$2"
    # Switching 500 <-> 1000 changes the MO32U24's EDID hash, so KWin can
    # jump to a different saved layout or reload hdr=false for the new EDID UUID.
    if [[ -n "$prev_layout" ]] && command -v display-layout >/dev/null 2>&1; then
        local cur_layout attempt
        cur_layout=$(display-layout current 2>/dev/null || true)
        if [[ "$cur_layout" != "$prev_layout" ]]; then
            echo "$OUTPUT: Restoring layout '$prev_layout' after monitor EDID switch"
            # Retry briefly: the monitor's DDC bus can still be settling right after hotplug.
            for attempt in 1 2 3; do
                if display-layout "$prev_layout"; then
                    break
                fi
                if [[ "$attempt" == 3 ]]; then
                    return 1
                fi
                sleep "${HDR_RECONCILE_RETRY_SECONDS:-1.5}"
            done
        fi
    fi

    local post_snap post_hdr
    if post_snap=$(kscreenctl list-outputs --json); then
        post_hdr=$(jq -r --arg name "$OUTPUT" '.[] | select(.name == $name) | if .hdr then "enabled" else "disabled" end' <<<"$post_snap")
        post_hdr="${post_hdr%%$'\n'*}"
        if [[ "$post_hdr" != "enabled" ]]; then
            echo "$OUTPUT: Re-enabling HDR after monitor EDID switch"
            kscreenctl "$OUTPUT" set-hdr-and-wcg true
        fi
    fi

    sync_kwin_peak_brightness "$mode"
    apply_sdr_brightness
}

hdr_set_mode() {
    local mode="$1"
    local prev_layout=""
    local just_enabled=0
    if ! output_supports_monitor_mode; then
        echo "hdr-toggle: HDR mode '$mode' is not configured for output '$OUTPUT'." >&2
        exit 1
    fi
    if command -v display-layout >/dev/null 2>&1; then
        prev_layout=$(display-layout current 2>/dev/null || true)
    fi
    if [[ "$OUTPUT_HDR_STATE" == "disabled" ]]; then
        hdr_enable
        just_enabled=1
    fi
    echo "$OUTPUT: Setting monitor HDR mode to $mode"
    HDR_JUST_ENABLED="$just_enabled" mo32u24-hdr-mode "$mode" "$OUTPUT"
    reconcile_after_edid_hotplug "$prev_layout" "$mode"
}

hdr_enable_default() {
    if output_supports_monitor_mode && [[ -n "${MONITOR_HDR_DEFAULT_MODE:-}" ]]; then
        hdr_set_mode "$MONITOR_HDR_DEFAULT_MODE"
    elif [[ "$OUTPUT_HDR_STATE" == "disabled" ]]; then
        hdr_enable
    else
        echo "$OUTPUT: HDR is already enabled."
    fi
}

case "$TOGGLE" in
toggle)
    case "$OUTPUT_HDR_STATE" in
    enabled)
        hdr_disable
        ;;
    disabled)
        hdr_enable_default
        ;;
    *)
        echo "OUTPUT_HDR_STATE: '$OUTPUT_HDR_STATE' - Unexpected value. Bailing..."
        exit 2
        ;;
    esac
    ;;
enable)
    hdr_enable_default
    ;;
disable)
    if [[ "$OUTPUT_HDR_STATE" == "enabled" ]]; then
        hdr_disable
    else
        echo "$OUTPUT: HDR is already disabled."
    fi
    ;;
500)
    hdr_set_mode 500
    ;;
1000)
    hdr_set_mode 1000
    ;;
mode)
    if ! output_supports_monitor_mode; then
        echo "hdr-toggle: HDR mode is not configured for output '$OUTPUT'." >&2
        exit 1
    fi
    mo32u24-hdr-mode status
    ;;
status)
    echo "$OUTPUT_HDR_STATE"
    ;;
*)
    printf "Unknown command: %s\n\n" "$TOGGLE"
    show_usage
    exit 2
    ;;
esac

exit 0
