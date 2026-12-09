#!/usr/bin/env bash
# Checks in a headless Tern that Delete in the Files pane moves the file under the cursor
# to the Trash.
#
# Usage: check.sh TERN
set -euo pipefail

tern=$1
work=$(mktemp -d)
export TERN_CONFIG_DIR=$work/config TERN_DAEMON_SOCKET=$work/daemon.sock
ctl() { "$tern" ctl --control "$work/ctl.sock" "$@" >/dev/null; }

mkdir -p "$TERN_CONFIG_DIR" "$work/folder"
echo text >"$work/folder/doomed.txt"
echo text >"$work/folder/kept.txt"

"$tern" serve --control "$work/ctl.sock" --out "$work/shots" >"$work/serve.log" 2>&1 &
serve=$!
trap 'ctl quit || kill "$serve"; wait; rm -rf "$work"' EXIT
for _ in $(seq 200); do
  [[ -S $work/ctl.sock ]] && break
  sleep 0.1
done
if [[ ! -S $work/ctl.sock ]]; then
  echo "delete-key: the headless Tern did not start:" >&2
  cat "$work/serve.log" >&2
  exit 1
fi

ctl files show
ctl files root "$work/folder"
ctl files wait
ctl files focus
ctl files cursor doomed.txt
ctl key Delete

for _ in $(seq 50); do
  [[ ! -e $work/folder/doomed.txt ]] && break
  sleep 0.1
done
if [[ -e $work/folder/doomed.txt || ! -e $work/folder/kept.txt ]]; then
  echo "delete-key: after Delete the folder holds: $(ls -A "$work/folder")" >&2
  exit 1
fi
