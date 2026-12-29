final: prev: {
  sccache =
    assert final.lib.assertMsg
      (final.lib.hasInfix "compiler-bindir" (final.cudaPackages.cuda_nvcc.postInstall or ""))
      "nixpkgs cuda_nvcc no longer writes compiler-bindir to nvcc.profile; delete nix/overlays/sccache.nix";
    prev.sccache.overrideAttrs (oldAttrs: {
      # nixpkgs appends a lowercase `compiler-bindir = …` line to `nvcc.profile`,
      # which `nvcc --dryrun` echoes as `compiler-bindir=…`. sccache's env regex
      # only accepts `[_A-Z]+` keys, so that line is parsed as a subcommand and
      # sccache fails with "cannot find binary path".
      postPatch = (oldAttrs.postPatch or "") + ''
        substituteInPlace src/compiler/nvcc.rs \
          --replace-fail 'r"^([_A-Z]+)=(.*)$"' 'r"^([\w.-]+)=(.*)$"'
      '';
    });
}
