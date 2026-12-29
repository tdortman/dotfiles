{
  lib,
  callPackage,
  symlinkJoin,
}:

let
  apps = lib.concatMapAttrs (
    name: type:
    if type == "regular" && lib.hasSuffix ".nix" name then
      { ${lib.removeSuffix ".nix" name} = callPackage (./apps + "/${name}") { }; }
    else
      { }
  ) (builtins.readDir ./apps);
in
symlinkJoin {
  name = "artcraft";
  paths = builtins.attrValues apps;

  passthru = apps // {
    updateScript = [ ./update.sh ];
  };

  meta = {
    description = "The ArtCraft suite";
    homepage = "https://getartcraft.com/apps";
    platforms = [ "x86_64-linux" ];
  };
}
