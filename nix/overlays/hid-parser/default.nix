_:

_: prev: {
  # hid-parser 0.1.0 requires flit-core < 4, which nixpkgs no longer defaults to
  # (https://github.com/NixOS/nixpkgs/pull/607160).
  # shortcut: checks version, build-system and postPatch; recheck if nixpkgs fixes it via another attribute
  pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
    (pyFinal: pyPrev: {
      hid-parser =
        assert prev.lib.assertMsg (
          pyPrev.hid-parser.version == "0.1.0"
          && builtins.elem pyFinal.flit-core pyPrev.hid-parser.build-system
          && (pyPrev.hid-parser.postPatch or null) == null
        ) "nixpkgs updated or fixed hid-parser (PR #607160), delete nix/overlays/hid-parser";
        pyPrev.hid-parser.override { flit-core = pyFinal.flit-core_3; };
    })
  ];
}
