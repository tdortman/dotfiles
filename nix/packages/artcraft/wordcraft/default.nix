{
  fetchurl,
  callPackage,
}:

let
  version = "0.21.0";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/wordcraft/releases/download/v${version}/wordcraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-wlKKkqGO7Te9GUOTI8+G+2fQUIi1ye+SWlEFwum13ec=";
  };

  description = "Open-source, clean-room reimplementation of Microsoft Word";
  name = "wordcraft";
}
