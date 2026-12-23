#!/usr/bin/env bash
# Checks in a headless Tern that close-browsers' command closes the docked and floating
# browser blocks of the tab in front, and leaves its shell and the other tab alone.
#
# Usage: close-browsers.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

# holds TABS CARDS: the tabs hold TABS docked blocks each, in order, and CARDS cards float.
holds() {
  [[ $(ctl state | jq --raw-output '[.tabs[].panes] | join(" ")') == "$1" ]] &&
    [[ $(shown .tn-pane.pip) == "$2" ]]
}

start
load_plugins
ctl ready >/dev/null
ctl browser open about:blank >/dev/null
ctl plugins run new_tab >/dev/null
ctl ready >/dev/null
# In the Nix sandbox Tern never answers `focus` beside a new browser block, so the floating
# one opens first, over the shell.
ctl pip new br >/dev/null
ctl browser open about:blank >/dev/null
wait_for "the tab in front does not hold a shell, a docked browser and a floating one" .tn-pane holds "2 2" 1
ctl plugins run plugin.close-browsers.close >/dev/null
wait_for "Browser: Close all in this tab does not leave just the shell and the other tab" .tn-pane holds "2 1" 0
