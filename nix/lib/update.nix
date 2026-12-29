{
  lib,
  pkgs,
  localOverlays,
  self,
}:

let
  cmdOf = u: lib.toList (if builtins.isAttrs u && u ? command then u.command else u);
  fromCustom = lib.filterAttrs (_: p: p ? updateScript) pkgs.custom;
  # Only run overlay updateScripts that point into this repo, not nixpkgs' own.
  fromOverlays =
    let
      overlaidNames = builtins.concatMap (o: builtins.attrNames (o pkgs pkgs)) (
        builtins.attrValues localOverlays
      );
      selfPrefix = toString self;
    in
    lib.filterAttrs (
      _: p:
      let
        head = builtins.head (cmdOf p.updateScript);
      in
      lib.isDerivation p
      && p ? updateScript
      && (builtins.isPath head || builtins.isString head)
      && lib.hasPrefix selfPrefix (toString head)
    ) (lib.genAttrs overlaidNames (name: pkgs.${name} or null));
  script = pkgs.writeShellScriptBin "update-packages" ''
    set -euo pipefail

    repo_root=''${NH_FLAKE:-}
    if [[ ! -d "$repo_root/nix/packages" ]]; then
      repo_root=$(git rev-parse --show-toplevel 2>/dev/null || true)
    fi
    if [[ ! -d "$repo_root/nix/packages" ]]; then
      echo "error: cannot find the dotfiles repo (set NH_FLAKE)" >&2
      exit 1
    fi

    run_one() {
      echo "==> Updating $1..."
      case "$1" in
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (
            name: cmd: "      ${lib.escapeShellArg name}) (cd \"$repo_root\" && ${lib.escapeShellArgs cmd}) ;;"
          ) updaters
        )}
        *)
          echo "error: unknown package '$1' (available: ${lib.concatStringsSep " " (builtins.attrNames updaters)})" >&2
          return 1
          ;;
      esac
    }

    targets=("$@")
    if (( ''${#targets[@]} == 0 )); then
      targets=(${lib.escapeShellArgs (builtins.attrNames updaters)})
    fi

    exit_code=0
    for name in "''${targets[@]}"; do
      if ! run_one "$name"; then
        echo "    FAILED: $name"
        exit_code=1
      fi
    done

    exit "$exit_code"
  '';
  updaters = lib.mapAttrs (_: p: cmdOf p.updateScript) (fromCustom // fromOverlays);
in
{
  type = "app";
  program = "${script}/bin/update-packages";
}
