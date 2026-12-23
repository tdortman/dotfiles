#!/usr/bin/env bash
# Checks in a headless Tern that home/dot_local/bin/tern-agy-acp shows what Antigravity
# keeps off the wire about its subagents: the model each runs on, that a killed one has
# stopped, what a call that lists or kills them did, and the ones a session had before this
# chat; and that a click on the id a reply names a subagent by opens that subagent, which
# takes the acp-concise plugin. Also that a result agy-spotlight shortened says so, and that
# the worker an Orchestrator hands its plan to in the same chat shows as a subagent too.
#
# Usage: agy-subagents.sh TERN PLUGINS SHIM
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

# Tern gives a pane a home of its own; the shim and the agent must share the one the agent
# writes its conversations to. The shim finds its Python on PATH, which a Tern without a
# login shell to ask does not pass on.
jq --null-input --arg bash "$SHELL" --arg shim "$3" --arg python "$(command -v python3)" \
  --arg agent "$here/fake-agy.py" --arg home "$work/home" --arg path "$PATH" \
  '{agents: {custom: [{id: "agy-shim", name: "Agy", command: $bash, args: [$shim, $python, $agent], env: {HOME: $home, PATH: $path}}]}}' \
  >"$TERN_CONFIG_DIR/settings.json"

# said TEXT: Tern draws TEXT as the whole text of something.
said() {
  ctl tree | jq --exit-status --arg text "$1" 'any(.. | objects; .text? == $text)' >/dev/null
}

# click TEXT: a click in the middle of what Tern draws as TEXT.
click() {
  local left top
  read -r left top < <(ctl tree | jq --raw-output --arg text "$1" \
    'first(.. | objects | select(.text? == $text) | .rect) | "\(.[0] + .[2] / 2) \(.[1] + .[3] / 2)"')
  ctl click "$left" "$top" >/dev/null
}

# The plugin acp-concise reads what the shim leaves in the home folder.
export HOME=$work/home

start
load_plugins
ctl ready >/dev/null
ctl run "\"$tern acp agy-shim --prompt go\"" >/dev/null

wait_for "the turn did not end" "main" said "Killed the Sleeper."

# The worker has its model, its report and its own steps; the chat keeps those of the planner.
wait_for "the worker does not show its model and level" "main" said "Gemini Nova (XHigh)"
wait_for "the worker does not show what it reported" "main" said "Moved. **All tests pass.**"
said "Review it" || fail "the planner's own step is not in the chat"
if said "Move the parser" || said "Seek self" || said "exit_plan_mode"; then
  fail "the worker's steps or the handover show in the chat"
fi

# Results Spotlight shortened, of two calls at once: the folded line of each ends in omp's star, their header has one
# for their sum, and the pointer on the star of a call shows the chart of its lines.
# top TEXT: where the folded line of the call starts.
top() {
  ctl tree .sf-work-row | jq --raw-output --arg text "$1" \
    'first(.. | objects | select((.text? // "" | startswith($text)) and .rect?) | .rect[1] | round)'
}
# starred SUMMARY: the box of the star on the line of the call.
starred() {
  local line
  line=$(top "$1")
  boxes ".sf-work-row > .sf-work-spot" | awk -v top="$line" 'top != "" && $2 >= top && $2 < top + 26' | grep .
}
# charted: a screenshot has the drawing of the fake chart, in the red of omp's theme.
charted() {
  magick "$(ctl shot "$name" | jq --raw-output .png)" -format %c histogram:info:- | grep --quiet "#F43E5C"
}
# breakdown SUMMARY: the chart shows with the pointer on the star, and not with it on the rest of the line.
breakdown() {
  local left top width height
  read -r left top width height _ < <(starred "$1")
  ctl move $((left - 200)) $((top + height / 2)) >/dev/null
  ctl wait 500 >/dev/null
  if charted; then
    fail "the chart of $1 shows without the pointer on its star"
  fi
  ctl move $((left + width / 2)) $((top + height / 2)) >/dev/null
  ctl wait 500 >/dev/null
  charted || fail "the pointer on the star of $1 does not show the chart"
}
# The rows move while the turn's end settles.
ctl wait 1000 >/dev/null
wait_for "the folded lines do not have the stars of what Spotlight saved" ".sf-work-row > .sf-work-spot" starred "Find self" >/dev/null
starred "Find other" >/dev/null || fail "only one of two calls at once has a star"
if starred "Review it" >/dev/null; then
  fail "a call Spotlight saved nothing on has a star"
fi
[[ $(shown ".sf-work-head > .sf-work-spot") == 1 ]] || fail "not just the header of the two calls has a star"
saved=$(jq --compact-output '[(.calls | map_values(.[0])), .runs]' "$HOME"/.cache/agy-stars/*.json)
[[ $saved == '[{"call_21":1100,"call_20":2200,"call_31":1100,"call_30":2200},{"call_20":3300,"call_30":3300}]' ]] ||
  fail "the savings are not those of the calls: $saved"
breakdown "Find self"
said "spotlight: failed, results stay whole" || fail "the chat does not say that Spotlight failed"

wait_for "the Sleeper does not show the model it runs on" "main" said "Gemini Carbon (Medium)"
wait_for "the killed Sleeper does not read as stopped" ".sf-tray-word" said "stopped"
wait_for "the call that killed the Sleeper is not a Stop task card" "main" said "Stop task"

# The session came with a Watcher that still runs, which the reply names, and an Old
# subagent that was killed before this chat. Tern draws an id nothing links as a commit.
linked() {
  ctl tree | jq --exit-status 'any(.. | objects;
    .tag? == "a" and .text? == "9a0d51c7" and (.class? // "" | contains("md-commit") | not))' >/dev/null
}
wait_for "the reply does not link the Watcher, which the session started before this chat" "a" linked
if said "Old"; then
  fail "a subagent killed before this chat is shown"
fi

# The list is the body of its card, which opens on a click.
click "List agents"
listed() {
  ctl tree | jq --exit-status 'any(.. | objects | select(.tag? == "tr");
    [.. | objects | .text?] | index("Sleeper") != null and index("running") != null)' >/dev/null
}
wait_for "the call that listed the subagents does not list the running Sleeper" "td" listed

# The reply names the Sleeper by the first eight digits of its id.
click 5c1eeb3d
wait_for "a click on the id of the Sleeper in the reply does not open what the Sleeper did" "main" said "sleep 600"

# The transcript of the worker folds its calls as the chat does.
read -r left top < <(ctl tree | jq --raw-output 'first(.. | objects | select(.class? // "" | contains("sf-tray")) | ..
  | objects | select(.text? == "Worker") | .rect) | "\(.[0] + 5) \(.[1] + 5)"')
ctl click "$left" "$top" >/dev/null
wait_for "the folded lines of the worker do not have stars" ".sf-work-row > .sf-work-spot" starred "Seek self" >/dev/null
starred "Seek other" >/dev/null || fail "only one of two calls at once of the worker has a star"
said "Todo" || fail "the steps of the worker are not a checklist"
if said "update_steps" || said "Skill"; then
  fail "the worker has a call in its raw form"
fi
breakdown "Seek self"
