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

# A result Spotlight shortened: its folded line has what that saved, the opened call the line under it, and that
# line the chart while the pointer is on it.
note='[data-role="omp.notice.agent"]'
wait_for "the folded command does not show what Spotlight saved" "main" said $'Find self \xef\x80\x85 ~2.2K'
# found: where the middle of that line is.
found() {
  ctl tree .sf-work-row | jq --raw-output 'first(.. | objects | select((.text? // "" | startswith("Find self")) and .rect?)
    | .rect | "\(.[0] + 20 | round) \(.[1] + .[3] / 2 | round)")'
}
# The rows move while the turn's end settles.
ctl wait 1000 >/dev/null
read -r x y < <(found)
ctl click "$x" "$y" >/dev/null
charts() { [[ $(shown "$note .sf-section-body svg") == "$1" ]]; }
saving() { ctl tree "$note" | jq --exit-status 'any(.. | objects; .text? // "" | contains("spotlight: saved ~2.2K toks"))' >/dev/null; }
wait_for "the opened command does not show what Spotlight saved under it" "$note" saving
ctl hover .sf-editor >/dev/null
wait_for "the chart of the lines shows without the pointer on the line" "$note .sf-section-body" charts 0
ctl hover "$note .sf-head" >/dev/null
wait_for "the pointer on the line does not show the chart of the lines" "$note .sf-section-body" charts 1
read -r x y < <(found)
ctl click "$x" "$y" >/dev/null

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
