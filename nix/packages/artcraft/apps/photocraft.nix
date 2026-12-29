{
  fetchurl,
  callPackage,
}:

let
  version = "0.24.6";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/photocraft/releases/download/v${version}/photocraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-tP4llN8UgaPCQ0js+qsmEehZT3Vzc7cJdfWAJjWieFk=";
  };

  description = "Open-source, clean-room reimplementation of Adobe Photoshop";
  name = "photocraft";
}
