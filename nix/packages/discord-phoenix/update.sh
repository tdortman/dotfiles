#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash coreutils curl git gnused jq nix
# shellcheck shell=bash

set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
path="$repo_root/nix/packages/discord-phoenix/default.nix"

if [[ ! -f "$path" ]]; then
  echo "error: package file not found: $path" >&2
  exit 1
fi

updated=false

# 1. Latest Discord Phoenix distro (for the default DiscordPhoenixPatcher build)
manifest="$(curl -fsSL "https://updates.discord.com/distributions/phoenix/manifests/latest?platform=linux&arch=x64&channel=development")"

new_version="$(jq -r '.full.host_version | map(tostring) | join(".")' <<<"$manifest")"
new_sha256_hex="$(jq -r '.full.package_sha256' <<<"$manifest")"
manifest_url="$(jq -r '.full.url' <<<"$manifest")"

if [[ -z "$new_version" || "$new_version" == "null" ]]; then
  echo "error: missing full.host_version in Discord Phoenix manifest" >&2
  exit 1
fi

if [[ ! "$new_sha256_hex" =~ ^[0-9a-f]{64}$ ]]; then
  echo "error: invalid full.package_sha256 in Discord Phoenix manifest: '$new_sha256_hex'" >&2
  exit 1
fi

expected_url="https://development.dl2.discordapp.net/distro/phoenix/development/linux/x64/${new_version}/full.distro"
if [[ "$manifest_url" != "$expected_url" ]]; then
  echo "error: unexpected package URL in manifest: $manifest_url (expected $expected_url)" >&2
  exit 1
fi

old_version="$(sed -nE 's/^[[:space:]]*upstreamVersion = "([^"]+)";$/\1/p' "$path" | head -n1)"
if [[ -z "$old_version" ]]; then
  echo "error: could not extract upstreamVersion from $path" >&2
  exit 1
fi

if [[ "$old_version" != "$new_version" ]]; then
  new_hash="$(nix-hash --to-sri --type sha256 "$new_sha256_hex")"
  echo "Updating discord-phoenix: $old_version -> $new_version"
  sed -i -E "s|^([[:space:]]*upstreamVersion = \")[^\"]+(\";)$|\1${new_version}\2|" "$path"
  sed -i -E "s|^([[:space:]]*upstreamHash = \")[^\"]+(\";)$|\1${new_hash}\2|" "$path"
  echo "  src: $new_hash"
  updated=true
fi

# 2. Latest Vendicated/DiscordPhoenixPatcher commit
old_rev="$(sed -nE 's/^[[:space:]]*rev = "([^"]+)";$/\1/p' "$path" | head -n1)"
if [[ -z "$old_rev" ]]; then
  echo "error: could not extract current patcher rev from $path" >&2
  exit 1
fi

new_rev="$(git ls-remote https://github.com/Vendicated/DiscordPhoenixPatcher HEAD | awk '{print $1}')"
if [[ ! "$new_rev" =~ ^[0-9a-f]{40}$ ]]; then
  echo "error: could not resolve latest DiscordPhoenixPatcher commit" >&2
  exit 1
fi

if [[ "$old_rev" != "$new_rev" ]]; then
  new_patcher_hash="$(
    nix store prefetch-file --unpack --json \
      "https://github.com/Vendicated/DiscordPhoenixPatcher/archive/${new_rev}.tar.gz" \
      | jq -r '.hash'
  )"
  echo "Updating DiscordPhoenixPatcher: ${old_rev:0:8} -> ${new_rev:0:8}"
  sed -i -E "s|^([[:space:]]*rev = \")[^\"]+(\";)$|\1${new_rev}\2|" "$path"
  sed -i -E '/rev = "'"$new_rev"'";/{n;s|^([[:space:]]*hash = ")[^"]+(";)$|\1'"$new_patcher_hash"'\2|}' "$path"
  echo "  patcher: $new_patcher_hash"
  updated=true
fi

# 3. Latest Sunbird release and its pinned Discord Phoenix build
sunbird_release="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/sunbird-tools/sunbird/releases/latest")"
if [[ "$sunbird_release" != */releases/tag/v* ]]; then
  echo "error: unexpected Sunbird latest release URL: $sunbird_release" >&2
  exit 1
fi
new_sunbird_version="${sunbird_release##*/v}"

old_sunbird_version="$(sed -nE 's/^[[:space:]]*version = "([^"]+)";$/\1/p' "$path" | head -n1)"
if [[ -z "$old_sunbird_version" ]]; then
  echo "error: could not extract sunbird version from $path" >&2
  exit 1
fi

if [[ "$old_sunbird_version" != "$new_sunbird_version" ]]; then
  sunbird_discord="$(curl -fsSL "https://raw.githubusercontent.com/sunbird-tools/sunbird/v${new_sunbird_version}/web/discord.json")"
  sunbird_url="$(jq -r '.distros["linux-x86_64"].url' <<<"$sunbird_discord")"
  sunbird_discord_sha="$(jq -r '.distros["linux-x86_64"].sha256' <<<"$sunbird_discord")"

  if [[ ! "$sunbird_url" =~ ^https://([a-z]+)\.dl2\.discordapp\.net/distro/phoenix/([a-z]+)/linux/x64/([^/]+)/full\.distro$ ]]; then
    echo "error: unexpected Sunbird linux-x86_64 distro URL: $sunbird_url" >&2
    exit 1
  fi
  new_sunbird_discord_channel="${BASH_REMATCH[1]}"
  new_sunbird_discord_version="${BASH_REMATCH[3]}"
  if [[ "$new_sunbird_discord_channel" != "${BASH_REMATCH[2]}" ]]; then
    echo "error: mismatched channels in Sunbird linux-x86_64 distro URL: $sunbird_url" >&2
    exit 1
  fi

  if [[ ! "$sunbird_discord_sha" =~ ^[0-9a-f]{64}$ ]]; then
    echo "error: invalid Sunbird linux-x86_64 distro sha256: '$sunbird_discord_sha'" >&2
    exit 1
  fi
  new_sunbird_discord_hash="$(nix-hash --to-sri --type sha256 "$sunbird_discord_sha")"

  loader_url="https://github.com/sunbird-tools/sunbird/releases/download/v${new_sunbird_version}/libphoenix-linux-x86_64.so"
  new_loader_hash="$(nix store prefetch-file --json --hash-type sha256 "$loader_url" | jq -r '.hash')"

  echo "Updating Sunbird: $old_sunbird_version -> $new_sunbird_version (Discord $new_sunbird_discord_version, $new_sunbird_discord_channel)"
  sed -i -E "0,/^[[:space:]]*version = \"[^\"]+\";$/s|^([[:space:]]*version = \")[^\"]+(\";)$|\1${new_sunbird_version}\2|" "$path"
  sed -i -E "s|^([[:space:]]*discordChannel = \")[^\"]+(\";)$|\1${new_sunbird_discord_channel}\2|" "$path"
  sed -i -E "s|^([[:space:]]*discordVersion = \")[^\"]+(\";)$|\1${new_sunbird_discord_version}\2|" "$path"
  sed -i -E "s|^([[:space:]]*discordHash = \")[^\"]+(\";)$|\1${new_sunbird_discord_hash}\2|" "$path"
  sed -i -E '/libphoenix-linux-x86_64\.so";/{n;s|^([[:space:]]*hash = ")[^"]+(";)$|\1'"$new_loader_hash"'\2|}' "$path"
  echo "  loader: $new_loader_hash"
  echo "  discord ($new_sunbird_discord_version): $new_sunbird_discord_hash"
  updated=true
fi

if ! $updated; then
  echo "discord-phoenix is already up to date at $old_version (patcher ${old_rev:0:8}, sunbird $old_sunbird_version)"
fi
