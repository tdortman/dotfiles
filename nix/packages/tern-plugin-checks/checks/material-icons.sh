#!/usr/bin/env bash
# Checks in a headless Tern that the Material icon plugins draw a coloured icon for a file
# and for a folder in the Files pane, in place of Tern's own glyph.
#
# Usage: material-icons.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

mkdir "$folder/src"
touch "$folder/flake.nix"

# hued: one of the colours on standard input, lines `COUNT #RRGGBB`, has a hue.
hued() {
  local colour red green blue
  while read -r _ colour; do
    red=$((16#${colour:1:2})) green=$((16#${colour:3:2})) blue=$((16#${colour:5:2}))
    if ((red - green >= 60 || green - red >= 60 || red - blue >= 60 || blue - red >= 60 || green - blue >= 60 || blue - green >= 60)); then
      return 0
    fi
  done
  return 1
}

start
load_plugins
ctl files show >/dev/null
ctl files root "$folder" >/dev/null
ctl files wait >/dev/null

if [[ $(shown '.ft-ic > svg.ico') != 0 ]]; then
  fail "$(shown '.ft-ic > svg.ico') rows of the Files pane still show Tern's own glyph"
fi
for kind in file dir; do
  drawn=$(colours ".ft-ic[data-kind=\"$kind\"]")
  # Tern's glyphs take the row's text colour, a grey; an icon of the theme has a hue.
  if ! hued <<<"$drawn"; then
    fail "the icon box of a $kind row holds no coloured icon; it draws $(head --lines=6 <<<"$drawn" | tr '\n' ';')"
  fi
done
