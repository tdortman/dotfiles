#!/usr/bin/env bash
# Checks in a headless Tern that classic-colours tints the glass of the palette, that a
# file editor draws code in One Dark Pro's colours, and that the Git block draws the
# `code` of a commit message in the theme's colour for inline code.
#
# Usage: classic-colours.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

cat >"$folder/sample.rs" <<'EOF'
// A comment.
fn main() {
    let count = 42;
    println!("{count} lines");
}
EOF

# glass: the colour of the palette's search field between its placeholder and its esc key,
# where nothing but the glass draws.
glass() {
  ctl palette >/dev/null
  magick "$(ctl shot "$name" | jq --raw-output .png)" -crop "$(pixels '.cmdk .ck-top' 55 20 30 60)" \
    +repage -resize '1x1!' -format '%[hex:p{0,0}]' info:
  ctl key Escape >/dev/null
}

start
plain=$(glass)
load_plugins
tinted=$(glass)
# The default theme's glass is a grey; the accent's share gives it a hue.
if [[ $tinted == "$plain" || ${tinted:0:2} == "${tinted:2:2}" && ${tinted:2:2} == "${tinted:4:2}" ]]; then
  fail "the palette's glass is #$plain without the plugin and #$tinted with it, want it tinted with the accent"
fi

ctl file open "$folder/sample.rs" tab >/dev/null
drawn=$(colours .ed-code)
for token in 'comment #7F848E' 'keyword #D55FDE' 'function #61AFEF' 'string #89CA78' 'number #D19A66'; do
  if ! grep --quiet "${token#* }\$" <<<"$drawn"; then
    fail "the editor draws no ${token% *} in ${token#* }; its most frequent colours are $(head --lines=12 <<<"$drawn" | tr '\n' ';')"
  fi
done

repo=$work/repo
git init --quiet "$repo"
git -C "$repo" -c user.name=Test -c user.email=test@example.com \
  commit --quiet --allow-empty --message "Bump \`version\`"
ctl git open "$repo" >/dev/null
ctl git wait >/dev/null
ctl git select 0 >/dev/null
ctl git wait >/dev/null
chip='.ki-subject code.git-code'
[[ $(shown "$chip") == 1 ]] || fail "the Git block shows no \`$chip\` in a commit message with code"
drawn=$(colours "$chip")
# Without the plugin the chip is all greys; the theme's colour for inline code has a hue.
if awk 'substr($2, 2, 4) != substr($2, 4, 4) { hue = 1 } END { exit hue }' <<<"$drawn"; then
  fail "the Git block draws code in a commit message in greys alone: $(tr '\n' ';' <<<"$drawn")"
fi
