{
  config,
  lib,
  ...
}:

let
  cfg = config.custom.onepassword;
in
{
  options.custom.onepassword = {
    enable = lib.mkEnableOption "1Password and SSH agent integration";

    user = lib.mkOption {
      type = lib.types.str;
      default = config.custom.common.username;
      description = "User to grant polkit permissions for 1Password";
    };
  };

  config = lib.mkIf cfg.enable {
    environment = {
      etc = {
        "1password/custom_allowed_browsers" = {
          mode = "0755";

          text = ''
            librewolf
            librewolf-bin
            .librewolf-wrapped
            .librewolf-wrap
          '';
        };

        "xdg/autostart/1password.desktop".text = ''
          [Desktop Entry]
          Type=Application
          Name=1Password
          Exec=1password --silent
          Hidden=false
          NoDisplay=false
          X-GNOME-Autostart-enabled=true
        '';
      };

      sessionVariables.SSH_AUTH_SOCK = "$HOME/.1password/agent.sock";
    };

    home-manager.users.${cfg.user}.programs.plasma = {
      hotkeys.commands."1password-quick-access" = {
        command = "1password --quick-access";
        comment = "Open 1Password Quick Access";
        key = "Ctrl+Shift+Space";
        name = "1Password Quick Access";
      };

      # Preserve machine-local GlobalShortcuts portal decisions for app-provided IDs.
      # Declarative shortcuts still update, but unmanaged shortcuts are not removed.
      resetFilesExclude = [ "kglobalshortcutsrc" ];
    };

    programs = {
      _1password.enable = true;

      _1password-gui = {
        enable = true;
        polkitPolicyOwners = [ cfg.user ];
      };
    };

    security.polkit = {
      enable = true;

      # Idk if this is really worth it
      extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (
            (
              action.id == "com.1password.1Password.unlock" ||
              action.id == "com.1password.1Password.authorizeSshAgent"
            ) &&
            subject.user == "${cfg.user}"
          ) {
            return polkit.Result.YES;
          }
        });
      '';
    };
  };
}
