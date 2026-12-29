final: prev: {
  btop =
    assert final.lib.assertMsg (prev.btop.version == "1.4.8")
      "nixpkgs updated btop to ${prev.btop.version}; check if btop-proc-stat-name-parse.patch (524f5fef) can be dropped in nix/overlays/btop/default.nix";
    prev.btop.overrideAttrs (oldAttrs: {
      patches = (oldAttrs.patches or [ ]) ++ [
        ./intel-discrete-pmu.patch
        ./intel-hwmon.patch
        ./intel-vram.patch
        ./gpu-metrics-display.patch
        ./intel-extra-sensors.patch
        ./nvidia-sensors.patch

        # Parse /proc/<pid>/stat after the last ')' instead of reusing a space
        # count from comm cached on first sight. Processes that rename
        # themselves to a name with spaces otherwise show start time as RSS.
        (final.fetchpatch2 {
          hash = "sha256-hX3czKGRzJzdJv6nm9GzCMqiYWfrVCu/yUE0mMSbdfE=";
          includes = [ "src/*" ];
          name = "btop-proc-stat-name-parse.patch";
          url = "https://github.com/aristocratos/btop/commit/524f5fef4ce7251172561ad90aa3f1d1a23813a5.patch";
        })
      ];
    });
}
