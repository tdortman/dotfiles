{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

{
  options.custom.panelLaunchers = lib.mkOption {
    type = lib.types.listOf lib.types.str;

    defaultText = lib.literalExpression ''
      [
        "applications:org.kde.kdeconnect.app.desktop"
        "applications:thunderbird.desktop"
        "applications:com.mitchellh.ghostty.desktop"
        "applications:so.stencil.tern.desktop"
        "applications:org.kde.dolphin.desktop"
        "applications:librewolf.desktop"
        "applications:discord.desktop"
        "applications:steam.desktop"
        "applications:spotify.desktop"
      ]
    '';

    description = "Application launchers in the shared Plasma panel, in display order.";
  };

  config = {
    agent-sandbox.tern-oauth.enable = true;

    custom = {
      onepassword.enable = true;

      tern = {
        enable = true;
        autoStart = true;
      };
    };

    # Profile directories have a random name per host, so home.file cannot address them.
    # shortcut: a new profile gets the link at the next activation, declare profile paths if that matters
    home.activation.librewolfUserContent =
      inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ]
        ''
          for prefs in "$HOME"/.librewolf/*/prefs.js "$HOME"/.config/librewolf/librewolf/*/prefs.js; do
            [[ -e "$prefs" ]] || continue
            css="''${prefs%/*}/chrome/userContent.css"
            run mkdir -p "''${css%/*}"
            if [[ -e "$css" && ! -L "$css" ]]; then
              run mv --backup=numbered "$css" "$css.bak"
            fi
            run ln -sfn ${./userContent.css} "$css"
          done
        '';

    programs = {
      konsole = {
        enable = true;
        defaultProfile = "default";

        profiles.default.font = {
          size = 14;
          name = "ComicCodeLigatures Nerd Font Mono";
        };
      };

      plasma = {
        enable = true;

        configFile = {
          baloofilerc."Basic Settings".Indexing-Enabled = false;
          kded5rc.Module-browserintegrationreminder.autoload = false;
          kded6rc.PlasmaBrowserIntegration.shownCount = 1;

          kdeglobals = {
            General = {
              AccentColor = "#926ee4";
              XftAntialias = true;
              XftHintStyle = "hintslight";
              XftSubPixel = "rgb";

            };

            Sounds.Enable = false;
          };

          kwinrc = {
            # Disable overview when moving to the top-left corner.
            Effect-overview.BorderActivate = 9;
            # The workspace setting does not persist this KWin setting.
            Wayland.EnablePrimarySelection = false;
          };

          kwinrulesrc."9f92402d-ab4d-45b7-9660-516c5f837c7b" = {
            Description = "GitButler maximize";
            maximizehoriz = true;
            maximizehorizrule = 2;
            maximizevert = true;
            maximizevertrule = 2;
            types = 1;
            wmclass = "gitbutler-tauri";
            wmclasscomplete = false;
            wmclassmatch = 1;
          };

          plasmanotifyrc.Notifications = {
            PopupPosition = "BottomRight";
            PopupTimeout = 15000;
          };

          # Lets the volume go above 100 %.
          plasmaparc.General.RaiseMaximumVolume = true;
        };

        fonts =
          let
            uiFont = size: {
              family = "Inter";
              pointSize = size;
            };
          in
          {
            fixedWidth = {
              family = "ComicCodeLigatures Nerd Font Mono";
              pointSize = 11;
            };

            general = uiFont 11;
            menu = uiFont 11;
            small = uiFont 9;
            toolbar = uiFont 11;
            windowTitle = uiFont 11;
          };

        kscreenlocker = {
          appearance.showMediaControls = false;
          autoLock = false;
        };

        kwin = {
          cornerBarrier = false;
          edgeBarrier = 0;
          effects.shakeCursor.enable = false;

          titlebarButtons = {
            left = [
              "more-window-actions"
              "keep-above-windows"
              "keep-below-windows"
            ];

            right = [
              "help"
              "minimize"
              "maximize"
              "close"
            ];
          };
        };

        overrideConfig = true;

        panels = [
          {
            floating = true;
            height = 48;
            hiding = "none";
            location = "bottom";
            screen = "all";

            widgets = [
              { kickoff = { }; }
              { iconTasks.launchers = config.custom.panelLaunchers; }
              "org.kde.plasma.marginsseparator"
              "org.kde.plasma.systemtray"
              {
                digitalClock = {
                  calendar.firstDayOfWeek = "monday";

                  date = {
                    enable = true;
                    format.custom = "dd/MM/yyyy";
                    position = "belowTime";
                  };

                  time.format = "24h";

                  timeZone = {
                    lastSelected = "Local";

                    selected = [
                      "America/Los_Angeles"
                      "Local"
                      "Asia/Tokyo"
                    ];
                  };
                };
              }
              "org.kde.plasma.showdesktop"
            ];
          }
        ];

        powerdevil.AC = {
          autoSuspend.action = "nothing";
          dimDisplay.enable = false;
          powerButtonAction = "hibernate";
          turnOffDisplay.idleTimeout = "never";
          whenSleepingEnter = "standbyThenHibernate";
        };

        # Keep panel geometry available when displays reconnect after resume.
        resetFilesExclude = [ "plasmashellrc" ];
        session.sessionRestore.restoreOpenApplicationsOnLogin = "startWithEmptySession";

        shortcuts = {
          "services/com.mitchellh.ghostty.desktop".new-window = [ ];
          "services/systemsettings.desktop"._launch = "Meta+I";
        };

        windows.allowWindowsToRememberPositions = true;

        workspace = {
          enableMiddleClickPaste = false;
          lookAndFeel = "org.kde.breezedark.desktop";
          theme = "breeze-dark";
          tooltipDelay = 5;
        };
      };
    };

    services.wl-clip-persist = {
      clipboardType = "regular";
      enable = lib.mkDefault true;
    };

    systemd.user = {
      services = {
        # plasma-manager recreates the panel at login and the tray builds its nested
        # applets afterwards, so a single write lands in a tray that has no volume
        # applet yet, or is thrown away when the panel is recreated again. Keep
        # writing over the window in which that happens instead of once.
        plasma-tray-applets = {
          Install.WantedBy = [ "plasma-plasmashell.service" ];

          Service = {
            Type = "oneshot";

            ExecStart = pkgs.writeShellScript "plasma-tray-applets" ''
              set -eu

              qdbus=${lib.getExe' pkgs.qt6Packages.qttools "qdbus"}

              script='
              const notifications = "org.kde.plasma.notifications";
              var configured = 0;
              for (const containment of panels().concat(desktops())) {
                for (const widget of containment.widgets()) {
                  if (widget.type === "org.kde.plasma.volume") {
                    widget.currentConfigGroup = ["General"];
                    widget.writeConfig("showVirtualDevices", true);
                    configured++;
                  } else if (widget.type === "org.kde.plasma.systemtray") {
                    widget.currentConfigGroup = ["Applets"];
                    // Qt exposes a live list that changes with currentConfigGroup.
                    for (const id of Array.from(widget.configGroups)) {
                      widget.currentConfigGroup = ["Applets", id];
                      if (widget.readConfig("plugin", "") === "org.kde.plasma.volume") {
                        widget.currentConfigGroup = ["Applets", id, "Configuration", "General"];
                        widget.writeConfig("showVirtualDevices", true);
                        configured++;
                      }
                    }

                    // Popups follow one notifications applet that Plasma picks while the
                    // panels load, before their screens settle, so it can land on a
                    // secondary screen. Keep the applet only in the tray on screen 0,
                    // which Plasma always maps to the primary output.
                    widget.currentConfigGroup = ["General"];
                    const items = widget.readConfig("extraItems", []);
                    const hasNotifications = items.indexOf(notifications) >= 0;
                    if (containment.screen > 0 && hasNotifications) {
                      widget.writeConfig("extraItems", items.filter(item => item !== notifications));
                      widget.reloadConfig();
                    } else if (containment.screen === 0 && !hasNotifications && items.length > 0) {
                      // An empty list means the tray has not written its defaults yet.
                      widget.writeConfig("extraItems", items.concat([notifications]));
                      widget.reloadConfig();
                    }
                  }
                }
              }
              print("configured=" + configured);
              '

              attempts=30
              attempt=0
              replies=0
              configured=0
              rejected=0

              while [ "$attempt" -lt "$attempts" ]; do
                attempt=$((attempt + 1))
                result=$($qdbus org.kde.plasmashell /PlasmaShell \
                  org.kde.PlasmaShell.evaluateScript "$script" 2>/dev/null || true)

                if [ -n "$result" ]; then
                  replies=$((replies + 1))
                fi

                case $result in
                  *configured=0) ;;
                  *configured=*)
                    if [ "$configured" -eq 0 ]; then
                      echo "volume applet found on attempt $attempt"
                    fi
                    configured=$((configured + 1))
                    ;;
                  "")
                    ;;
                  *)
                    if [ "$rejected" -eq 0 ]; then
                      echo "plasmashell rejected the script: $result" >&2
                    fi
                    rejected=$((rejected + 1))
                    ;;
                esac

                sleep 1
              done

              if [ "$configured" -gt 0 ]; then
                echo "enabled virtual audio devices in $configured of $attempt attempts"
              elif [ "$rejected" -gt 0 ]; then
                exit 1
              elif [ "$replies" -eq 0 ]; then
                echo "plasmashell did not answer $attempts calls" >&2
                exit 1
              else
                echo "no volume applet in the Plasma tray, nothing to configure"
              fi
            '';
          };

          Unit = {
            After = [ "plasma-plasmashell.service" ];
            Description = "Configure Plasma tray applets: virtual audio devices, notifications on the primary screen";
          };
        };
      };

      # Apps launched from KDE run in transient app-*.service/scope units that get
      # the 90s default. Tern's launcher unit holds its daemon and every shell
      # (interactive zsh ignores SIGTERM), so shutdown waited out the full 90s.
      settings.Manager.DefaultTimeoutStopSec = 10;
    };

    # plasmashell ignores SIGTERM on shutdown (KDE bug 525727, needs Qt 6.12.1),
    # so the shipped 40s stop timeout is all spent waiting. Cut it until the fix lands.
    # A systemd.user.services entry would generate a whole unit here that shadows
    # plasma-workspace's real one, leaving it without ExecStart, so use a drop-in.
    # (see the xdg.configFile entry below)
    xdg.configFile."systemd/user/plasma-plasmashell.service.d/10-timeout.conf".text = ''
      [Service]
      TimeoutStopSec=5s
    '';
  };
}
