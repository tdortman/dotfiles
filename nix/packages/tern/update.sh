#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash curl git gnused jq nix
# shellcheck shell=bash

# Tern's archives are on Stencil's build service, not in GitHub releases. The
# service can publish a version more than once, so the build ID is what is
# pinned and compared.

set -euo pipefail

path="$(git rev-parse --show-toplevel)/nix/packages/tern/default.nix"

old_build="$(sed -nE 's/^  build = "([^"]+)";$/\1/p' "$path")"
if [[ -z "$old_build" ]]; then
  echo "error: could not extract the current build from $path" >&2
  exit 1
fi

release="$(curl -fsSL 'https://build.stencil.so/api/products/tern/latest/linux-x86_64?channel=stable' |
  jq -r '.build | [.id, .version, (.files[]
    | select(.platform == "linux" and .arch == "x86_64" and .kind == "archive").sha256)] | @tsv')"
IFS=$'\t' read -r build version sha256 <<<"$release"
if [[ ! "$build $version $sha256" =~ ^[0-9a-z-]+\ [0-9.]+\ [0-9a-f]{64}$ ]]; then
  echo "error: unexpected answer from the build service: $release" >&2
  exit 1
fi

if [[ "$build" == "$old_build" ]]; then
  echo "tern is already up to date at $version"
  exit 0
fi

hash="$(nix hash convert --hash-algo sha256 --to sri "$sha256")"

sed -i -E \
  -e "s|^(  build = \")[^\"]+(\";)$|\1${build}\2|" \
  -e "s|^(  version = \")[^\"]+(\";)$|\1${version}\2|" \
  -e "s|^(    hash = \")[^\"]+(\";)$|\1${hash}\2|" \
  "$path"

echo "Updated tern to $version (build $build)"
echo "  hash: $hash"
