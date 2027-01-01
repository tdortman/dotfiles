{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.custom.kde;
in
{
  options.custom.kde = {
    enable = lib.mkEnableOption "KDE Plasma desktop environment";
    autoMinimizeCovered.enable = lib.mkEnableOption "minimizing fully covered Discord, Sonora and Spotify windows";
    patches.enable = lib.mkEnableOption "local KWin and kde-gtk-config patches for the multi-GPU HDR desktop";
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.versions.majorMinor pkgs.kdePackages.powerdevil.version == "6.8";
        message = "Plasma updated to ${pkgs.kdePackages.powerdevil.version}; check if disarm-wakeup-count (KDE bug 510992) in nix/modules/kde/default.nix can be dropped";
      }
      {
        assertion =
          !cfg.patches.enable || lib.versions.majorMinor pkgs.kdePackages.kde-gtk-config.version == "6.8";

        message = "kde-gtk-config updated to ${pkgs.kdePackages.kde-gtk-config.version}; check if gtk-modules-resident.patch in nix/modules/kde/default.nix can be dropped";
      }
      {
        assertion = !cfg.patches.enable || pkgs.kdePackages.kwin.version == "6.8.4";
        message = "kwin updated to ${pkgs.kdePackages.kwin.version}; check if kwin-drm-color-pipeline.patch in nix/modules/kde/default.nix and KWIN_DRM_USE_COLOR_PIPELINE in nix/hosts/nixos-pc/default.nix can be dropped";
      }
    ];

    environment = {
      # On s2idle machines PowerDevil arms the kernel's wakeup event check
      # (/sys/power/wakeup_count) before hibernating as it does before suspending.
      # Writing the image takes long enough for a touchpad, keyboard or lid event
      # to arrive, and the kernel then rolls the hibernation back (KDE bug 510992).
      # Writing a count that the kernel's 16-bit counter never reaches disarms the
      # check; the kernel refuses the write itself.
      etc."systemd/system-sleep/disarm-wakeup-count".source =
        pkgs.writeShellScript "disarm-wakeup-count" ''
          case "$1/$2" in
            pre/hibernate | pre/hybrid-sleep)
              echo 4294967295 2>/dev/null >/sys/power/wakeup_count || true
              ;;
          esac
        '';

      plasma6.excludePackages = with pkgs.kdePackages; [
        plasma-browser-integration
      ];

      # Computer use finds windows over AT-SPI. at-spi-bus-launcher turns
      # org.a11y.Status.IsEnabled off whenever no client listens for events, so
      # each toolkit has to be told to register regardless.
      sessionVariables = {
        ACCESSIBILITY_ENABLED = "1"; # Chromium, Electron, CEF
        GNOME_ACCESSIBILITY = "1"; # Firefox, LibreWolf
        QT_LINUX_ACCESSIBILITY_ALWAYS_ON = "1";
      };

      systemPackages = with pkgs.kdePackages; [
        kcalc
        kcharselect
        kcolorchooser
        ksystemlog
        sddm-kcm
        pkgs.wayland-utils
        pkgs.wl-clipboard
        kaccounts-integration
        kaccounts-providers
        kio-gdrive

        signond
        signon-kwallet-extension
        kdepim-addons

        oxygen
        oxygen-icons
        oxygen-sounds
      ];
    };

    home-manager.users.${config.custom.common.username} = lib.mkIf cfg.autoMinimizeCovered.enable {
      programs.plasma.configFile.kwinrc.Plugins.auto-minimize-coveredEnabled = true;

      xdg.dataFile = {
        "kwin/scripts/auto-minimize-covered/contents/code/main.js".source = ./auto-minimize-covered.js;

        "kwin/scripts/auto-minimize-covered/metadata.json".text = builtins.toJSON {
          KPackageStructure = "KWin/Script";

          KPlugin = {
            Description = "Minimize selected apps when a maximized window covers them";
            Id = "auto-minimize-covered";
            License = "MIT";
            Name = "Auto-minimize covered apps";
            Version = "1.0";
          };

          X-Plasma-API = "javascript";
          X-Plasma-MainScript = "code/main.js";
        };
      };
    };

    nixpkgs.overlays = [
      (final: prev: {
        kdePackages = prev.kdePackages.overrideScope (
          _: kprev:
          {
            # Merkuro's Contacts applet is installed into the profile's plugin
            # directory and declares X-Plasma-NotificationAreaCategory, so
            # PlasmoidRegistry::registerPlugin() auto-enables it in the system
            # tray on every login (it does that for any tray applet that is
            # enabled by default and not yet in its knownItems list). Ship
            # merkuro without the applet plugin; the applications are untouched.
            merkuro = kprev.merkuro.overrideAttrs (oldAttrs: {
              postInstall = (oldAttrs.postInstall or "") + ''
                applet="$out/lib/qt-6/plugins/plasma/applets/org.kde.merkuro.contact.applet.so"
                if [ ! -e "$applet" ]; then
                  echo "error: merkuro no longer installs $applet" >&2
                  echo "error: update the tray applet patch in nix/modules/kde/default.nix" >&2
                  exit 1
                fi
                rm "$applet"
              '';
            });

            spectacle = kprev.spectacle.override {
              tesseractLanguages = [ "all" ];
            };
          }
          // lib.optionalAttrs cfg.patches.enable {
            kde-gtk-config = kprev.kde-gtk-config.overrideAttrs (oldAttrs: {
              # GTK can unload these modules while their file/theme callbacks
              # remain connected, crashing Discord when colors.css changes.
              # Keep their code resident; test-gtk-module-unload.py exercises
              # CSS reload after GTK clears its module list.
              patches = (oldAttrs.patches or [ ]) ++ [ ./gtk-modules-resident.patch ];
            });

            kwin = kprev.kwin.overrideAttrs (oldAttrs: {
              # Fix DrmNamed1DLut::outputScaling range, disable NVIDIA HDR
              # post-blend CRTC pipeline switching to avoid cursor brightness
              # flashes, and keep explicit HDR metadata from gamescope instead
              # of overriding it with the Windows_HDR 1000-nit fallback.
              patches = (oldAttrs.patches or [ ]) ++ [ ./kwin-drm-color-pipeline.patch ];
            });
          }
        );
      })
    ];

    programs.kdeconnect.enable = true;

    services = {
      desktopManager.plasma6.enable = true;
      displayManager.plasma-login-manager.enable = true;
    };
  };
}
