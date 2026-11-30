{
  fetchurl,
  callPackage,
}:

let
  version = "0.23.0";
in
callPackage ../craft-app.nix {
  inherit version;

  src = fetchurl {
    url = "https://github.com/storytold/pdfcraft/releases/download/v${version}/pdfcraft-${version}-linux-x86_64.tar.gz";
    hash = "sha256-Tt49vJZct8elE5KoOM7wVR8XN7HYpLkY5tG72IN05Lw=";
  };

  description = "Open-source, clean-room reimplementation of Adobe Acrobat";
  name = "pdfcraft";
}
