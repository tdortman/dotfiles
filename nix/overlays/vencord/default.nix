final: prev:
let
  version = "1.15.23";
in
{
  vencord =
    assert prev.lib.assertMsg (prev.lib.versionOlder final.master.vencord.version version)
      "nixpkgs-master updated vencord to ${final.master.vencord.version}; drop the version/src/pnpmDeps pin in nix/overlays/vencord/default.nix";
    final.master.vencord.overrideAttrs (
      finalAttrs: prevAttrs: {
        inherit version;

        src = prev.fetchFromGitHub {
          owner = "Vendicated";
          repo = "Vencord";
          tag = "v${finalAttrs.version}";
          hash = "sha256-u4g3J+6Vkg1vywy0qDB98pjQSIYHb4l9XMlrLAjy8Do=";
        };

        passthru = (prevAttrs.passthru or { }) // {
          updateScript = [
            ../../lib/update-github-release.sh
            "--tag"
            "v([0-9]+(\\.[0-9]+)*)"
            "vencord"
            "Vendicated/Vencord"
            "hash=src"
            "outputHash=pnpmDeps"
          ];
        };

        # nixpkgs' fetcher follows the src above with the pnpm it builds with.
        # Only the patch and the hash differ.
        pnpmDeps = prevAttrs.pnpmDeps.overrideAttrs {
          inherit (finalAttrs) postPatch;
          outputHash = "sha256-KCUpJwvVGvNsPKuIyDbv00mByOezZtI0CMVdfNUORB4=";
        };

        # pnpm reads `:peer` override selectors from 12.17.0 on, and nixpkgs'
        # pnpm_12 is older and refuses the workspace over this one.
        postPatch =
          assert prev.lib.assertMsg (prev.lib.versionOlder final.master.pnpm_12.version "12.17.0")
            "vencord: nixpkgs' pnpm_12 reads `:peer` override selectors now, so remove the postPatch that strips the override";
          ''
            substituteInPlace pnpm-workspace.yaml \
              --replace-fail $'overrides:\n    "eslint:peer": "-"\n' ""
            substituteInPlace pnpm-lock.yaml \
              --replace-fail $'overrides:\n  eslint:peer: \'-\'\n\n' ""
          '';

        preBuild = ''
          mkdir -p src/userplugins
          cp -r ${./plugins}/*/ src/userplugins/
        '';
      }
    );

  # inherit (final.master) vencord;
}
