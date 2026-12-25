_:

final: prev: {
  # gnustep-base 1.29.0 fails to configure and compile under Clang >= 22
  # (https://github.com/NixOS/nixpkgs/issues/607173).
  # shortcut: checks version, compiler major, patch count, postPatch and configureFlags; recheck if nixpkgs fixes it via another attribute
  gnustep-base =
    assert final.lib.assertMsg (
      prev.gnustep-base.version == "1.29.0"
      && final.lib.versionAtLeast prev.gnustep-base.stdenv.cc.version "22"
      && builtins.length (prev.gnustep-base.patches or [ ]) == 4
      && (prev.gnustep-base.postPatch or null) == null
      && (prev.gnustep-base.configureFlags or [ ]) == [ ]
    ) "nixpkgs updated or fixed gnustep-base (issue #607173), delete nix/overlays/gnustep-base";
    prev.gnustep-base.override {
      clangStdenv = final.llvmPackages_21.stdenv;
    };
}
