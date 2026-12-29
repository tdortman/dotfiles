{
  inputs,
  root,
  system,
  homeModules ? [ ],
  nixosModules ? [ ],
  nixpkgsConfig ? { },
  overlays ? [ ],
  templates ? { },
}:

let
  inherit (inputs) nixpkgs self;
  inherit (nixpkgs) lib;
  allOverlays = overlays ++ builtins.attrValues localOverlays ++ [ customOverlay ];
  customOverlay =
    final: _:
    let
      custom = lib.fix (
        selfPkgs:
        lib.mapAttrs (
          _: path:
          lib.callPackageWith (
            final
            // {
              inherit inputs;
              custom = selfPkgs;
            }
          ) path { }
        ) packageFiles
      );
    in
    {
      inherit custom;
    };
  # Finds `<name>.nix` or `<name>/default.nix` under `dir`, recursing into
  # folders without `default.nix` so files can be grouped freely. Entries
  # starting with `_` are skipped.
  discover =
    dir:
    lib.concatMapAttrs (
      name: type:
      let
        sub = dir + "/${name}";
      in
      if lib.hasPrefix "_" name then
        { }
      else if type == "regular" && lib.hasSuffix ".nix" name then
        { ${lib.removeSuffix ".nix" name} = sub; }
      else if type == "directory" then
        if builtins.pathExists (sub + "/default.nix") then
          { ${name} = sub + "/default.nix"; }
        else
          discover sub
      else
        { }
    ) (builtins.readDir dir);
  # Plain `final: prev:` overlays are used directly; overlays needing flake
  # inputs take `{ inputs, ... }: final: prev: ...`.
  loadOverlay =
    path:
    let
      overlay = import path;
    in
    if builtins.functionArgs overlay != { } then overlay { inherit inputs; } else overlay;
  localModules = discover (root + "/modules");
  localOverlays = lib.mapAttrs (_: loadOverlay) (discover (root + "/overlays"));
  mkHost =
    dir:
    let
      homeFile = dir + "/home.nix";
    in
    lib.nixosSystem {
      modules =
        nixosModules
        ++ builtins.attrValues localModules
        ++ [
          dir
          {
            nixpkgs = {
              config = nixpkgsConfig;
              hostPlatform = lib.mkDefault system;
              overlays = allOverlays;
            };
          }
        ]
        ++ lib.optional (builtins.pathExists homeFile) {
          home-manager = {
            extraSpecialArgs = { inherit inputs system; };
            sharedModules = homeModules ++ lib.optional (builtins.pathExists sharedHomeFile) sharedHomeFile;
            useGlobalPkgs = true;
            users.tim = import homeFile;
          };
        };

      specialArgs = { inherit inputs system; };
    };
  packageFiles = discover (root + "/packages");
  pkgs = import nixpkgs {
    inherit system;
    config = nixpkgsConfig;
    overlays = allOverlays;
  };
  sharedHomeFile = root + "/modules/common/home.nix";
  treefmt = import ./treefmt.nix { inherit inputs pkgs; };
in
{
  apps.${system}.update = import ./update.nix {
    inherit
      lib
      localOverlays
      pkgs
      self
      ;
  };

  checks.${system} =
    lib.mapAttrs (_: path: lib.callPackageWith (pkgs // { inherit inputs pkgs; }) path { }) (
      discover (root + "/checks")
    )
    // {
      formatting = treefmt.config.build.check self;
    };

  formatter.${system} = treefmt.config.build.wrapper;
  legacyPackages.${system} = pkgs;

  nixosConfigurations = lib.mapAttrs (name: _: mkHost (root + "/hosts/${name}")) (
    lib.filterAttrs (name: type: type == "directory" && !(lib.hasPrefix "_" name)) (
      builtins.readDir (root + "/hosts")
    )
  );

  nixosModules = localModules;

  overlays = localOverlays // {
    default = lib.composeManyExtensions allOverlays;
    custom = customOverlay;
  };

  packages.${system} = pkgs.custom;

  templates = lib.mapAttrs (name: description: {
    inherit description;
    path = root + "/templates/${name}";
  }) templates;
}
