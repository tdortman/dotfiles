# Builds what nixos-laptop would otherwise compile and pushes it to the public
# tdortman Cachix cache. It leaves out unfree packages whose license forbids
# redistribution, and anything whose closure needs a path cache.nixos.org does
# not serve, since that path may be one of those.
export LC_ALL=C
cache=tdortman
flake=${NH_FLAKE:-.}
system="$flake#nixosConfigurations.nixos-laptop"

tmp=$(mktemp -d)
trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' EXIT

# Steps print the time since the start, details print indented under them.
# SECONDS restarts here in case the caller's shell exported it.
SECONDS=0
step() { printf '==> [%dm%02ds] %s\n' $((SECONDS / 60)) $((SECONDS % 60)) "$*"; }
info() { printf '    %s\n' "$*"; }
count() { wc -l <"$1"; }

step "Evaluating nixos-laptop"
toplevel=$(nix eval --raw "$system.config.system.build.toplevel.drvPath")

step "Tracing unfree sources"
# --impure: pure evaluation cannot import the tracer from the store.
if ! traces=$(nix eval --impure --raw "$system" --apply "import $UNFREE_SOURCES" 2>&1 >/dev/null); then
  echo "$traces" >&2
  exit 1
fi
{ grep -oP '^trace: unfree-src \K/nix/store/\S+\.drv' <<<"$traces" || true; } | sort -u >"$tmp/unfree"
info "$(count "$tmp/unfree") sources may not be redistributed"

step "Copying the laptop's derivations into a scratch store"
# A dry run against an empty store lists every derivation the laptop could not
# substitute, including those already built here.
nom copy --no-check-sigs --derivation --to "$tmp/store" "$toplevel"

step "Asking the caches what they already have"
# Plain nix: the "will be built" list is read from its stderr, which nom replaces.
if ! nix build --dry-run --store "$tmp/store" "$toplevel^*" 2>"$tmp/dry-run"; then
  cat "$tmp/dry-run" >&2
  exit 1
fi
sed -n '/will be built:/,/will be fetched/p' "$tmp/dry-run" | { grep -oP '/nix/store/\S+\.drv' || true; } | sort -u >"$tmp/missing"
if [[ ! -s $tmp/missing ]]; then
  step "Nothing to push"
  exit 0
fi
info "$(count "$tmp/missing") derivations have no cached output"

# Fixed-output derivations are downloads; local-only ones are cheap config.
xargs -a "$tmp/missing" nix derivation show |
  jq -r 'to_entries[]
    | select(all(.value.outputs[]; .hash == null))
    | select(.value.env.allowSubstitutes != "" and .value.env.preferLocalBuild != "1")
    | .key' |
  sort -u >"$tmp/builds"
info "$(($(count "$tmp/missing") - $(count "$tmp/builds"))) of them are downloads or local-only config, skipped"

if [[ -s $tmp/unfree ]]; then
  xargs -a "$tmp/unfree" nix-store --query --referrers-closure | sort -u >"$tmp/uses-unfree"
else
  : >"$tmp/uses-unfree"
fi
comm -23 "$tmp/builds" "$tmp/uses-unfree" >"$tmp/free-builds"
info "$(($(count "$tmp/builds") - $(count "$tmp/free-builds"))) are built from sources that may not be redistributed, skipped"
if [[ ! -s $tmp/free-builds ]]; then
  step "Nothing to push"
  exit 0
fi

step "Building $(count "$tmp/free-builds") derivations"
# nom from PATH, like the flake-update alias, so Tern draws the build as a card.
sed 's/$/^*/' "$tmp/free-builds" | xargs nom build --no-link --print-out-paths | sort -u >"$tmp/outputs"

# Drop outputs whose closure reaches a path neither cache.nixos.org nor this
# push provides: it comes from another cache, which may hold unfree builds.
step "Checking the outputs' dependencies against cache.nixos.org"
xargs -a "$tmp/outputs" nix-store --query --requisites | sort -u | comm -23 - "$tmp/outputs" >"$tmp/deps"
: >"$tmp/foreign"
if [[ -s $tmp/deps ]]; then
  sed -E 's#^/nix/store/([a-z0-9]{32})-.*#url = "https://cache.nixos.org/\1.narinfo"\noutput = "/dev/null"#' \
    "$tmp/deps" >"$tmp/narinfo-urls"
  # Any answer but 200, network errors included, counts as missing.
  curl -sI --parallel --parallel-max 32 -K "$tmp/narinfo-urls" -w '%{http_code} %{url}\n' |
    awk '$1 != 200 { n = split($2, part, "/"); sub(/\.narinfo$/, "", part[n]); print "/nix/store/" part[n] "-" }' \
      >"$tmp/missing-upstream"
  { grep -F -f "$tmp/missing-upstream" "$tmp/deps" || true; } >"$tmp/foreign"
fi
info "$(count "$tmp/foreign") of $(count "$tmp/deps") dependencies are not on cache.nixos.org"
if [[ -s $tmp/foreign ]]; then
  xargs -a "$tmp/foreign" nix-store --query --referrers-closure | sort -u | comm -12 - "$tmp/outputs" >"$tmp/needs-foreign"
  comm -23 "$tmp/outputs" "$tmp/needs-foreign" >"$tmp/push"
  info "$(count "$tmp/needs-foreign") outputs need paths only other caches serve, skipped"
else
  cp "$tmp/outputs" "$tmp/push"
fi

step "Pushing $(count "$tmp/push") outputs to $cache"
cachix push "$cache" <"$tmp/push"
step "Done"
