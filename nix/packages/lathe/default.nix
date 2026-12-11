{
  lib,
  fetchurl,
  appimageTools,
}:

appimageTools.wrapType2 rec {
  pname = "lathe";
  version = "1.29.0-beta";

  # Beta releases are tagged v<version>-beta, but their assets carry the bare version.
  src = fetchurl {
    url = "https://github.com/paterschris/lathe/releases/download/v${version}/Lathe-${lib.removeSuffix "-beta" version}-x86_64-linux.AppImage";
    hash = "sha256-7g+OGYjCMS8ZCJUnOy2B8VSNKVvcLdyjQJZ7IrW4Fuk=";
  };

  # Same as nixpkgs' zed-editor-fhs: xdg-open and the portals read /etc/xdg.
  extraBwrapArgs = [ "--ro-bind-try /etc/xdg/ /etc/xdg/" ];

  extraInstallCommands =
    let
      extracted = appimageTools.extract { inherit pname src version; };
    in
    ''
      # Betas ship dev.lathe.lathe-Beta.desktop, stable releases dev.lathe.lathe.desktop.
      install -Dm444 -t $out/share/applications ${extracted}/share/applications/*.desktop
      cp -r ${extracted}/share/icons $out/share/
    '';

  meta = {
    description = "Zed fork with extra git tooling, a merge editor and in-editor PR review";
    homepage = "https://github.com/paterschris/lathe";
    license = lib.licenses.gpl3Plus;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "lathe";
  };
}
