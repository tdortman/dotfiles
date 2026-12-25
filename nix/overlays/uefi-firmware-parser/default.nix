_:

final: prev: {
  # nixpkgs overrides `pname` to `uefi-firmware-parser` after
  # `toPythonApplication python3Packages.uefi-firmware`, so
  # `pythonMetadataCheckHook` fails looking up `uefi-firmware-parser` against
  # the `uefi_firmware` dist-info.
  # shortcut: spots fixes that change `pname`, set `dontCheckPythonMetadata`, or drop `pythonMetadataCheckHook`; recheck if nixpkgs fixes the hook to read another attribute
  uefi-firmware-parser =
    assert final.lib.assertMsg
      (
        prev.uefi-firmware-parser.pname == "uefi-firmware-parser"
        && !(prev.uefi-firmware-parser.dontCheckPythonMetadata or false)
        && builtins.any (input: (input.name or "") == "python-metadata-check-hook.sh") (
          prev.uefi-firmware-parser.nativeBuildInputs or [ ]
        )
      )
      "nixpkgs fixed uefi-firmware-parser's Python metadata check, delete nix/overlays/uefi-firmware-parser";
    prev.uefi-firmware-parser.overrideAttrs {
      dontCheckPythonMetadata = true;
    };
}
