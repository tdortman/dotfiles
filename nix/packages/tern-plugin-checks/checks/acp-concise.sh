#!/usr/bin/env bash
# Checks in a headless Tern that acp-concise draws an ACP chat's tool calls as omp does its
# own: one-line rows without a gap, also while they run, a Bash call's with its command and
# a failed one's with why; that it opens one on a click, leaves a call opened from the Fold work
# summary its output, and draws those of an opened subagent the same way, within the chat.
#
# Usage: acp-concise.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

calls='.sf-main > .sf-tool'
run="${calls}[data-role=\"omp.tool.bash\"][data-id\$=\"run\"]"
broken="${calls}[data-id\$=\"break\"]"
task="${calls}[data-role=\"omp.tool.task\"]"

# rows SELECTOR COUNT: COUNT matches show, each 24 px tall and right below the one before.
rows() {
  boxes "$1" | awk -v want="$2" '$4 != 24 || (NR > 1 && $2 != last + 24) { off = 1 } { last = $2 } END { exit !(NR == want && !off) }'
}

# What the shim tern-agy-acp leaves of a failed call.
export HOME=$work/home
mkdir -p "$HOME/.cache/agy-stars"
echo '{"calls": {}, "runs": {}, "failures": {"break": "make: no \"rule\""}}' >"$HOME/.cache/agy-stars/1-1.json"

start
load_plugins
chat
wait_for "a call that runs is not a one-line row" "$calls.st-running" rows "$calls.st-running" 1
[[ $(shown "$calls.st-running > .sf-tool-head > .sf-tool-time") == 1 ]] || fail "a call that runs does not show its time"
# Leaving the form unanswered ends the agent's turn; the scripted one made seven calls.
ctl key Escape >/dev/null
# Tern lists the last four and the failed one, under a line that counts the ones before.
line='.sf-work-line:not(.sf-work-more) > .sf-work-row'
folded() { [[ $(shown "$line") == 5 && $(shown .sf-work-more) == 1 ]]; }
wait_for "the chat does not list the turn's calls under its Fold work summary" .sf-work-row folded

# Tern clicks the first match itself: a row moves while a call opens above or below it.
ctl click "$line" >/dev/null
opened() { [[ $(shown "$calls.sf-work-open > .sf-tool-body") == "$1" ]]; }
wait_for "a call opened from the Fold work summary shows no output" "$calls" opened 1
ctl click "$line" >/dev/null
wait_for "the opened call does not fold back into the summary" "$calls" opened 0

# Settings > Agents > Chat > Fold work, off: the calls stand in the chat themselves.
ctl prefs search '"Fold work"' >/dev/null
read -r left top width height _ < <(boxes .pf-row)
ctl click $((left + width - 40)) $((top + height / 2)) >/dev/null
ctl prefs close >/dev/null
wait_for "without Fold work the seven calls are not one-line rows" "$calls" rows "$calls" 7

inline() {
  local top height command_top command_height
  read -r _ top _ height _ < <(boxes "$run")
  read -r _ command_top _ command_height _ < <(boxes "$run .sf-lt")
  [[ -n $command_top ]] && ((command_top >= top && command_top + command_height <= top + height))
}
wait_for "the Bash row does not show its command in the row" "$run, $run .sf-lt" inline

# The words "Build it" alone take about 50 px.
[[ $(boxes "$broken > .sf-tool-head .sf-tool-target" | cut -d ' ' -f 3) -gt 100 ]] || fail "the row of the failed call does not say why"
[[ $(shown "$broken > .sf-tool-head > .sf-tool-st") == 1 ]] || fail "the row of the failed call does not have its mark"

ctl click "$broken > .sf-tool-head" >/dev/null
card() { [[ $(shown "$broken > .sf-tool-body") == 1 ]]; }
wait_for "a click on a row does not open its card" "$broken" card
ctl click "$broken > .sf-tool-head" >/dev/null
wait_for "the closed card is not a one-line row again" "$calls" rows "$calls" 7

ctl click "$task > .sf-tool-head" >/dev/null
within() { [[ $(shown "$calls") == 7 ]] && rows "$task .sf-agent-kids > .sf-tool" 1; }
wait_for "an opened subagent does not show its own call as a row, with the chat around it" "$calls" within
ctl click "$task > .sf-tool-head" >/dev/null
wait_for "the closed subagent is not a one-line row again" "$calls" rows "$calls" 7

# A chat whose stars file leaves the cache has its stars sheet emptied.
echo '{"calls": {"stale": [1500, ""]}, "runs": {}, "failures": {}}' >"$HOME/.cache/agy-stars/2-1.json"
sheet_rules() {
  [[ $(ctl css | jq --arg name "plugin:local:acp-concise:stars-2-1" \
    'first(.sheets[] | select(.name == $name) | .rules) // -1') == "$1" ]]
}
wait_for "a chat's stars sheet did not load" "$calls" sheet_rules 1
rm "$HOME/.cache/agy-stars/2-1.json"
wait_for "a closed chat's stars sheet was not cleared" "$calls" sheet_rules 0
