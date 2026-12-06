#!/usr/bin/env bash
# Checks in a headless Tern that the Files pane's Git marks follow the changes its own
# watches do not report: a file written in place, a change in a folder the tree has not
# opened, and a commit.
#
# Usage: check.sh TERN
set -euo pipefail

tern=$1
work=$(mktemp -d)
export TERN_CONFIG_DIR=$work/config TERN_DAEMON_SOCKET=$work/daemon.sock
ctl() { "$tern" ctl --control "$work/ctl.sock" "$@"; }
commit() { git -c user.name=check -c user.email=check@example.invalid commit --quiet "$@"; }

mkdir -p "$TERN_CONFIG_DIR" "$work/repo/dir/sub"
cd "$work/repo"
git init --quiet --initial-branch=main
echo text >top.txt
echo text >dir/sub/deep.txt
git add --all
commit --message=first

"$tern" serve --control "$work/ctl.sock" --out "$work/shots" >"$work/serve.log" 2>&1 &
serve=$!
trap 'ctl quit >/dev/null || kill "$serve"; wait; rm -rf "$work"' EXIT
for _ in $(seq 200); do
  [[ -S $work/ctl.sock ]] && break
  sleep 0.1
done
if [[ ! -S $work/ctl.sock ]]; then
  echo "files-watch: the headless Tern did not start:" >&2
  cat "$work/serve.log" >&2
  exit 1
fi

ctl files show >/dev/null
ctl files root "$work/repo" >/dev/null
ctl files wait >/dev/null

# The pane's rows in order, each as its text and its marks: `dir[] top.txt●[s-mod]`.
rows() {
  ctl tree .ft-row | jq --raw-output '
    [.. | objects | select((.class // "") | test("\\bft-row\\b"))
      | "\([.. | objects | .text? // empty] | join(""))[\(.class | [scan("\\bs-[a-z]+")] | join(","))]"]
    | join(" ")'
}

# expect WHAT REGEX: the rows match REGEX within five seconds of WHAT.
expect() {
  local shown
  for _ in $(seq 50); do
    shown=$(rows)
    [[ $shown =~ $2 ]] && return
    sleep 0.1
  done
  echo "files-watch: after $1 the Files pane shows '$shown', which does not match '$2'" >&2
  exit 1
}

expect "the first listing" '^dir\[\] top\.txt\[\]$'

echo more >>top.txt
expect "writing a listed file in place" '^dir\[\] top\.txt.*\[s-mod\]$'

echo more >>dir/sub/deep.txt
expect "writing a file in a folder the tree has not opened" '^dir\[s-mod\] top\.txt.*\[s-mod\]$'

commit --all --message=second
expect "a commit" '^dir\[\] top\.txt\[\]$'
