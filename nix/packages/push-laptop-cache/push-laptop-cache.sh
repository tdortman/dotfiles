# shellcheck shell=bash
# Builds what nixos-laptop would otherwise compile and pushes it to the public
# tdortman Cachix cache. Only outputs the laptop would fetch and that take a
# while to build go up. It leaves out unfree packages whose license forbids
# redistribution, repackaged upstream binaries, check results, and anything whose closure needs a path cache.nixos.org does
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
# Prints the derivations in the `nix derivation show` JSON on stdin that
# something must build: fixed-output ones are downloads, local-only ones are
# cheap config. Derivations with structured attributes keep theirs as JSON in
# __json.
builds() {
  jq -r 'to_entries[]
    | select(all(.value.outputs[]; .hash == null))
    | ((.value.env.__json | values | fromjson) // .value.env) as $attrs
    | select(($attrs.allowSubstitutes | IN("", false)) or ($attrs.preferLocalBuild | IN("1", true)) | not)
    | .key' |
    sort -u
}
# Prints the store paths on stdin that at least one of the binary caches given
# as arguments serves. Any answer but 200, network errors included, counts as
# not served.
served() {
  sort -u >"$tmp/query"
  if [[ ! -s $tmp/query ]]; then
    return
  fi
  for url in "$@"; do
    url=${url%%\?*}
    sed -nE "s#^/nix/store/([a-z0-9]{32})-.*#url = \"${url%/}/\1.narinfo\"\noutput = \"/dev/null\"#p" "$tmp/query"
  done >"$tmp/narinfo-urls"
  curl -sI --parallel --parallel-max 32 -K "$tmp/narinfo-urls" -w '%{http_code} %{url}\n' |
    awk '$1 == 200 { n = split($2, part, "/"); sub(/\.narinfo$/, "", part[n]); print "/nix/store/" part[n] "-" }' \
      >"$tmp/served-hashes"
  grep -F -f "$tmp/served-hashes" "$tmp/query" || true
}
# Lists in $tmp/skipped the derivations built from sources whose license forbids
# redistribution, those that repackage an upstream binary, and their outputs.
# This evaluates the laptop a second time, so it only runs when a step needs it.
trace_skipped() {
  step "Tracing unfree and binary sources"
  # --impure: pure evaluation cannot import the tracer from the store.
  if ! traces=$(nix eval --impure --raw "$system" --apply "import $SKIPPED_SOURCES" 2>&1 >/dev/null); then
    echo "$traces" >&2
    exit 1
  fi
  { grep -oP '^trace: unfree-src \K/nix/store/\S+\.drv' <<<"$traces" || true; } | sort -u >"$tmp/unfree"
  { grep -oP '^trace: binary-src \K/nix/store/\S+\.drv' <<<"$traces" || true; } | sort -u >"$tmp/binary"
  info "$(count "$tmp/unfree") sources may not be redistributed, $(count "$tmp/binary") are upstream binaries"
  # Everything built on an unfree source holds parts of it. A binary only rules
  # out the derivations that take it as a source, not what depends on those.
  {
    xargs -r -a "$tmp/unfree" nix-store --query --referrers-closure
    xargs -r -a "$tmp/binary" nix-store --query --referrers
  } | sort -u >"$tmp/skipped-drvs"
  { cat "$tmp/skipped-drvs"; xargs -r -a "$tmp/skipped-drvs" nix-store --query --outputs; } | sort -u >"$tmp/skipped"
}
# Prints the outputs in $tmp/slow that the laptop would fetch. $tmp/new.json
# holds the derivations it may have to build and $tmp/new-served their outputs a
# cache serves. An input whose used outputs are all served or pushed is fetched,
# so its own inputs are not needed to build it.
fetched() {
  jq -r --arg top "$toplevel" --rawfile served "$tmp/new-served" --rawfile push "$tmp/slow" '
    . as $drvs
    | ($push | split("\n") | INDEX(.)) as $push
    | ($served | split("\n") | INDEX(.)) as $served
    | {todo: [$top], seen: {}, fetched: {}}
    | until(.todo == [];
        .todo[0] as $drv
        | .todo |= .[1:]
        | if .seen[$drv] then . else
            .seen[$drv] = true
            | reduce ($drvs[$drv].inputDrvs // {} | to_entries[] | select($drvs[.key])) as $in (.;
                [$drvs[$in.key].outputs[$in.value.outputs[]].path] as $paths
                | .fetched += ($paths | map(select($push[.])) | INDEX(.))
                | if all($paths[]; $push[.] or $served[.]) then . else .todo += [$in.key] end)
          end)
    | .fetched | keys[]' "$tmp/new.json"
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

state=${XDG_STATE_HOME:-$HOME/.local/state}/push-laptop-cache
self=$(realpath "$0")
nix-store --query --requisites "$toplevel" | grep '\.drv$' | sort >"$tmp/drvs"
if [[ -f $state/drvs && $(head -n 1 "$state/drvs") == "$self" ]]; then
  # The last completed run of this script pushed or skipped the other
  # derivations on purpose, so only the new ones are checked. Anything that
  # depends on a new derivation is new itself.
  tail -n +2 "$state/drvs" | comm -13 - "$tmp/drvs" | xargs -r nix derivation show | jq -s 'add // {}' >"$tmp/new.json"
  builds <"$tmp/new.json" >"$tmp/new"
  if [[ ! -s $tmp/new ]]; then
    finish "Nothing new since the last run"
  fi
  info "$(count "$tmp/new") derivations to build are new since the last run"

  step "Asking the caches for their outputs"
  jq -r --rawfile buildable "$tmp/new" '($buildable | split("\n") | INDEX(.)) as $buildable
    | to_entries[] | select($buildable[.key]) | .value.outputs[].path' "$tmp/new.json" >"$tmp/new-outputs"
  read -ra substituters <<<"$(nix config show substituters)"
  served "${substituters[@]}" <"$tmp/new-outputs" >"$tmp/new-served"
  # Nix fetches a cached output instead of building its inputs, so the walk
  # from the toplevel follows inputs only through derivations it builds:
  # local-only ones and those with a wanted output no cache serves. Downloads
  # end the walk.
  jq -r --arg top "$toplevel" --rawfile served "$tmp/new-served" --rawfile buildable "$tmp/new" '
    . as $drvs
    | ($served | split("\n") | INDEX(.)) as $served
    | ($buildable | split("\n") | INDEX(.)) as $buildable
    | {todo: [$top], built: {}}
    | until(.todo == [];
        .todo[0] as $drv
        | .todo |= .[1:]
        | if .built[$drv] then . else
            .built[$drv] = true
            | .todo += [$drvs[$drv].inputDrvs | to_entries[]
                | .key as $in
                | select($drvs[$in])
                | select(if $buildable[$in] then any(.value.outputs[]; $served[$drvs[$in].outputs[.].path] | not)
                    else all($drvs[$in].outputs[]; .hash == null) end)
                | $in]
          end)
    | .built | keys[] | select($buildable[.])' "$tmp/new.json" >"$tmp/builds"
  info "$(($(count "$tmp/new") - $(count "$tmp/builds"))) of them are cached or only feed cached outputs, skipped"
else
  step "Copying the laptop's derivations into a scratch store"
  # A dry run against an empty store lists every derivation the laptop could
  # not substitute, including those already built here.
  nom copy --no-check-sigs --derivation --to "$tmp/store" "$toplevel"

  step "Asking the caches what they already have"
  # Plain nix: the "will be built" list is read from its stderr, which nom
  # replaces. Nix remembers found paths for 30 days, so paths since deleted
  # from a cache would still count as cached without the zero TTL.
  if ! nix build --dry-run --option narinfo-cache-positive-ttl 0 --store "$tmp/store" "$toplevel^*" 2>"$tmp/dry-run"; then
    cat "$tmp/dry-run" >&2
    exit 1
  fi
  sed -n '/will be built:/,/will be fetched/p' "$tmp/dry-run" | { grep -oP '/nix/store/\S+\.drv' || true; } | sort -u >"$tmp/missing"
  info "$(count "$tmp/missing") derivations have no cached output"
  xargs -r -a "$tmp/missing" nix derivation show | jq -s 'add // {}' >"$tmp/new.json"
  : >"$tmp/new-served"
  builds <"$tmp/new.json" >"$tmp/builds"
  info "$(($(count "$tmp/missing") - $(count "$tmp/builds"))) of them are downloads or local-only config, skipped"
fi
if [[ ! -s $tmp/builds ]]; then
  finish "Nothing to push"
fi

# Only outputs some laptop derivation takes as input, so debug outputs and the
# like stay out.
xargs -a "$tmp/builds" nix-store --query --referrers | sort -u | comm -12 - "$tmp/drvs" |
  xargs -r nix derivation show |
  jq -r '.[].inputDrvs | to_entries[] | "\(.key) \(.value.outputs[])"' | sort -u >"$tmp/used"
awk 'NR == FNR { build[$1] = 1; next }
  $1 in build { outs[$1] = (($1 in outs) ? outs[$1] "," : "") $2 }
  END { for (drv in outs) print drv "^" outs[drv] }' "$tmp/builds" "$tmp/used" >"$tmp/targets"
if [[ ! -s $tmp/targets ]]; then
  finish "Nothing to push"
fi

# Builds of outputs that would be skipped for their sources would be wasted, so the
# trace runs first when something needs building. Otherwise it waits for the
# outputs left at the end, which are usually none.
if ! xargs -a "$tmp/targets" nix build --dry-run 2>"$tmp/build-plan"; then
  cat "$tmp/build-plan" >&2
  exit 1
fi
if grep -q 'will be built:' "$tmp/build-plan"; then
  trace_skipped
  awk -F '^' 'FILENAME == ARGV[1] { skipped[$1]; next } !($1 in skipped)' "$tmp/skipped" "$tmp/targets" >"$tmp/kept-targets"
  info "$(($(count "$tmp/targets") - $(count "$tmp/kept-targets"))) derivations are built from them, skipped"
  mv "$tmp/kept-targets" "$tmp/targets"
  if [[ ! -s $tmp/targets ]]; then
    finish "Nothing to push"
  fi
fi

step "Building $(count "$tmp/targets") derivations"
info "for the $(tr ',' '\n' <"$tmp/targets" | wc -l) outputs the laptop uses"
# nom from PATH, like the flake-update alias, so Tern draws the build as a card.
xargs -a "$tmp/targets" nom build --no-link --print-out-paths | sort -u >"$tmp/outputs"

# Drop outputs whose closure reaches a path neither cache.nixos.org nor this
# push provides: it comes from another cache, which may hold unfree builds.
step "Checking the outputs' dependencies against cache.nixos.org"
xargs -a "$tmp/outputs" nix path-info --json --recursive >"$tmp/closure.json"
jq -r '.[].path' "$tmp/closure.json" | sort | comm -23 - "$tmp/outputs" >"$tmp/deps"
served https://cache.nixos.org <"$tmp/deps" >"$tmp/upstream"
comm -23 "$tmp/deps" "$tmp/upstream" >"$tmp/foreign"
info "$(count "$tmp/foreign") of $(count "$tmp/deps") dependencies are not on cache.nixos.org"
if [[ -s $tmp/foreign ]]; then
  # Marks every path that refers to a marked one until nothing changes.
  jq -r '.[] | .path as $path | .references[] | "\($path) \(.)"' "$tmp/closure.json" |
    awk 'FILENAME == ARGV[1] { marked[$1]; next }
      { from[FNR] = $1; to[FNR] = $2; n = FNR }
      END {
        do {
          changed = 0
          for (i = 1; i <= n; i++) if ((to[i] in marked) && !(from[i] in marked)) { marked[from[i]]; changed = 1 }
        } while (changed)
        for (path in marked) print path
      }' "$tmp/foreign" - |
    sort | comm -12 - "$tmp/outputs" >"$tmp/needs-foreign"
  comm -23 "$tmp/outputs" "$tmp/needs-foreign" >"$tmp/push"
  info "$(count "$tmp/needs-foreign") outputs need paths only other caches serve, skipped"
else
  cp "$tmp/outputs" "$tmp/push"
fi

step "Leaving out check results and outputs that built in under ${min_build_seconds}s or only unpack"
# A build runs from its log's creation to its output's registration. Without a
# log or its creation time the duration is unknown, so the output stays in.
# A check leaves an empty file or directory, under 1 KiB as a NAR.
# cachix still uploads a skipped output when a pushed one refers to it.
xargs -r -a "$tmp/push" nix path-info --json |
  jq -r '.[] | "\(.path) \(.deriver) \(.registrationTime) \(.narSize)"' |
  while read -r path deriver registered size; do
    drv=${deriver##*/}
    started=$(stat -c %W "/nix/var/log/nix/drvs/${drv:0:2}/${drv:2}.bz2" 2>/dev/null || echo 0)
    seconds=$((registered - started))
    if ((size >= 1024)) && { ((started == 0 || seconds < 0)) ||
      ((seconds >= min_build_seconds && size <= seconds * max_bytes_per_second)); }; then
      echo "$path"
    fi
  done | sort >"$tmp/slow"
info "$(($(count "$tmp/push") - $(count "$tmp/slow"))) are check results or quick for the laptop to build, skipped"
if [[ ! -s $tmp/slow ]]; then
  finish "Nothing to push"
fi

if [[ ! -f $tmp/skipped ]]; then
  trace_skipped
  comm -23 "$tmp/slow" "$tmp/skipped" >"$tmp/kept"
  info "$(($(count "$tmp/slow") - $(count "$tmp/kept"))) outputs are built from them, skipped"
  mv "$tmp/kept" "$tmp/slow"
  if [[ ! -s $tmp/slow ]]; then
    finish "Nothing to push"
  fi
fi

fetched >"$tmp/fetched"
info "$(($(count "$tmp/slow") - $(count "$tmp/fetched"))) outputs only build pushed or cached ones, skipped"
mv "$tmp/fetched" "$tmp/slow"
if [[ ! -s $tmp/slow ]]; then
  finish "Nothing to push"
fi

step "Pushing $(count "$tmp/slow") outputs to $cache"
cachix push "$cache" <"$tmp/slow"
finish "Done"
