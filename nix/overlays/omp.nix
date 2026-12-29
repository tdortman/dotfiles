{ inputs, ... }:

final: _: {
  omp =
    (inputs.omp.packages.${final.stdenv.hostPlatform.system}.default.override {
      withWaylandScreencast = true;
    }).overrideAttrs
      (oldAttrs: {
        # Upstream's installPhase runs no hooks, so postInstall would be ignored.
        installPhase =
          assert final.lib.assertMsg
            (!(final.lib.hasInfix "installShellCompletion" (oldAttrs.installPhase or "")))
            "upstream omp now installs shell completions; drop the installPhase override in nix/overlays/omp.nix";
          oldAttrs.installPhase
          + ''
            for shell in bash fish zsh; do
              HOME="$TMPDIR" "$out/bin/omp" completions "$shell" > "omp.$shell"
            done
            installShellCompletion --cmd omp --bash omp.bash --fish omp.fish --zsh omp.zsh
          '';

        nativeBuildInputs = oldAttrs.nativeBuildInputs ++ [ final.installShellFiles ];
      });
}
