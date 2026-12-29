{
  lib,
  fetchurl,
  appimageTools,
}:

appimageTools.wrapType2 rec {
  pname = "lathe";
  version = "1.32.0";

  src = fetchurl {
    url = "https://github.com/paterschris/lathe/releases/download/v${version}/Lathe-${version}-x86_64-linux.AppImage";
    hash = "sha256-CKLHLRA3bTm6tcbOt3biOaUyNag+sr2xN5IGQ4s9cg8=";
  };

  # Same as nixpkgs' zed-editor-fhs: xdg-open and the portals read /etc/xdg.
  extraBwrapArgs = [ "--ro-bind-try /etc/xdg/ /etc/xdg/" ];

  extraInstallCommands =
    let
      extracted = appimageTools.extract { inherit pname src version; };
    in
    ''
      install -Dm444 -t $out/share/applications ${extracted}/share/applications/*.desktop
      cp -r ${extracted}/share/icons $out/share/
    '';

  passthru.updateScript = [
    ../lib/update-github-release.sh
    "lathe"
    "paterschris/lathe"
    "hash=src"
  ];

  meta = {
    description = "Zed fork with extra git tooling, a merge editor and in-editor PR review";
    homepage = "https://github.com/paterschris/lathe";
    license = lib.licenses.gpl3Plus;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "lathe";
  };
}
