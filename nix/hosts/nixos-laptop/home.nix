{
  config,
  lib,
  pkgs,
  ...
}:

{
  custom.panelLaunchers = [
    "applications:org.kde.kdeconnect.app.desktop"
    "applications:thunderbird.desktop"
    "applications:com.mitchellh.ghostty.desktop"
    "applications:so.stencil.tern.desktop"
    "applications:org.kde.dolphin.desktop"
    "applications:librewolf.desktop"
    "applications:discord.desktop"
    "applications:sonora.desktop"
  ];

  home.stateVersion = "26.11";

  programs = {
    plasma = {
      configFile = {
        kcminputrc."Libinput/1267/12635/ELAN072D:00 04F3:315B Touchpad" = {
          NaturalScroll = true;
          ScrollFactor = 0.75;
        };

        kwinrc = {
          # KWin only pops up the on-screen keyboard when a text field is focused by touch or pen.
          # The profile path survives rebuilds; the KCM would store a store path.
          Wayland.InputMethod = "/run/current-system/sw/share/applications/org.kde.plasma.keyboard.desktop";
          Xwayland.Scale = 1.25;
        };

        kwinrulesrc = {
          "2c49b7ea-aa4c-480f-b254-0caf6115a221" = {
            Description = "Tern maximize";
            maximizehoriz = true;
            maximizehorizrule = 3; # Apply initially
            maximizevert = true;
            maximizevertrule = 3; # Apply initially
            types = 1;
            wmclass = "so.stencil.tern";
            wmclasscomplete = false;
            wmclassmatch = 1;
          };

          General = {
            count = 2;
            rules = "9f92402d-ab4d-45b7-9660-516c5f837c7b,2c49b7ea-aa4c-480f-b254-0caf6115a221";
          };
        };

        # Some laptop power buttons emit PowerDown rather than PowerOff.
        # plasma-manager exposes PowerButtonAction, but not this Plasma 6 key.
        powerdevilrc = {
          "AC/SuspendAndShutdown".PowerDownAction = 2;
          "Battery/SuspendAndShutdown".PowerDownAction = 2;
          "LowBattery/SuspendAndShutdown".PowerDownAction = 2;
        };
      };

      kscreenlocker.lockOnResume = false;

      powerdevil = {
        AC = {
          inhibitLidActionWhenExternalMonitorConnected = false;
          whenLaptopLidClosed = "hibernate";
        };

        battery = {
          autoSuspend = {
            action = "hibernate";
            idleTimeout = 600;
          };

          dimDisplay.enable = false;
          inhibitLidActionWhenExternalMonitorConnected = false;
          powerButtonAction = "hibernate";
          turnOffDisplay.idleTimeout = "never";
          whenLaptopLidClosed = "hibernate";
          whenSleepingEnter = "standbyThenHibernate";
        };

        lowBattery = {
          autoSuspend = {
            action = "hibernate";
            idleTimeout = 600;
          };

          dimDisplay = {
            enable = true;
            idleTimeout = 60;
          };

          inhibitLidActionWhenExternalMonitorConnected = false;
          powerButtonAction = "hibernate";
          turnOffDisplay.idleTimeout = 300;
          whenLaptopLidClosed = "hibernate";
          whenSleepingEnter = "standbyThenHibernate";
        };
      };

      shortcuts."services/net.local.ghostty-maximized.desktop"._launch = [ ];
    };

    sonora = {
      enable = true;

      # Merged into settings.toml on every launch, so in-app changes to these keys do not last.
      settings = {
        output.rate = 48000;

        appearance = {
          adaptive_theme = true;
          interface_scale = 1.2;
        };

        general = {
          adaptive_menu = true;
          font = "Inter";
          startup = "songs";
        };

        panels = {
          library = [
            "songs"
            "albums"
            "artists"
            "playlists"
            "radio"
          ];

          player = [
            "sessions"
            "comments"
            "lyrics"
            "queue"
          ];

          player-end = [ "fullscreen" ];

          sidebar = [
            "home"
            "search"
            "history"
          ];

          title-center = [ ];
          title-end = [ ];

          title-start = [
            "back"
            "forward"
            "refresh"
          ];
        };

        playback = {
          normalisation = true;
          skip_ai_music = true;
        };

        window = {
          server_side_decorations = false;
          transparency = 0.0;
        };
      };
    };
  };

  # Plasma has no per-mode panel visibility, so follow KWin's tablet mode and
  # autohide the panels while the display is flipped round for drawing.
  systemd.user.services.plasma-tablet-panel-autohide = {
    Install.WantedBy = [ "plasma-plasmashell.service" ];

    Service = {
      ExecStart = pkgs.writeShellScript "plasma-tablet-panel-autohide" ''
        set -eu

        gdbus=${lib.getExe' pkgs.glib "gdbus"}
        qdbus=${lib.getExe' pkgs.qt6Packages.qttools "qdbus"}

        # The first line confirms the subscription, so applying the state on it
        # cannot miss a flip that happens before the loop starts.
        "$gdbus" monitor --session --dest org.kde.KWin --object-path /org/kde/KWin |
          while read -r line; do
            case $line in
              "Monitoring signals"* | *TabletModeManager.tabletModeChanged*) ;;
              *) continue ;;
            esac

            if [ "$("$qdbus" org.kde.KWin /org/kde/KWin org.kde.KWin.TabletModeManager.tabletMode)" = true ]; then
              hiding=autohide
            else
              hiding=${(lib.head config.programs.plasma.panels).hiding}
            fi

            echo "tablet mode change, panels: $hiding"
            "$qdbus" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript \
              "panels().forEach(function (panel) { panel.hiding = \"$hiding\"; })"
          done
      '';

      Restart = "on-failure";
    };

    Unit = {
      After = [ "plasma-plasmashell.service" ];
      Description = "Autohide Plasma panels in tablet mode";
      PartOf = [ "plasma-plasmashell.service" ];
    };
  };
}
