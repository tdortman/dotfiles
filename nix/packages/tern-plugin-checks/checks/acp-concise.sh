#!/usr/bin/env bash
# Checks in a headless Tern that acp-concise draws an ACP chat's completed tool calls as
# one-line rows, a Bash call's with its command, leaves a call opened from the Fold work
# summary its output, and lets an opened subagent take the chat over and give it back.
#
# Usage: acp-concise.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

calls='.sf-main > .sf-tool'
bash="${calls}[data-role=\"omp.tool.bash\"]"
task="${calls}[data-role=\"omp.tool.task\"]"

# rows SELECTOR COUNT: COUNT matches show, none taller than a line of text with its padding.
rows() {
  boxes "$1" | awk -v want="$2" '$4 > 30 { tall = 1 } END { exit !(NR == want && !tall) }'
}

start
load_plugins
chat
# Leaving the form unanswered ends the agent's turn; the scripted one made five calls.
ctl key Escape >/dev/null
folded() { [[ $(shown .sf-work-row) == 5 ]]; }
wait_for "the chat does not list the turn's five calls under its Fold work summary" .sf-work-row folded

# Tern clicks the first match itself: a row moves while a call opens above or below it.
ctl click .sf-work-row >/dev/null
opened() { [[ $(shown "$calls.sf-work-open > .sf-tool-body") == "$1" ]]; }
wait_for "a call opened from the Fold work summary shows no output" "$calls" opened 1
ctl click .sf-work-row >/dev/null
wait_for "the opened call does not fold back into the summary" "$calls" opened 0

# Settings > Agents > Chat > Fold work, off: the calls stand in the chat themselves.
ctl prefs search '"Fold work"' >/dev/null
read -r left top width height _ < <(boxes .pf-row)
ctl click $((left + width - 40)) $((top + height / 2)) >/dev/null
ctl prefs close >/dev/null
wait_for "without Fold work the five completed calls are not one-line rows" "$calls" rows "$calls" 5

inline() {
  local top height command_top command_height
  read -r _ top _ height _ < <(boxes "$bash")
  read -r _ command_top _ command_height _ < <(boxes "$bash .sf-lt")
  [[ -n $command_top ]] && ((command_top >= top && command_top + command_height <= top + height))
}
wait_for "the Bash row does not show its command in the row" "$bash, $bash .sf-lt" inline

ctl click "$task > .sf-tool-head" >/dev/null
alone() { [[ $(shown '.sf-main > *') == 1 ]] && rows "$task .sf-agent-kids > .sf-tool" 1; }
wait_for "an opened subagent does not take the chat over with its own call as a row" '.sf-main > *' alone
ctl click "$task > .sf-tool-head" >/dev/null
wait_for "closing the subagent does not bring the chat's calls back" "$calls" rows "$calls" 5
