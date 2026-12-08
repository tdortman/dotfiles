{
  fetchurl,
  callPackage,
}:

let
  version = "0.20.2";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/wordcraft/releases/download/v${version}/wordcraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-kAUsM7GL7fu7HHZ7GiqWIb4hCu+hOATyyliVkbZZM5o=";
  };

  description = "Open-source, clean-room reimplementation of Microsoft Word";
  name = "wordcraft";
}
