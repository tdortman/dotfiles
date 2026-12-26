{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  inherit (config.age) secrets;
  inherit (config.custom.common) username;
  cfg = config.custom.thunderbird;
  profilesIni = (pkgs.formats.ini { }).generate "thunderbird-profiles.ini" {
    General = {
      StartWithLastProfile = 1;
      Version = 2;
    };

    Profile0 = {
      Default = 1;
      IsRelative = 1;
      Name = "default";
      Path = "default";
    };
  };
in
{
  options.custom.thunderbird.enable = lib.mkEnableOption "Thunderbird with its preferences and accounts";

  config = lib.mkIf cfg.enable {
    age.secrets =
      lib.genAttrs
        [
          "thunderbird-accounts.cfg"
          "thunderbird-key4.db"
          "thunderbird-logins.db"
        ]
        (name: {
          file = inputs.self + /nix/secrets/${name}.age;
          owner = username;
        });

    # Saved passwords only work from inside a profile, so they seed the first one.
    # An existing Thunderbird is left alone.
    home-manager.users.${username}.home.activation.thunderbirdProfile =
      let
        # Without this Thunderbird looks for passwords in its older logins.json.
        prefsJs = pkgs.writeText "thunderbird-prefs.js" ''
          user_pref("signon.storage.rust.active", true);
        '';
      in
      inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if [[ ! -e "$HOME/.thunderbird/profiles.ini" ]]; then
          profile="$HOME/.thunderbird/default"
          run install -d -m 700 "$HOME/.thunderbird" "$profile"
          run install -m 600 ${secrets."thunderbird-key4.db".path} "$profile/key4.db"
          run install -m 600 ${secrets."thunderbird-logins.db".path} "$profile/logins.db"
          run install -m 600 ${prefsJs} "$profile/prefs.js"
          run install -m 644 ${profilesIni} "$HOME/.thunderbird/profiles.ini"
        fi
      '';

    programs.thunderbird = {
      enable = true;

      package = pkgs.thunderbird.override (old: {
        extraPrefs = (old.extraPrefs or "") + builtins.readFile ./prefs.cfg;
      });
    };
  };
}
