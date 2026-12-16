#!/usr/bin/env bash
# Checks in a headless Tern that the Markdown view keeps its Git change markers beside their
# paragraphs when the layout moves without the file changing: unfolding a section above the
# changed paragraphs pushes them down the page after the markers were placed.
#
# Usage: check.sh TERN
set -euo pipefail

tern=$1
work=$(mktemp -d)
export TERN_CONFIG_DIR=$work/config TERN_DAEMON_SOCKET=$work/daemon.sock
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
ctl() { "$tern" ctl --control "$work/ctl.sock" "$@"; }

mkdir -p "$TERN_CONFIG_DIR" "$work/repo"
cd "$work/repo"
{
  printf '# Notes\n\n<details>\n<summary>More</summary>\n'
  for n in one two three four; do
    printf '\nHidden %s.\n' "$n"
  done
  printf '\n</details>\n'
  for n in $(seq 8); do
    printf '\nParagraph %s: lorem ipsum dolor sit amet lorem ipsum dolor sit amet lorem ipsum.\n' "$n"
  done
} >notes.md
git init --quiet --initial-branch=main
git add --all
git -c user.name=check -c user.email=check@example.invalid commit --quiet --message=first
sed -i -e 's/^Paragraph 2:/Paragraph 2 edited:/' -e 's/^Paragraph 6:/Paragraph 6 edited:/' notes.md

"$tern" serve --control "$work/ctl.sock" --out "$work/shots" >"$work/serve.log" 2>&1 &
serve=$!
trap 'ctl quit >/dev/null || kill "$serve"; wait; rm -rf "$work"' EXIT
for _ in $(seq 200); do
  [[ -S $work/ctl.sock ]] && break
  sleep 0.1
done
if [[ ! -S $work/ctl.sock ]]; then
  echo "marker-refresh: the headless Tern did not start:" >&2
  cat "$work/serve.log" >&2
  exit 1
fi

ctl file open "$work/repo/notes.md" tab >/dev/null
ctl file mode rendered >/dev/null
ctl file wait >/dev/null

# The vertical extent of each change marker, in CSS pixels from the top of the window:
# `[[top, bottom], ...]`. A marker is a bar in the margin left of the text column, drawn in
# a colour; nothing else there is but the page's grey and the grip beside a hovered block.
markers() {
  local layout scale height
  layout=$(ctl shot markers | jq --raw-output .layout)
  scale=$(jq '.viewport.deviceScaleFactor | floor' "$layout")
  height=$(jq '.viewport.height | floor' "$layout")
  magick "${layout%.layout.json}.png" \
    -crop "$((16 * scale))x$((height * scale))+$((256 * scale))+0" +repage txt:- |
    awk -v scale="$scale" -v height="$((height * scale))" '
      /^#/ { next }
      {
        split($1, at, /[,:]/)
        split(substr($2, 2), channel, /[,)]/)
        most = least = channel[1] + 0
        for (i = 2; i <= 3; i++) {
          if (channel[i] + 0 > most) { most = channel[i] + 0 }
          if (channel[i] + 0 < least) { least = channel[i] + 0 }
        }
        if (most - least > 40) { ink[at[2]] = 1 }
      }
      END {
        printf "["
        for (y = 0; y < height; y++) {
          if (ink[y] && !ink[y - 1]) { top = y }
          if (ink[y] && !ink[y + 1]) { printf "%s[%s, %s]", sep, top / scale, (y + 1) / scale; sep = ", " }
        }
        print "]"
      }'
}

# The top and bottom of each edited paragraph, in CSS pixels from the top of the window.
edited() {
  ctl tree '.md p' | jq --compact-output '
    [.nodes[] | select(.text | contains("edited")) | [.rect[1], .rect[1] + .rect[3]]]'
}

folded=$(edited)
ctl click .md-summary >/dev/null

# The paragraphs have moved once the section is open, and stand still when its animation
# is over.
for _ in $(seq 50); do
  sleep 0.1
  ctl wait 100 >/dev/null
  want=$(edited)
  [[ $want != "$folded" && $want == "${seen-}" ]] && break
  seen=$want
done
if [[ $want == "$folded" ]]; then
  echo "marker-refresh: the edited paragraphs stay at $folded CSS pixels after unfolding the section" >&2
  exit 1
fi

for _ in $(seq 10); do
  ctl wait 100 >/dev/null
  got=$(markers)
  # A marker beside each edited paragraph, within two pixels, and no other.
  jq --null-input --exit-status --argjson got "$got" --argjson want "$want" '
    ($got | length) == ($want | length) and ($got | length) > 0 and
    ([range($got | length) as $i
      | [$got[$i][0] - $want[$i][0], $got[$i][1] - $want[$i][1]] | map(fabs) | max <= 2] | all)' \
    >/dev/null && exit 0
done
echo "marker-refresh: after unfolding the section the change markers sit at $got CSS pixels," \
  "want beside the edited paragraphs at $want" >&2
exit 1
