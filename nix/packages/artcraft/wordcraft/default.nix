{
  fetchurl,
  callPackage,
}:

let
  version = "0.20.1";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/wordcraft/releases/download/v${version}/wordcraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-NG7zlE8jh4Ovuv9etPSM2hoBokKVBbO0EEpbQO64z7I=";
  };

  description = "Open-source, clean-room reimplementation of Microsoft Word";
  name = "wordcraft";
}
