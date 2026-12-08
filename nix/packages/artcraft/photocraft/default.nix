{
  fetchurl,
  callPackage,
}:

let
  version = "0.24.3";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/photocraft/releases/download/v${version}/photocraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-uDRL18e5j9s841iulzs5q9Mdp+lECJRqYi5ynDsqblc=";
  };

  description = "Open-source, clean-room reimplementation of Adobe Photoshop";
  name = "photocraft";
}
