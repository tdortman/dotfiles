{ inputs, ... }:

final: prev:
let
  # Hydra fails to build this output (testEncryptionRoundtrip_PDF_2_0,
  # https://hydra.nixos.org/build/358823787), so take the cached build of the
  # same version from the pinned nixpkgs-libreoffice input.
  brokenOutPath = "/nix/store/33ycd37i4i1ss9g6m1y5yxiinvxw3da2-libreoffice-26.8.3.1";
  cached =
    inputs.nixpkgs-libreoffice.legacyPackages.${final.stdenv.hostPlatform.system}.libreoffice-qt;
in
{
  # KDE Fusion (KF6) VCL plugin, running through XCB/XWayland instead of the
  # Qt Wayland plugin. `libreoffice-qt6` is an alias of this attribute, so
  # both names resolve to the wrapped build.
  libreoffice-qt =
    assert final.lib.assertMsg (prev.libreoffice-qt.unwrapped.outPath == brokenOutPath) ''
      nixpkgs rebuilt libreoffice-qt: ${prev.libreoffice-qt.unwrapped.outPath}
      If cache.nixos.org has it, use prev.libreoffice-qt again in nix/overlays/libreoffice and drop the nixpkgs-libreoffice input.
      If Hydra still fails to build it, update brokenOutPath.'';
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
