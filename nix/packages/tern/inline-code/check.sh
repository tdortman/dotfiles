#!/usr/bin/env bash
# Checks in a headless Tern that the Git block draws the `code` spans of a commit message
# as inline code chips, in the commit list and in the inspector, and that the chips go and
# come back with the message as other commits are selected.
#
# Usage: check.sh TERN
set -euo pipefail

tern=$1
work=$(mktemp -d)
export TERN_CONFIG_DIR=$work/config TERN_DAEMON_SOCKET=$work/daemon.sock
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
ctl() { "$tern" ctl --control "$work/ctl.sock" "$@"; }
# commit FILE SUBJECT BODY
commit() {
  echo text >"$work/repo/$1"
  git -C "$work/repo" add "$1"
  git -C "$work/repo" -c user.name=check -c user.email=check@example.invalid \
    commit --quiet --message="$2" --message="$3"
}

mkdir -p "$TERN_CONFIG_DIR" "$work/repo"
git -C "$work/repo" init --quiet --initial-branch=main
tick='`'
commit code.txt "Fix ${tick}foo_bar${tick} handling in ${tick}Baz::new${tick}" \
  "The body mentions ${tick}inline code${tick} too."
commit plain.txt 'Plain subject' 'Plain body.'

"$tern" serve --control "$work/ctl.sock" --out "$work/shots" >"$work/serve.log" 2>&1 &
serve=$!
trap 'ctl quit >/dev/null || kill "$serve"; wait; rm -rf "$work"' EXIT
for _ in $(seq 200); do
  [[ -S $work/ctl.sock ]] && break
  sleep 0.1
done
if [[ ! -S $work/ctl.sock ]]; then
  echo "inline-code: the headless Tern did not start:" >&2
  cat "$work/serve.log" >&2
  exit 1
fi

ctl git open "$work/repo" >/dev/null
ctl git wait >/dev/null

# The commit messages on screen, in document order: the commit list's rows from the newest
# commit, then the inspector. The chips are the inspector's: the tree leaves out what the
# narrow commit list clips.
messages() {
  ctl tree '.kg-subj, .kg-sum, .ki-subject, .ki-body' |
    jq --raw-output '[.nodes[] | "\(.class)[\(.text)]"] | join(" ")'
}
chips() {
  ctl tree ':is(.ki-subject, .ki-body) .sf-t-code' |
    jq --raw-output '[.nodes[] | "[\(.text)]"] | join(" ")'
}

list='kg-subj[Plain subject] kg-sum[Plain body.]'
list+=' kg-subj[Fix foo_bar handling in Baz::new] kg-sum[The body mentions inline code too.]'

# select_commit ROW WHAT MESSAGES [CHIPS]: within five seconds of selecting the commit in
# ROW, the Git block shows the commit list, then the inspector's MESSAGES with CHIPS.
select_commit() {
  local shown want="$list $3 with chips ${4-}"
  ctl git select "$1" >/dev/null
  ctl git wait >/dev/null
  for _ in $(seq 50); do
    shown="$(messages) with chips $(chips)"
    [[ $shown == "$want" ]] && return
    sleep 0.1
  done
  {
    echo "inline-code: after selecting $2 the Git block shows"
    echo "  $shown"
    echo "instead of"
    echo "  $want"
  } >&2
  exit 1
}

code_commit() {
  select_commit 1 "$1" \
    'ki-subject[Fix foo_bar handling in Baz::new] ki-body[The body mentions inline code too.]' \
    '[foo_bar] [Baz::new] [inline code]'
}

code_commit 'the commit with code spans'

# The chips in the screenshot's layout, each as the message element it is in: those with a
# background of their own, as only a drawn chip has, and in the inspector, where nothing
# clips them, only those that show.
layout=$(ctl shot chips | jq --raw-output .layout)
drawn=$(jq --raw-output '
  [.elements[]
    | select(.backgroundColor != "rgba(0, 0, 0, 0)")
    | . as $chip
    | .path
    | capture(">[a-z0-9]+\\.(?<in>k[gi]-[a-z]+)>span\\.[^>]*sf-t-code[^>]*$").in
    | select($chip.visible or startswith("kg-"))]
  | join(" ")' "$layout")
if [[ $drawn != 'kg-subj kg-subj kg-sum ki-subject ki-subject ki-body' ]]; then
  {
    echo "inline-code: the screenshot draws chips in '$drawn', want two in each subject" \
      "and one in each body; its layout has:"
    jq --compact-output '.elements[]
      | select(.path | test("\\.(kg-subj|kg-sum|ki-subject|ki-body)(>|$)"))
      | {path: (.path | split(">") | .[-2:] | join(">")), rect, visible, backgroundColor}' \
      "$layout"
  } >&2
  exit 1
fi

select_commit 0 'the commit without code spans' 'ki-subject[Plain subject] ki-body[Plain body.]'
code_commit 'the commit with code spans again'
