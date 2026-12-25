_:

final: prev: {
  # Python's docs name their search scorer by a path from `Doc`, and Sphinx
  # reads it from the working directory, which nixpkgs leaves at the source root.
  # shortcut: checks version, sphinxRoot and postPatch; recheck if nixpkgs fixes it via another attribute
  python314 = prev.python314.overrideAttrs (oldAttrs: {
    passthru = oldAttrs.passthru // {
      doc =
        let
          inherit (oldAttrs.passthru) doc;
        in
        assert final.lib.assertMsg (
          prev.python314.version == "3.14.11" && doc.sphinxRoot == "Doc" && !(doc ? postPatch)
        ) "nixpkgs updated or fixed the Python docs, delete nix/overlays/python-docs";
        doc.overrideAttrs { postPatch = "ln -s Doc/tools tools"; };
    };
  });
}
