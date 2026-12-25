#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash coreutils curl gnused jq nix nodejs git
# shellcheck shell=bash

# The REA CLI comes from the llm-agents flake input, so `nix flake update`
# moves it. REA admits several analysis tools only at the release it audited,
# and that release's own dist/ modules name them, so pins.json is regenerated
# from the locked CLI on every run and records the REA version it matches.

set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"
pins_path="nix/packages/rea/pins.json"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cli="$(nix build .#rea.cli --no-link --print-out-paths)"
package="$cli/lib/node_modules/rea-agents"
version="$(jq -r .version "$package/package.json")"

# Node runs the release's own modules, so a renamed export fails here instead
# of silently dropping a pin.
node --input-type=module - "$package/dist" >"$work/requirements.json" <<'EOF'
const dist = process.argv[2];
const load = (module) => import(`${dist}/${module}`);
const { JADX_RELEASE } = await load("android/JadxRelease.js");
const { WABT_VERSION } = await load("domain/wasm/wasmArtifact.js");
const { WAKARU_RELEASE } = await load("javascript/recovery/WakaruProviderIdentity.js");
const { FIRMWARE_TOOL_REQUIREMENTS } = await load("contracts/firmware/firmwareToolRequirements.js");
const { SUPPORTED_GHIDRA_VERSION } = await load("ghidra/GhidraReleasePolicy.js");
const { MITMPROXY_CAPTURE_PROVIDER_IDENTITY } = await load("browser/history/CaptureProviderIdentities.js");
const required = (value, name) => {
  if (typeof value !== "string" || value === "") throw new Error(`REA no longer exports ${name}`);
  return value;
};
const line = ({ major, minor }) => `${major}\\.${minor}\\..*`;
console.log(JSON.stringify({
  jadx: { version: required(JADX_RELEASE.version, "JADX_RELEASE"), url: JADX_RELEASE.url, sha256: JADX_RELEASE.sha256 },
  ghidra: required(SUPPORTED_GHIDRA_VERSION, "SUPPORTED_GHIDRA_VERSION"),
  wabt: required(WABT_VERSION, "WABT_VERSION"),
  wakaru: required(WAKARU_RELEASE.version, "WAKARU_RELEASE"),
  mitmproxy: required(MITMPROXY_CAPTURE_PROVIDER_IDENTITY.version, "MITMPROXY_CAPTURE_PROVIDER_IDENTITY"),
  nixpkgs: {
    binwalk: line(FIRMWARE_TOOL_REQUIREMENTS.binwalk),
    unblob: line(FIRMWARE_TOOL_REQUIREMENTS.unblob),
  },
}));
EOF

# The sigrok admission is a version-banner regex rather than an export.
sigrok_version="$(grep -ohE '\^sigrok-cli [0-9]+\\\.[0-9]+\\\.[0-9]+' "$package/dist/signals/SigrokRecordingProvider.js" | head -1 | sed -E 's/^\^sigrok-cli //; s/\\//g')"
[[ -n "$sigrok_version" ]] || {
  echo "error: could not find the sigrok-cli version REA admits" >&2
  exit 1
}

# Unchanged URLs keep their recorded hash; new ones are fetched once.
pin() {
  local name="$1" version="$2" url="$3" hash
  hash="$(jq -r --arg name "$name" --arg url "$url" \
    '.build[$name] | select(.url == $url) | .hash' "$pins_path")"
  if [[ -z "$hash" ]]; then
    hash="$(nix store prefetch-file --json "$url" | jq -r .hash)"
    echo "  pinned $name $version" >&2
  fi
  jq -n --arg version "$version" --arg url "$url" --arg hash "$hash" \
    '{ version: $version, url: $url, hash: $hash }'
}

jadx_version="$(jq -r .jadx.version "$work/requirements.json")"
jadx_url="$(jq -r .jadx.url "$work/requirements.json")"
wabt_version="$(jq -r .wabt "$work/requirements.json")"
ghidra_version="$(jq -r .ghidra "$work/requirements.json")"
# Release zips carry a build date that only the release listing knows. The
# asset list behind the release page is not rate-limited like the API.
ghidra_url="$(curl -fsSL "https://github.com/NationalSecurityAgency/ghidra/releases/expanded_assets/Ghidra_${ghidra_version}_build" |
  jq -Rrs '[scan("href=\"(/[^\"]*/ghidra_[^\"/]*_PUBLIC_[0-9]+\\.zip)\"")[0]] | if length == 1 then "https://github.com" + .[0] else error("expected one PUBLIC zip, got \(length)") end')"
# Ghidra names the oldest JDK it runs on, which JAVA_HOME then uses.
jdk="$(curl -fsSL "https://raw.githubusercontent.com/NationalSecurityAgency/ghidra/Ghidra_${ghidra_version}_build/Ghidra/application.properties" |
  sed -nE 's/^application\.java\.min=([0-9]+)$/\1/p')"
[[ -n "$jdk" ]] || {
  echo "error: could not find the JDK Ghidra $ghidra_version needs" >&2
  exit 1
}
wakaru_version="$(jq -r .wakaru "$work/requirements.json")"
mitmproxy_version="$(jq -r .mitmproxy "$work/requirements.json")"
# mitmproxy pins the one aioquic release it works with.
aioquic_version="$(curl -fsSL "https://raw.githubusercontent.com/mitmproxy/mitmproxy/v$mitmproxy_version/pyproject.toml" |
  sed -nE 's/^ *"aioquic>=[^"]*<=([0-9.]+)",$/\1/p')"
[[ -n "$aioquic_version" ]] || {
  echo "error: could not find the aioquic version mitmproxy $mitmproxy_version pins" >&2
  exit 1
}

jadx_pin="$(pin jadx-headless-mcp "$jadx_version" "$jadx_url")"
# REA identifies the jar by digest, so a re-uploaded asset must not slip in.
jadx_expected="$(nix hash convert --hash-algo sha256 --to sri "$(jq -r .jadx.sha256 "$work/requirements.json")")"
[[ "$(jq -r .hash <<<"$jadx_pin")" == "$jadx_expected" ]] || {
  echo "error: $jadx_url does not match the digest REA audited ($jadx_expected)" >&2
  exit 1
}

jq -n \
  --arg version "$version" \
  --arg jdk "$jdk" \
  --argjson aioquic "$(pin aioquic "$aioquic_version" "https://files.pythonhosted.org/packages/source/a/aioquic/aioquic-$aioquic_version.tar.gz")" \
  --argjson ghidra "$(pin ghidra "$ghidra_version" "$ghidra_url")" \
  --argjson jadx "$jadx_pin" \
  --argjson mitmproxy "$(pin mitmproxy "$mitmproxy_version" "https://github.com/mitmproxy/mitmproxy/archive/refs/tags/v$mitmproxy_version.tar.gz")" \
  --argjson sigrok "$(pin sigrok-cli "$sigrok_version" "https://sigrok.org/download/source/sigrok-cli/sigrok-cli-$sigrok_version.tar.gz")" \
  --argjson wabt "$(pin wabt "$wabt_version" "https://github.com/WebAssembly/wabt/releases/download/$wabt_version/wabt-$wabt_version.tar.xz")" \
  --argjson wakaru "$(pin wakaru "$wakaru_version" "https://registry.npmjs.org/@wakaru/cli-linux-x64/-/cli-linux-x64-$wakaru_version.tgz")" \
  --slurpfile requirements "$work/requirements.json" \
  '{
    version: $version,
    jdk: $jdk,
    build: { aioquic: $aioquic, ghidra: $ghidra, "jadx-headless-mcp": $jadx, mitmproxy: $mitmproxy, "sigrok-cli": $sigrok, wabt: $wabt, wakaru: $wakaru },
    nixpkgs: $requirements[0].nixpkgs
  }' >"$work/pins.json"
mv "$work/pins.json" "$pins_path"

nix build .#rea --no-link
echo "rea $version pins: aioquic $aioquic_version, ghidra $ghidra_version (jdk $jdk), jadx-headless-mcp $jadx_version, mitmproxy $mitmproxy_version, sigrok-cli $sigrok_version, wabt $wabt_version, wakaru $wakaru_version"
