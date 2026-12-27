#!/usr/bin/env bash
# Checks in a headless Tern that the count of changed lines beside an Antigravity chat's work has those its commands
# and the commands of its subagents made, as the hook agy-shell-changes and the shim tern-agy-acp tell of them; and
# none twice, none that were there before, none git ignores, and none that came with a switch to another branch.
#
# Usage: agy-shell-changes.sh TERN PLUGINS SHIM HOOK
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

# The agent runs commands, for which Tern finds no PATH where there is no login shell, as in a build.
jq --null-input --arg shim "$3" --arg python "$(command -v python3)" --arg hook "$4" \
  --arg agent "$here/fake-agy-shell.py" --arg home "$work/home" \
  '{agents: {custom: [{id: "agy-shim", name: "Agy", command: $python, args: ["-u", $shim, $python, $agent, $hook], env: {HOME: $home, PATH: env.PATH}}]}}' \
  >"$TERN_CONFIG_DIR/settings.json"
export HOME=$work/home
mkdir -p "$HOME"
git config --global user.name check
git config --global user.email check@example.com

cd "$folder"
git init --quiet --initial-branch main
echo '*.log' >.gitignore
echo old >tracked.txt
echo gone >gone.txt
echo one >edited.txt
git add .
git commit --quiet --message start
git switch --quiet --create other
seq 100 >branch.txt
git add .
git commit --quiet --message other
git switch --quiet main
echo mine >mine.txt

start
ctl ready >/dev/null
ctl size 1280 1100 >/dev/null
ctl run "\"$tern acp agy-shim --prompt go\"" >/dev/null

# has TEXT...: Tern draws each TEXT as the whole text of something.
has() {
  ctl tree | jq --exit-status '[.. | objects | .text? // empty] as $said | $ARGS.positional | all(IN($said[]))' \
    --args "$@" >/dev/null
}
wait_for "the turn did not end" "main" has "All done."

# 1 for `sed`, 2 for the new file, 1 for the edit, 1 and 1 for the two `echo`, 3 for the subagent; `sed` and `rm` took 1 each.
counted() {
  ctl tree .sf-work-head | jq --exit-status 'any(.nodes[]; .text | endswith("+9−2"))' >/dev/null
}
wait_for "the count beside the work is not +9 −2" ".sf-work-head" counted

ctl click ".sf-work-head .sf-work-stat" >/dev/null
wait_for "the changes to review do not have all the files" "main" \
  has "Recorded changes" child.txt edited.txt gone.txt "new file.txt" tracked.txt
for file in branch.txt ignored.log mine.txt; do
  if has "$file"; then
    fail "the changes to review have $file, which no command changed"
  fi
done

[[ -z $(find "$HOME" -name state.json) ]] || fail "a snapshot is left once all commands ended"
[[ -z $(git status --porcelain -- . ':!mine.txt' ':!child.txt' ':!new file.txt') ]] || fail "the repository is not as the commands left it"
