{
  fetchurl,
  callPackage,
}:

let
  version = "0.25.0";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/photocraft/releases/download/v${version}/photocraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-P6L9K9YbntdwOyp/q/f+N009vyMYOI/PMGBdB2OSA4w=";
  };

  description = "Open-source, clean-room reimplementation of Adobe Photoshop";
  name = "photocraft";
}
