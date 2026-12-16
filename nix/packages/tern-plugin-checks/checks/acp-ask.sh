#!/usr/bin/env bash
# Checks in a headless Tern that acp-ask dresses an ACP agent's question form as omp's ask
# card: a matte card, with each question and its free-form answer drawn as one raised panel.
#
# Usage: acp-ask.sh TERN PLUGINS
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

start
load_plugins
chat

read -r _ _ _ _ card < <(boxes "$form")
if [[ $card != rgb\(* ]]; then
  fail "the form's card is painted $card, want an opaque colour under its accent tint"
fi

# The scripted form asks two questions, each a choice field followed by a free-form one.
mapfile -t fields < <(boxes "$form [data-role=\"omp.ask.field\"]")
if [[ ${#fields[@]} != 4 ]]; then
  fail "the form has ${#fields[@]} fields, want a choice and a free-form answer for each of its two questions"
fi
for question in 0 2; do
  read -r _ top _ height background <<<"${fields[question]}"
  read -r _ answer_top _ _ answer_background <<<"${fields[question + 1]}"
  if [[ $background != rgb\(* || $answer_background != rgb\(* ]]; then
    fail "a question's panel is painted $background and its free-form answer $answer_background, want an opaque colour for both"
  fi
  if ((answer_top != top + height)); then
    fail "a free-form answer starts at $answer_top px, want it flush under its question's panel, which ends at $((top + height)) px"
  fi
done
