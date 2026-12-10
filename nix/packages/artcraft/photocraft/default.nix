{
  fetchurl,
  callPackage,
}:

let
  version = "0.24.5";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/photocraft/releases/download/v${version}/photocraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-t2l/nto/1A6vg08y7qDiSaDQFh4OUHro177ka9fceBU=";
  };

  description = "Open-source, clean-room reimplementation of Adobe Photoshop";
  name = "photocraft";
}
