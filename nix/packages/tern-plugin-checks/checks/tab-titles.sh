#!/usr/bin/env bash
# Checks in a headless Tern that tab-titles keeps the title on the tab in front while its
# split panes show their headers.
#
# Usage: tab-titles.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

start
load_plugins
ctl ready >/dev/null
ctl layout tiles >/dev/null
# Tern never marks a named tab `headed`, and the first tab has the name of its session.
ctl tab new >/dev/null
# In the Nix sandbox Tern never answers a split made while panes show their headers, so the
# headers come on after it.
ctl split right >/dev/null
ctl pane-headers always >/dev/null

if [[ $(shown '#tabbar .tt.on.headed') != 1 ]]; then
  fail "Tern no longer marks the tab in front \`headed\` while its split panes show their headers; its tabs are: $(ctl tree '#tabbar .tt')"
fi
if [[ $(shown '#tabbar .tt.on .nm') != 1 ]]; then
  fail "the tab in front shows no title"
fi
