#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash coreutils curl git gnugrep gnused nix openssl util-linux
# shellcheck shell=bash

# Usage: update-github-release.sh [--tag <regex>] [--signer <sha256>] <name> <owner/repo> <attr>=<output>...
#
# Bumps nix/packages/<name>{.nix,/default.nix}, or the overlay in
# nix/overlays/<name>{.nix,/default.nix} that overrides `pkgs.<name>`, to the newest
# version of <owner/repo>, then refreshes every `<attr> = "...";` hash from the
# output it pins, in the order given: `hash=src`, `vendorHash=goModules`,
# `cargoHash=cargoDeps`. An attr given more than once (`hash=src
# hash=pnpmDeps`) maps to its lines in file order. `<attr>=sums:<asset>` takes
# the hash of <asset> from the SHA256SUMS.txt of release v<version> instead of
# building, with `{version}` in <asset> standing for the version. With --signer
# that file must carry a detached CMS signature, SHA256SUMS.txt.p7s, by the key
# whose DER SubjectPublicKeyInfo has that SHA-256. The key alone is trusted,
# not the certificate around it, which expires.
#
# By default the version comes from the `releases/latest` redirect, which is
# not behind the rate-limited API and must be tagged v<version>. With --tag it
# is the newest tag the whole <regex> (bash ERE) matches, taking its first
# capture group as the version, or the whole tag without one. Each hash is read
# back from a build against a fake one, so it works for any fetcher.
#
# nix-update is not used: after every rewrite it re-evaluates the flake from a
# store path with read-only nix-instantiate, and evaluating this flake copies
# its tree into the store, so that evaluation dies after the version has
# already been rewritten.

set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

tag_pattern=
signer=
while [[ ${1-} == --* ]]; do
  case $1 in
    --tag) tag_pattern=$2 ;;
    --signer) signer=$2 ;;
    *)
      echo "error: unknown option $1" >&2
      exit 1
      ;;
  esac
  shift 2
done
package=$1
repo=$2
shift 2

if [[ -f nix/packages/$package/default.nix ]]; then
  path=nix/packages/$package/default.nix
  target=.#$package
elif [[ -f nix/packages/$package.nix ]]; then
  path=nix/packages/$package.nix
  target=.#$package
elif [[ -f nix/overlays/$package/default.nix ]]; then
  path=nix/overlays/$package/default.nix
  target=.#legacyPackages.$(nix eval --raw --impure --expr builtins.currentSystem).$package
elif [[ -f nix/overlays/$package.nix ]]; then
  path=nix/overlays/$package.nix
  target=.#legacyPackages.$(nix eval --raw --impure --expr builtins.currentSystem).$package
else
  echo "error: neither nix/packages/$package nor nix/overlays/$package exists" >&2
  exit 1
fi
fake_hash="sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="

# Each attr needs one `<attr> = "...";` line per spec that names it.
declare -A lines=([version]=1)
for spec in "$@"; do
  attr=${spec%%=*}
  lines[$attr]=$((${lines[$attr]:-0} + 1))
  # Only a `sums:` hash is covered by the signature.
  if [[ -n $signer && ${spec#*=} != sums:* ]]; then
    echo "error: --signer cannot verify $spec; use $attr=sums:<asset>" >&2
    exit 1
  fi
done

# Replaces the value of the <n>th (default: first) `<attr> = "...";` line.
set_attr() {
  local pattern="^[[:space:]]*$1 = \"[^\"]*\";$" line
  if [[ $(grep -cE "$pattern" "$path") != "${lines[$1]}" ]]; then
    echo "error: expected ${lines[$1]} \`$1 = \"...\";\` line(s) in $path" >&2
    return 1
  fi
  line=$(grep -nE "$pattern" "$path" | sed -n "${3:-1}p" | cut -d: -f1)
  sed -i -E "${line}s|^([[:space:]]*$1 = \")[^\"]*(\";)$|\1$2\2|" "$path"
}

old_version=$(sed -nE 's/^[[:space:]]*version = "([^"]+)";$/\1/p' "$path")

if [[ -n "$tag_pattern" ]]; then
  new_version=$(
    git ls-remote --tags --refs "https://github.com/$repo" | while read -r _ ref; do
      if [[ ${ref#refs/tags/} =~ ^($tag_pattern)$ ]]; then
        echo "${BASH_REMATCH[2]:-${BASH_REMATCH[1]}}"
      fi
    done | sort -V | tail -n1
  )
  if [[ -z "$new_version" ]]; then
    echo "error: no tag of $repo matches $tag_pattern" >&2
    exit 1
  fi
else
  release=$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest")
  if [[ "$release" != */releases/tag/v* ]]; then
    echo "error: $repo has no latest release tagged v<version> (got $release); pass --tag" >&2
    exit 1
  fi
  new_version=${release##*/v}
fi

if [[ "$new_version" == "$old_version" ]]; then
  echo "$package is already up to date at $old_version"
  exit 0
fi

echo "Updating $package: $old_version -> $new_version"

# A half-updated package pairs the new version with stale hashes, so any failure
# puts the file back.
tmp=$(mktemp -d)
cp "$path" "$tmp/backup"
trap 'cp "$tmp/backup" "$path"; rm -rf "$tmp"' EXIT

# Both set `hash` rather than print it, which leaves stdout to the build's
# progress and errexit in force.

# The hash of release asset $1 as SHA256SUMS.txt lists it.
listed_hash() {
  local url=https://github.com/$repo/releases/download/v$new_version/SHA256SUMS.txt
  local sums=$tmp/SHA256SUMS.txt key sha256
  curl -fsSL -o "$sums" "$url"
  if [[ -n $signer ]]; then
    curl -fsSL -o "$sums.p7s" "$url.p7s"
    openssl cms -verify -binary -inform DER -in "$sums.p7s" -content "$sums" \
      -noverify -signer "$tmp/signer.pem" -out /dev/null
    key=$(openssl x509 -in "$tmp/signer.pem" -pubkey -noout |
      openssl pkey -pubin -outform DER | sha256sum | cut -d' ' -f1)
    if [[ $key != "$signer" ]]; then
      echo "error: SHA256SUMS.txt of $repo v$new_version is signed by another key: $key" >&2
      exit 1
    fi
  fi
  sha256=$(sed -nE "s/^([0-9a-f]{64}) [ *]${1//./\\.}$/\1/p" "$sums")
  if [[ ! $sha256 =~ ^[0-9a-f]{64}$ ]]; then
    echo "error: SHA256SUMS.txt of $repo v$new_version has no single hash for $1" >&2
    exit 1
  fi
  hash=$(nix hash convert --hash-algo sha256 --to sri "$sha256")
}

# Passes on only the progress bar of a nix running in a pty. Every bar update
# starts with a carriage return, while a log line ends in `\r\n`, so text is held
# back until what follows the next carriage return tells which one it was.
progress_bar() {
  local chunk held=
  while IFS= read -r -d $'\r' chunk; do
    if [[ $chunk == $'\n'* ]]; then
      chunk=${chunk#$'\n'}
    elif [[ -n $held ]]; then
      printf '\r%s' "$held"
    fi
    held=$chunk
  done
  # nix shows the cursor again on the line of its final error, which is dropped.
  printf '\r\e[K\e[?25h'
}

# The hash Nix reports for output $1, whose `<attr>` line must hold the fake one.
# The build is expected to fail on it, so nix's messages are shown only when they
# report no hash. nix draws its progress bar only on a terminal, so the build
# runs in script(1)'s pty, which records everything.
built_hash() {
  SHELL=$BASH script --quiet --flush --command "$(printf '%q ' nix build --no-link "$target.$1")" "$tmp/log" |
    progress_bar || true
  hash=$(sed -E 's/\x1b\[[0-9;?]*[[:alpha:]]//g' "$tmp/log" | tr '\r' '\n' |
    sed -nE 's/^[[:space:]]*got:[[:space:]]*(sha256-[^[:space:]]+).*/\1/p' | head -n1)
  if [[ -z "$hash" ]]; then
    sed -E '/^Script (started|done) on /d; s/\r+$//; s/.*\r//' "$tmp/log" >&2
    echo "error: cannot determine the hash of $target.$1" >&2
    exit 1
  fi
}

set_attr version "$new_version"

declare -A seen=()
for spec in "$@"; do
  attr=${spec%%=*}
  output=${spec#*=}
  seen[$attr]=$((${seen[$attr]:-0} + 1))

  if [[ $output == sums:* ]]; then
    asset=${output#sums:}
    listed_hash "${asset//\{version\}/$new_version}"
  else
    set_attr "$attr" "$fake_hash" "${seen[$attr]}"
    built_hash "$output"
  fi
  set_attr "$attr" "$hash" "${seen[$attr]}"
  echo "  $attr ($output): $hash"
done

trap - EXIT
rm -rf "$tmp"
