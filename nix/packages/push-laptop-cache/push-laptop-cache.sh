# Builds what nixos-laptop would otherwise compile and pushes it to the public
# tdortman Cachix cache. Only outputs the laptop uses and that take a while to
# build go up. It leaves out unfree packages whose license forbids
# redistribution, and anything whose closure needs a path cache.nixos.org does
# not serve, since that path may be one of those.
export LC_ALL=C
cache=tdortman
flake=${NH_FLAKE:-.}
system="$flake#nixosConfigurations.nixos-laptop"
# Outputs that built faster than this here are cheap for the laptop to build.
min_build_seconds=10
# Builds writing more output per second than this mostly unpack a download, so
# the laptop takes about as long as this machine.
max_bytes_per_second=$((5 * 1024 * 1024))

tmp=$(mktemp -d)
trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' EXIT

# Steps print the time since the start, details print indented under them.
# SECONDS restarts here in case the caller's shell exported it.
SECONDS=0
step() { printf '==> [%dm%02ds] %s\n' $((SECONDS / 60)) $((SECONDS % 60)) "$*"; }
info() { printf '    %s\n' "$*"; }
count() { wc -l <"$1"; }
# Keeps the derivations on stdin that something must build: fixed-output ones
# are downloads, local-only ones are cheap config. Derivations with structured
# attributes keep theirs as JSON in __json.
builds() {
  xargs -r nix derivation show |
    jq -r 'to_entries[]
      | select(all(.value.outputs[]; .hash == null))
      | ((.value.env.__json | values | fromjson) // .value.env) as $attrs
      | select(($attrs.allowSubstitutes | IN("", false)) or ($attrs.preferLocalBuild | IN("1", true)) | not)
      | .key' |
    sort -u
}
# Records the laptop's derivations as handled, then ends the run.
finish() {
  step "$1"
  mkdir -p "$state"
  { echo "$self"; cat "$tmp/drvs"; } >"$state/drvs"
  exit 0
}

step "Evaluating nixos-laptop"
toplevel=$(nix eval --raw "$system.config.system.build.toplevel.drvPath")

# Derivations the last completed run of this script already saw are pushed or
# skipped on purpose, so the slow steps below only run when a new one needs
# building.
state=${XDG_STATE_HOME:-$HOME/.local/state}/push-laptop-cache
self=$(realpath "$0")
nix-store --query --requisites "$toplevel" | grep '\.drv$' | sort >"$tmp/drvs"
if [[ -f $state/drvs && $(head -n 1 "$state/drvs") == "$self" ]]; then
  tail -n +2 "$state/drvs" | comm -13 - "$tmp/drvs" | builds >"$tmp/new"
  if [[ ! -s $tmp/new ]]; then
    finish "Nothing new since the last run"
  fi
  info "$(count "$tmp/new") derivations to build are new since the last run"
fi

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
# Nix remembers found paths for 30 days, so paths since deleted from a cache
# would still count as cached without the zero TTL.
if ! nix build --dry-run --option narinfo-cache-positive-ttl 0 --store "$tmp/store" "$toplevel^*" 2>"$tmp/dry-run"; then
  cat "$tmp/dry-run" >&2
  exit 1
fi
sed -n '/will be built:/,/will be fetched/p' "$tmp/dry-run" | { grep -oP '/nix/store/\S+\.drv' || true; } | sort -u >"$tmp/missing"
if [[ ! -s $tmp/missing ]]; then
  finish "Nothing to push"
fi
info "$(count "$tmp/missing") derivations have no cached output"

builds <"$tmp/missing" >"$tmp/builds"
info "$(($(count "$tmp/missing") - $(count "$tmp/builds"))) of them are downloads or local-only config, skipped"

if [[ -s $tmp/unfree ]]; then
  xargs -a "$tmp/unfree" nix-store --query --referrers-closure | sort -u >"$tmp/uses-unfree"
else
  : >"$tmp/uses-unfree"
fi
comm -23 "$tmp/builds" "$tmp/uses-unfree" >"$tmp/free-builds"
info "$(($(count "$tmp/builds") - $(count "$tmp/free-builds"))) are built from sources that may not be redistributed, skipped"
if [[ ! -s $tmp/free-builds ]]; then
  finish "Nothing to push"
fi

# Only outputs some laptop derivation takes as input, so debug outputs and the
# like stay out.
nix derivation show -r "$toplevel" |
  jq -r '.[].inputDrvs | to_entries[] | "\(.key) \(.value.outputs[])"' | sort -u >"$tmp/used"
awk 'NR == FNR { build[$1] = 1; next }
  $1 in build { outs[$1] = (($1 in outs) ? outs[$1] "," : "") $2 }
  END { for (drv in outs) print drv "^" outs[drv] }' "$tmp/free-builds" "$tmp/used" >"$tmp/targets"

if [[ ! -s $tmp/targets ]]; then
  finish "Nothing to push"
fi

step "Building $(count "$tmp/targets") derivations"
info "for the $(tr ',' '\n' <"$tmp/targets" | wc -l) outputs the laptop uses"
# nom from PATH, like the flake-update alias, so Tern draws the build as a card.
xargs -a "$tmp/targets" nom build --no-link --print-out-paths | sort -u >"$tmp/outputs"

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

step "Leaving out outputs that built in under ${min_build_seconds}s or only unpack"
# A build runs from its log's creation to its output's registration. Without a
# log or its creation time the duration is unknown, so the output stays in.
# cachix still uploads a skipped output when a pushed one refers to it.
xargs -r -a "$tmp/push" nix path-info --json |
  jq -r '.[] | "\(.path) \(.deriver) \(.registrationTime) \(.narSize)"' |
  while read -r path deriver registered size; do
    drv=${deriver##*/}
    started=$(stat -c %W "/nix/var/log/nix/drvs/${drv:0:2}/${drv:2}.bz2" 2>/dev/null || echo 0)
    seconds=$((registered - started))
    if ((started == 0 || seconds < 0)) ||
      ((seconds >= min_build_seconds && size <= seconds * max_bytes_per_second)); then
      echo "$path"
    fi
  done >"$tmp/slow"
info "$(($(count "$tmp/push") - $(count "$tmp/slow"))) are quick for the laptop to build, skipped"
if [[ ! -s $tmp/slow ]]; then
  finish "Nothing to push"
fi

step "Pushing $(count "$tmp/slow") outputs to $cache"
cachix push "$cache" <"$tmp/slow"
finish "Done"
