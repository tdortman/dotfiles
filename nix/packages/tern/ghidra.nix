{
  lib,
  fetchurl,
  ghidra-bin,
  unzip,
}:

let
  # update.sh records the release Tern's disassembler worker is verified against.
  pin = lib.importJSON ./ghidra.json;
in
ghidra-bin.overrideAttrs (old: {
  inherit (pin) version;
  src = fetchurl { inherit (pin) hash url; };
  nativeBuildInputs = old.nativeBuildInputs ++ [ unzip ];
})
