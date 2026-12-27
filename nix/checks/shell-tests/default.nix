{
  lib,
  pkgs,
  inputs,
  linkFarm,
  runCommand,
  runtimeShell,
}:

let
  # The packages after -p in a test's `#!nix-shell` line. The check provides them because
  # nix-shell itself cannot fetch anything in the sandbox.
  packagesOf =
    file:
    let
      index = lib.lists.findFirstIndex (word: word == "-p") (lib.length words) words;
      shebang = lib.findFirst (lib.hasPrefix "#!nix-shell ") "" (
        lib.splitString "\n" (builtins.readFile file)
      );
      words = lib.filter (word: word != "") (lib.splitString " " shebang);
    in
    map (name: lib.getAttrFromPath (lib.splitString "." name) pkgs) (lib.drop (index + 1) words);
  # A path rather than a string, so that interpolating a folder below it copies that folder alone.
  root = /. + builtins.unsafeDiscardStringContext inputs.self;
  # A test sees only a copy of its own folder, so that no other change to the flake reruns it.
  runTest =
    file:
    runCommand (lib.removeSuffix ".sh" (baseNameOf file))
      {
        NIXPKGS = inputs.nixpkgs;
        nativeBuildInputs = packagesOf file;
      }
      ''
        cp -r --no-preserve=mode ${dirOf file} tests
        # The fakes that a test writes need an interpreter that the sandbox has.
        sed -i 's|^#!/usr/bin/env bash|#!${runtimeShell}|' tests/*.sh
        bash tests/${baseNameOf file}
        touch $out
      '';
in

# Runs every *-test.sh in the repo, each as its own derivation.
linkFarm "shell-tests" (
  map (file: {
    name = lib.removePrefix "${toString root}/" (toString file);
    path = runTest file;
  }) (lib.filter (file: lib.hasSuffix "-test.sh" file) (lib.filesystem.listFilesRecursive root))
)
