final: prev: {
  # 26.10 reads `BitStream_Fast::BufferUnderRun` as a field, but it is a method
  # in libzen 0.4.42, so the build fails.
  libmediainfo =
    assert final.lib.assertMsg (
      prev.libmediainfo.version == "26.10"
    ) "nixpkgs updated libmediainfo, delete nix/overlays/libmediainfo.nix";
    prev.libmediainfo.overrideAttrs (
      finalAttrs: _: {
        version = "26.12";

        src = final.fetchurl {
          url = "https://mediaarea.net/download/source/libmediainfo/${finalAttrs.version}/libmediainfo_${finalAttrs.version}.tar.xz";
          hash = "sha256-nSQMi1X6VYHquO90It+mDTgMVfJQPHk/tFO7ayqIQTo=";
        };
      }
    );
}
