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
if said "Move the parser" || said "exit_plan_mode"; then
  fail "the worker's steps or the handover show in the chat"
fi

# Results Spotlight shortened, of two calls at once: the folded line of each ends in a star, their header has one for
# their sum, and an opened call has the line under it, with the chart while the pointer is on it.
# row SUMMARY: the box of the folded line of the call.
row() {
  ctl tree .sf-work-row | jq --raw-output --arg text "$1" \
    'first(.. | objects | select((.text? // "" | startswith($text)) and .rect?) | .rect) | map(round) | join(" ")'
}
# inks PICTURE LEFT TOP WIDTH HEIGHT: the colours in that box of a screenshot, which is twice the size, the most
# frequent first.
inks() {
  magick "$1" -crop "$(($4 * 2))x$(($5 * 2))+$(($2 * 2))+$(($3 * 2))" +repage -format %c histogram:info:- |
    sort --numeric-sort --reverse | grep --only-matching --extended-regexp '#[0-9A-F]{6}'
}
# ends SUMMARY: the colours at the end of the line of the call; one that ends in nothing has a single one.
ends() {
  local left top width height
  read -r left top width height < <(row "$1")
  inks "$(ctl shot "$name" | jq --raw-output .png)" $((left + width - 60)) "$top" 60 "$height"
}
starred() { [[ $(ends "$1" | wc --lines) -gt 1 ]]; }
# The rows move while the turn's end settles.
ctl wait 1000 >/dev/null
wait_for "the folded lines do not have the stars of what Spotlight saved" ".sf-work-row" starred "Find self"
starred "Find other" || fail "only one of two calls at once has a star"
if starred "Review it"; then
  fail "a call Spotlight saved nothing on has a star"
fi
ink=$(ends "Find self" | sed --quiet 2p)
sums=0 picture=$(ctl shot "$name" | jq --raw-output .png)
while read -r left top width height _; do
  if ((top > 0)) && inks "$picture" "$left" "$top" "$width" "$height" | grep --quiet "$ink"; then
    sums=$((sums + 1))
  fi
done < <(boxes ".sf-work-head > .sf-work-label")
[[ $sums == 1 ]] || fail "$sums headers have the star of what a run saved, and not the one of the two calls"

# press SUMMARY: a click on the line of the call.
press() {
  local left top height
  read -r left top _ height < <(row "$1")
  ctl click $((left + 20)) $((top + height / 2)) >/dev/null
}
note='.sf-tool .sf-tool[data-role="omp.tool.skill"]'
charts() { [[ $(shown "$note > .sf-tool-body svg") == "$1" ]]; }
saving() { [[ $(ctl tree "$note" | jq --raw-output '[.nodes[].text | capture("saved (?<it>~[0-9.]+K)").it] | join(" ")') == "$1" ]]; }
press "Find self"
wait_for "the opened call does not have what Spotlight saved on it, or has that of the other" "$note" saving "~2.2K"
press "Find self"
wait_for "the line of the closed call stays" "$note" saving ""
press "Find other"
wait_for "the call that ended first does not have what Spotlight saved on it" "$note" saving "~1.1K"
ctl hover .sf-editor >/dev/null
wait_for "the chart of the lines shows without the pointer on the line" "$note" charts 0
ctl hover "$note" >/dev/null
wait_for "the pointer on the line does not show the chart of the lines" "$note" charts 1
press "Find other"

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
