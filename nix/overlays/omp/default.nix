{ inputs, ... }:

final: _: {
  omp =
    (inputs.omp.packages.${final.stdenv.hostPlatform.system}.default.override {
      withWaylandScreencast = true;
    }).overrideAttrs
      (oldAttrs: {
        # Upstream's installPhase runs no hooks, so postInstall would be ignored.
        installPhase = oldAttrs.installPhase + ''
          for shell in bash fish zsh; do
            HOME="$TMPDIR" "$out/bin/omp" completions "$shell" > "omp.$shell"
          done
          installShellCompletion --cmd omp --bash omp.bash --fish omp.fish --zsh omp.zsh
        '';

        nativeBuildInputs = oldAttrs.nativeBuildInputs ++ [ final.installShellFiles ];
      });
}
