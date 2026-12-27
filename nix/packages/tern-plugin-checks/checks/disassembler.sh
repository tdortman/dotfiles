#!/usr/bin/env bash
# Checks in a headless Tern that the disassembler starts its Ghidra backend from the packaged
# Ghidra, JDK and PyGhidra environment. The sandbox has no network to download others.
#
# Usage: disassembler.sh TERN PLUGINS SHIM SHELL_CHANGES PYGHIDRA
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

mkdir -p "$HOME/.omp/agent/ghidra"
ln -s "$5"/pyghidra-* "$HOME/.omp/agent/ghidra/"

serve_args=(--open-file "$(readlink -f "$(command -v jq)")")
start
for _ in $(seq 60); do
  (($(shown .da-head-meta.is-ready))) && exit
  sleep 1
done
fail "Ghidra did not start; the header shows: $(ctl tree .da-head | jq --raw-output '.nodes[].text')"
