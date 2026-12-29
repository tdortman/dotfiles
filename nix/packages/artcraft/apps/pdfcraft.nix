{
  fetchurl,
  callPackage,
}:

let
  version = "0.23.2";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/pdfcraft/releases/download/v${version}/pdfcraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-gihdRb2cpFCsRTEyjUW7JfGmBjzpqO8+gMp2V46khX4=";
  };

  description = "Open-source, clean-room reimplementation of Adobe Acrobat";
  name = "pdfcraft";
}
