#!/usr/bin/env bash
# Checks in a headless Tern that agy-usage opens a `.agy-usage` report and scales its card
# with Tern's `ui_font_size`.
#
# Usage: agy-usage.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

cat >"$work/report.agy-usage" <<'EOF'
{
  "current": "a@example.com",
  "pane": 1,
  "stats": [
    {"label": "Tightest quota", "value": "50%", "unit": " left", "tone": "", "sub": "Gemini 5 Hour · a"},
    {"label": "Accounts ready", "value": "1", "unit": " of 1", "tone": "", "sub": "can take a Gemini prompt"},
    {"label": "Next reset", "value": "in 3h1m", "unit": "", "tone": "", "sub": "Gemini 5 Hour · a"},
    {"label": "In use", "value": "a", "unit": "", "tone": "", "sub": "50% of Gemini 5 Hour left"}
  ],
  "accounts": [
    {
      "email": "a@example.com", "name": "a", "domain": "@example.com", "current": true, "error": null,
      "limits": [
        {"label": "Gemini 5 Hour", "left": 50, "resets": "resets in 3h1m", "title": "Resets Tue 29 Dec 2026, 05:22 (in 3h1m)", "until": 1798518120}
      ]
    }
  ]
}
EOF

card_open() {
  [[ $(shown '.card') == 1 ]]
}

start
load_plugins
ctl ready >/dev/null
ctl ui-font-size 15 >/dev/null
ctl run "\"$tern open $work/report.agy-usage\"" >/dev/null
wait_for "agy-usage did not open its card" .card card_open

size=$(ctl dump .card | jq --raw-output '.elements[0].fontSize')
if [[ $size != 15px ]]; then
  fail "agy-usage did not scale to ui_font_size 15px (got $size)"
fi
if ! ctl tree .reset | jq --exit-status 'any(.nodes[]; .text == "resets in 3h1m")' >/dev/null; then
  fail "agy-usage did not draw the relative reset time"
fi
