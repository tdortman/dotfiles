{
  fetchurl,
  callPackage,
}:

let
  version = "0.24.2";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/photocraft/releases/download/v${version}/photocraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-7E3Q1Rq76Jkhzupa935tFPF5nsusCB3zDQ60NnChJ2s=";
  };

  description = "Open-source, clean-room reimplementation of Adobe Photoshop";
  name = "photocraft";
}
