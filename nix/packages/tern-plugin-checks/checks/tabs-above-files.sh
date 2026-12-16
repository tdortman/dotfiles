#!/usr/bin/env bash
# Checks in a headless Tern that tabs-above-files starts the Tiles layout's top tabs above
# the open Files pane instead of to its right.
#
# Usage: tabs-above-files.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

start
load_plugins
ctl layout tiles >/dev/null
ctl files show >/dev/null
ctl files wait >/dev/null

read -r pane_left _ pane_width _ < <(boxes nav.ft)
read -r tab_left _ < <(boxes '#tabbar .tt')
if ((pane_width < 100)); then
  fail "the Files pane is $pane_width px wide, want it open"
fi
if ((tab_left >= pane_left + pane_width)); then
  fail "the first tab starts at $tab_left px, right of the Files pane, which ends at $((pane_left + pane_width)) px"
fi
