# shellcheck shell=bash
# Sourced by each check, which runs as `CHECK.sh TERN PLUGINS`: gives it a headless Tern
# that loads the plugins in the folder PLUGINS as a window does, and what it takes to read
# what that Tern draws.

name=$(basename "$0" .sh)
tern=$1
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
folder=$work/folder
export TERN_CONFIG_DIR=$work/config TERN_DAEMON_SOCKET=$work/daemon.sock STENCIL_LOG_DIR=$work/logs
# A headless Tern loads plugins only as the fixtures of a Tern checkout: the folder
# app/tern-plugins/fixtures beside this root.
export STENCIL_FIXTURE_ROOT=$work/checkout/app/tern
# Panes run the shell `chat` types into.
SHELL=$(command -v bash)
export SHELL
# More arguments for `tern serve`; a check that needs some sets them before `start`.
serve_args=()

mkdir -p "$TERN_CONFIG_DIR" "$STENCIL_FIXTURE_ROOT" "$work/checkout/app/tern-plugins" "$folder"
cp -rL "$2" "$work/checkout/app/tern-plugins/fixtures"
chmod -R u+w "$work/checkout"
jq --null-input --arg python "$(command -v python3)" --arg agent "$here/fake-acp-agent.py" \
  '{agents: {custom: [{id: "fake", name: "Fake", command: $python, args: [$agent], env: {}}]}}' \
  >"$TERN_CONFIG_DIR/settings.json"

fail() {
  echo "$name: $*" >&2
  exit 1
}

# ctl COMMAND...: a control command's reply; a command Tern refuses fails the check.
ctl() {
  local reply
  reply=$("$tern" ctl --control "$work/ctl.sock" "$@")
  if [[ $(jq .ok <<<"$reply") != true ]]; then
    fail "\`$*\` failed: $(jq --raw-output .error <<<"$reply")"
  fi
  printf '%s\n' "$reply"
}

# start: a headless Tern with a shell in $folder, without plugins.
start() {
  (cd "$folder" && exec "$tern" serve --control "$work/ctl.sock" --out "$work/shots" "${serve_args[@]}") \
    >"$work/serve.log" 2>&1 &
  serve=$!
  trap '"$tern" ctl --control "$work/ctl.sock" quit >/dev/null 2>&1 || kill "$serve"; wait; rm -rf "$work"' EXIT
  for _ in $(seq 200); do
    [[ -S $work/ctl.sock ]] && break
    sleep 0.1
  done
  if [[ ! -S $work/ctl.sock ]]; then
    cat "$work/serve.log" >&2
    fail "the headless Tern did not start"
  fi
}

# load_plugins: loads the plugins. One whose manifest Tern refuses loads nothing, so each
# that has styles must have put a sheet in the window.
load_plugins() {
  local sheets plugin
  ctl plugins fixtures >/dev/null
  sheets=$(ctl css | jq --raw-output '.sheets[].name')
  for plugin in "$work"/checkout/app/tern-plugins/fixtures/*/; do
    grep --recursive --quiet --extended-regexp '^styles|tern\.css\(' "$plugin" || continue
    plugin=$(basename "$plugin")
    grep --quiet "^plugin:local:$plugin:" <<<"$sheets" ||
      fail "Tern loaded nothing of the plugin $plugin; its plugins' sheets are: $(grep ^plugin: <<<"$sheets" | tr '\n' ' ')"
  done
}

# boxes SELECTOR: a line `LEFT TOP WIDTH HEIGHT BACKGROUND` per match that shows, in CSS px,
# BACKGROUND as CSS writes the colour, without spaces.
boxes() {
  ctl dump "$1" | jq --raw-output '.elements[] | select(.visible)
    | "\(.rect | map(round) | join(" ")) \(.backgroundColor | gsub(" "; ""))"'
}

# shown SELECTOR: how many matches show.
shown() {
  boxes "$1" | wc --lines
}

# wait_for WHAT SELECTOR COMMAND...: COMMAND succeeds within ten seconds, or the check fails
# as WHAT did not happen, with SELECTOR's boxes as they are then. A served Tern's clock
# stands still between commands, so each try also moves it on for transitions to finish.
wait_for() {
  local what=$1 selector=$2
  shift 2
  for _ in $(seq 100); do
    "$@" && return
    sleep 0.1
    ctl wait 100 >/dev/null
  done
  fail "$what; the boxes of \`$selector\` are: $(boxes "$selector" | tr '\n' ';')"
}

# pixels SELECTOR [LEFT% TOP% WIDTH% HEIGHT%]: the device-pixel rectangle of the first
# match in a screenshot, or of the part of it the percentages cut out, as ImageMagick
# takes a crop.
pixels() {
  ctl dump "$1" | jq --raw-output --argjson part "[${2:-0}, ${3:-0}, ${4:-100}, ${5:-100}]" '
    .header.viewport.deviceScaleFactor as $scale
    | .elements[0].rect
    | [.[0] + .[2] * $part[0] / 100, .[1] + .[3] * $part[1] / 100, .[2] * $part[2] / 100, .[3] * $part[3] / 100]
    | map(. * $scale | round)
    | "\(.[2])x\(.[3])+\(.[0])+\(.[1])"'
}

# colours SELECTOR: the colours Tern draws inside the first match, a line `COUNT #RRGGBB`
# each, the most frequent first.
colours() {
  magick "$(ctl shot "$name" | jq --raw-output .png)" -crop "$(pixels "$1")" +repage \
    -format %c histogram:info:- | sed --regexp-extended 's/^ *([0-9]+):.*(#[0-9A-F]{6}).*/\1 \2/' |
    sort --numeric-sort --reverse
}

# The dialog Tern docks above the composer for an agent's question form.
form='.sf-col[data-role="omp.dock.dialog"]'

form_open() {
  [[ $(shown "$form [data-role=\"omp.ask.form\"]") == 1 ]]
}

# chat: opens a chat with the scripted ACP agent and sends it a prompt; the reply ends in a
# question form, which is open and at rest when this returns.
chat() {
  ctl ready >/dev/null
  ctl run "\"$tern acp fake --prompt go\"" >/dev/null
  wait_for "the agent's question form did not open" "$form" form_open
  # shortcut: a fixed second of Tern's clock, where the form takes half of one to move into
  # place; wait until its boxes stand still if Tern slows that motion.
  ctl wait 1000 >/dev/null
}
