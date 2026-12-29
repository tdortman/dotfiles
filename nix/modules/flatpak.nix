{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.custom.flatpak;
in
{
  options.custom.flatpak = {
    enable = lib.mkEnableOption "Flatpak with themed overrides for Plasma/GTK";

    extraOverrides = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;

      example = lib.literalExpression ''
        {
          "com.gitbutler.gitbutler" = {
            Environment.WEBKIT_DISABLE_DMABUF_RENDERER = "1";
          };
        }
      '';

      default = { };
      description = "Per-application Flatpak overrides (additional to the global theme overrides).";
    };

    packages = lib.mkOption {
      type = lib.types.listOf lib.types.str;

      example = [
        "com.surfshark.Surfshark"
        "com.gitbutler.gitbutler"
      ];

      default = [ ];
      description = "Flatpak application IDs to install.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.flatpak = {
      enable = true;

      overrides = {
        "com.gitbutler.gitbutler".Environment.WEBKIT_DISABLE_DMABUF_RENDERER = "1";

        global = {
          Context.filesystems = [
            "xdg-config/fontconfig:ro"
            "xdg-config/gtkrc:ro"
            "xdg-config/gtkrc-2.0:ro"
            "xdg-config/gtk-2.0:ro"
            "xdg-config/gtk-3.0:ro"
            "xdg-config/gtk-4.0:ro"
            "xdg-data/themes:ro"
            "xdg-data/icons:ro"
          ];

          Environment.GTK_THEME = "Breeze";
        };
      }
      // cfg.extraOverrides;

      packages = [
        "com.gitbutler.gitbutler"
        "com.surfshark.Surfshark"
      ]
      ++ cfg.packages;

      update.auto = {
        enable = true;
        onCalendar = "weekly";
      };
    };

    # The weekly update timer is Persistent, so a missed run starts during boot.
    # network-online.target does not wait for Wi-Fi to associate, so give the
    # network up to five minutes to resolve Flathub before flatpak tries.
    systemd.services.flatpak-managed-install-timer = {
      path = [ pkgs.getent ];

      preStart = ''
        for _ in $(seq 60); do
          getent ahosts dl.flathub.org >/dev/null && exit
          sleep 5
        done
      '';
    };
  };
}
