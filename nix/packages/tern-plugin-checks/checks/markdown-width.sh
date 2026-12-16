#!/usr/bin/env bash
# Checks in a headless Tern that markdown-width's commands widen the rendered Markdown
# view's column from Tern's own width and put it back.
#
# Usage: markdown-width.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

printf '# Wide\n\nA paragraph.\n' >"$folder/wide.md"

# wide WIDTH: the column is WIDTH px wide.
wide() {
  local width
  read -r _ _ width _ < <(boxes .mde-col)
  [[ $width == "$1" ]]
}

start
load_plugins
ctl file open "$folder/wide.md" tab >/dev/null
ctl file mode rendered >/dev/null
# 832 px is the plugin's BASE and 128 px its STEP.
wait_for "the rendered Markdown column is not the 832 px the plugin widens from" .mde-col wide 832
ctl plugins run plugin.markdown-width.wider >/dev/null
wait_for "Markdown: Wider column does not make the column 960 px wide" .mde-col wide 960
ctl plugins run plugin.markdown-width.reset >/dev/null
wait_for "Markdown: Default column width does not put the column back at 832 px" .mde-col wide 832
