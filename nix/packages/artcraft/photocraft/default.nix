{
  fetchurl,
  callPackage,
}:

let
  version = "0.24.4";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/photocraft/releases/download/v${version}/photocraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-/MrB2ksEp+hRsgWo2rPAt+X/htvqLZqU82H+7biMWXM=";
  };

  description = "Open-source, clean-room reimplementation of Adobe Photoshop";
  name = "photocraft";
}
