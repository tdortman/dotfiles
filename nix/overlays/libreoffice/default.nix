{ inputs, ... }:

final: prev:
let
  # Hydra fails to build the Qt variant from nixos-unstable
  # (testEncryptionRoundtrip_PDF_2_0, https://hydra.nixos.org/build/358823787),
  # so take the cached build of the same version from nixpkgs-flox.
  # shortcut: only a version bump or both inputs agreeing trips the assertion; recheck if Hydra builds 26.8.3.1 again
  cached = inputs.nixpkgs-flox.legacyPackages.${final.stdenv.hostPlatform.system}.libreoffice-qt;
in
{
  # KDE Fusion (KF6) VCL plugin, running through XCB/XWayland instead of the
  # Qt Wayland plugin. `libreoffice-qt6` is an alias of this attribute, so
  # both names resolve to the wrapped build.
  libreoffice-qt =
    assert final.lib.assertMsg (
      prev.libreoffice-qt.unwrapped.version == "26.8.3.1"
      && prev.libreoffice-qt.unwrapped.outPath != cached.unwrapped.outPath
    ) "nixpkgs updated libreoffice-qt, use prev.libreoffice-qt again in nix/overlays/libreoffice";
    cached.override {
      extraMakeWrapperArgs = [
        "--set"
        "QT_QPA_PLATFORM"
        "xcb"
        "--set"
        "SAL_USE_VCLPLUGIN"
        "kf6"
      ];
    };
}
