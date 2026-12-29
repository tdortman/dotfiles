#!/usr/bin/env bash
set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
dir="$repo_root/nix/packages/tern"

# --signer is Stencil Labs' release key, KEYS in app/tern/src/signed.rs of
# stencil-hq/tern.
"$repo_root/nix/lib/update-github-release.sh" \
  --signer 180505705a13dba0720635eca51042e9c266734d6a060a3b36732fb2d5e97ad2 \
  tern stencil-hq/tern 'hash=sums:Tern-{version}-linux-x86_64.tar.gz'

# Pin the Ghidra release this Tern would download itself.
tern_version=$(sed -nE 's/^  version = "([^"]+)";$/\1/p' "$dir/default.nix")
source=$(curl -fsSL "https://raw.githubusercontent.com/stencil-hq/tern/v$tern_version/lib/disasm/src/ghidra.rs")

constant() {
  local value
  value=$(sed -nE "s/^const $1: &str = \"([^\"]+)\";$/\1/p" <<<"$source")
  if [[ -z $value ]]; then
    echo "error: Tern $tern_version declares no $1 in lib/disasm/src/ghidra.rs" >&2
    return 1
  fi
  printf '%s\n' "$value"
}

version=$(constant GHIDRA_VERSION)
tag=$(constant GHIDRA_TAG)
asset=$(constant GHIDRA_ASSET)
sha256=$(constant GHIDRA_SHA256)
hash=$(nix hash to-sri --type sha256 "$sha256")

pin=$(jq --null-input --arg version "$version" --arg hash "$hash" \
  --arg url "https://github.com/NationalSecurityAgency/ghidra/releases/download/$tag/$asset" \
  '{$version, $url, $hash}')
printf '%s\n' "$pin" >"$dir/ghidra.json"
echo "tern pins ghidra $version"
