{
  lib,
  pkgs,
  emptyFile,
  inputs,
}:

# Forces evaluation of every workaround assertion (overlays, packages, flake
# config, and NixOS hosts) during `nix flake check`, so fixed upstream issues
# are flagged immediately without building anything.
let
  failedHostAssertions = lib.concatLists (
    lib.mapAttrsToList (
      host: cfg:
      map (a: "${host}: ${a.message}") (builtins.filter (a: !a.assertion) cfg.config.assertions)
    ) inputs.self.nixosConfigurations
  );
in
assert lib.assertMsg (builtins.any (d: (d.pname or "") == "olm") (
  pkgs.nheko.buildInputs or [ ]
)) "nheko no longer depends on olm; drop olm-3.2.16 from permittedInsecurePackages in flake.nix";
assert lib.assertMsg (failedHostAssertions == [ ]) (
  "Failed NixOS assertions:\n- " + lib.concatStringsSep "\n- " failedHostAssertions
);
lib.foldr builtins.seq emptyFile [
  pkgs.btop.name
  pkgs.custom.rea.drvPath
  pkgs.libmediainfo.name
  pkgs.omp.installPhase
  pkgs.python314.doc.name
  pkgs.sccache.name
  pkgs.vencord.postPatch
]
