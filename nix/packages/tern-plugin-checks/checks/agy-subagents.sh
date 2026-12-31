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
# writes its conversations to.
jq --null-input --arg shim "$3" --arg python "$(command -v python3)" \
  --arg agent "$here/fake-agy.py" --arg home "$work/home" \
  '{agents: {custom: [
    {id: "agy-shim", name: "Agy", command: $python, args: ["-u", $shim, $python, $agent], env: {HOME: $home}},
    {id: "agy-resumed", name: "Agy", command: $python, args: ["-u", $shim, $python, $agent], env: {HOME: "\($home)-resumed"}}
  ]}}' \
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
ctl size 1280 1100 >/dev/null
ctl run "\"$tern acp agy-shim --prompt go\"" >/dev/null

wait_for "the turn did not end" "main" said "Killed the Sleeper."

# worker STATE: the card of the worker above the composer says so.
worker() { ctl tree .sf-tray | jq --exit-status --arg text "Worker$1" 'any(.nodes[]; .text | contains($text))' >/dev/null; }
wait_for "the worker is not at work while a command it left in the background runs" ".sf-tray" worker "running"
wait_for "the worker is not done once its last command ended" ".sf-tray" worker "done"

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
  wait_for "the pointer on the star of $1 does not show the chart" ".sf-work-row > .sf-work-spot" charted
}
# The rows move while the turn's end settles.
ctl wait 1000 >/dev/null
wait_for "the folded lines do not have the stars of what Spotlight saved" ".sf-work-row > .sf-work-spot" starred "Find self" >/dev/null
starred "Find other" >/dev/null || fail "only one of two calls at once has a star"
if starred "Review it" >/dev/null; then
  fail "a call Spotlight saved nothing on has a star"
fi
[[ $(shown ".sf-work-head > .sf-work-spot") == 1 ]] || fail "not just the header of the two calls has a star"
saved=$(jq --compact-output '[.calls[][0]], [.runs[]]' "$HOME"/.cache/agy-stars/*.json | tr '\n' ' ')
[[ $saved == '[1100,2200,1100,2200,900] [3300,4200] ' ]] || fail "the savings are not those of the calls: $saved"
failures=$(jq --compact-output .failures "$HOME"/.cache/agy-stars/*.json)
[[ $failures == '{"call_41":"no rule"}' ]] || fail "the failed calls do not say why: $failures"
# As in omp, the line of the worker says what it is for, and a subagent that is done what it took.
ctl tree .sf-work-row | jq --exit-status 'any(.nodes[]; .text | contains("Port the parser"))' >/dev/null ||
  fail "the line of the worker does not say what its plan is about"
breakdown "Find self"
ctl tree | jq --exit-status 'any(.. | objects; .class? == "sf-t-warning" and .text? == "spotlight: failed, results stay whole")' >/dev/null ||
  fail "the chat does not show a warning notice that Spotlight failed"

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

# The reply names the Sleeper by the first eight digits of its id. The list above opened
# without a scroll, which can leave the reply under the cards of the subagents.
ctl move 640 300 >/dev/null
ctl wheel 0 5000 >/dev/null
ctl wait 500 >/dev/null
click 5c1eeb3d
wait_for "a click on the id of the Sleeper in the reply does not open what the Sleeper did" "main" said "sleep 600"

# The transcript of the worker folds its calls as the chat does.
# tray NAME: a click on the chat or subagent of that name above the composer.
tray() {
  local left top
  read -r left top < <(ctl tree | jq --raw-output --arg name "$1" 'first(.. | objects
    | select(.class? // "" | contains("sf-tray")) | .. | objects | select(.text? == $name) | .rect) | "\(.[0] + 5) \(.[1] + 5)"')
  ctl click "$left" "$top" >/dev/null
}
tray "Main"
wait_for "the chat does not come back" "main" said "Reporter"
click "Reporter"
wait_for "the opened subagent does not show the tokens it took" "main" said "2K"
tray "Worker"
wait_for "the folded lines of the worker do not have stars" ".sf-work-row > .sf-work-spot" starred "Seek self" >/dev/null
starred "Seek other" >/dev/null || fail "only one of two calls at once of the worker has a star"
said "Todo" || fail "the steps of the worker are not a checklist"
if said "update_steps" || said "Skill"; then
  fail "the worker has a call in its raw form"
fi
breakdown "Seek self"

# Once finished work folds to its header, its steps leave the page, and the header keeps its star.
ctl prefs agents >/dev/null
ctl wait 500 >/dev/null
read -r top height < <(ctl tree .pf-row | jq --raw-output \
  'first(.. | objects | select((.text? // "" | startswith("Fold finished work")) and .rect?) | .rect) | "\(.[1] | round) \(.[3] | round)"')
read -r left top _ < <(boxes .pf-sw | awk -v top="$top" -v height="$height" '$2 >= top && $2 < top + height')
ctl click $((left + 5)) $((top + 5)) >/dev/null
ctl prefs close >/dev/null
# sums HEADERS: the headers in view are that many, and one of them has a star.
sums() { [[ $(shown .sf-work-head) == "$1" && $(shown ".sf-work-head > .sf-work-spot") == 1 ]]; }
folded() { ! starred "Seek self" >/dev/null; }
wait_for "finished work does not fold" ".sf-work-row" folded
wait_for "the header of the folded work of the worker does not have the star of its run" ".sf-work-head" sums 1
tray "Main"
wait_for "of the three runs of the chat, not just that of the calls has a star" ".sf-work-head" sums 3
# The page takes the steps away once it has settled.
ctl wait 1500 >/dev/null
sums 3 || fail "the header of folded work loses the star of its run"
ctl tree | jq --exit-status 'any(.. | objects; .class? == "sf-t-warning" and .text? == "spotlight: failed, results stay whole")' >/dev/null ||
  fail "folded work hides the warning notice that Spotlight failed"

# Spotlight empties the old calls of a chat it trims. Opened again, the chat still shows what they were.
cat >"$work/trimmed.py" <<'EOF'
import json, pathlib, sqlite3
home = pathlib.Path.home() / ".gemini/antigravity-cli"
logs = home / "brain/trimmed/.system_generated/logs"
logs.mkdir(parents=True)
(home / "conversations").mkdir(exist_ok=True)
calls = [{"name": "run_command", "args": {"CommandLine": "make " + goal}} for goal in ("one", "two")]
row = {"type": "PLANNER_RESPONSE", "step_index": 7, "tool_calls": calls}
(logs / "transcript_full.jsonl").write_text(json.dumps(row) + "\n")
with sqlite3.connect(home / "conversations/trimmed.db") as db:
    db.execute("CREATE TABLE steps (idx INTEGER, step_type INTEGER, step_payload BLOB)")
    stored = b"".join(b"\n\x06call_%d\x12\x0brun_command\x1a\x02{}" % n for n in (1, 2))
    db.execute("INSERT INTO steps VALUES (7, 15, ?)", (stored,))
for call in ("call_1", "call_2", "call_3"):
    body = {"sessionUpdate": "tool_call", "status": "completed", "toolCallId": call, "name": "run_command"}
    body.update(title="Run run_command", kind="execute", rawInput={})
    params = {"sessionId": "trimmed", "update": body}
    print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": params}))
EOF
opened=$(HOME=$work/home python3 -u "$3" python3 "$work/trimmed.py" </dev/null |
  jq --raw-output '.params.update | select(.sessionUpdate == "tool_call") | "\(.title): \(.rawInput.CommandLine)"')
[[ $opened == $'make one: make one\nmake two: make two\nRun run_command: null' ]] ||
  fail "the emptied calls of a trimmed chat show as: $opened"

# A resumed chat reports its subagents before agy lists the names of its models.
ctl tab new >/dev/null
ctl run "\"$tern acp --resume agy-resumed:00000000-0000-4000-8000-000000000001\"" >/dev/null
# named TEXT: the card of a subagent above the composer in front says so.
named() { ctl tree '.sf-tray' | jq --exit-status --arg text "$1" 'any(.nodes[]; .text | contains($text))' >/dev/null; }
wait_for "a resumed chat does not name the model of its subagent" ".sf-tray" named "Gemini Carbon (Low)"
if named "gemini-4-carbon"; then
  fail "a resumed chat shows the id of a model instead of its name"
fi
