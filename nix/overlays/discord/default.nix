_:

final: prev: {
  # Discord 1.0.171 dropped its legacy module updater, and the new host only
  # loads the bundled modules when `build_info.json` names their root.
  # https://github.com/NixOS/nixpkgs/pull/596428 fixes this in nixpkgs.
  discord =
    let
      upstream = prev.discord.unwrappedDiscord;
    in
    # shortcut: spots only a fix that sets `localModulesRoot` in the install script, recheck if nixpkgs fixes it another way
    assert final.lib.assertMsg (
      !final.lib.hasInfix "localModulesRoot" (
        (upstream.installPhase or "") + (upstream.postInstall or "")
      )
    ) "nixpkgs' discord sets `localModulesRoot` itself now, delete nix/overlays/discord";
    final.lib.makeOverridable (
      args:
      let
        discord = prev.discord.override args;
      in
      discord.override {
        unwrappedDiscord = discord.unwrappedDiscord.overrideAttrs (oldAttrs: {
          nativeBuildInputs = oldAttrs.nativeBuildInputs ++ [ final.jq ];

          postInstall = (oldAttrs.postInstall or "") + ''
            for app in $out/opt/*/; do
              jq --arg root "''${app}modules" '. + { disableUpdater: true, localModulesRoot: $root }' \
                "$app/resources/build_info.json" > build_info.json
              install -m444 build_info.json "$app/resources/build_info.json"
            done
          '';
        });
      }
    ) { };
}
