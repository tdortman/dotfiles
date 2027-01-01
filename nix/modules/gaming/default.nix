{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.custom.gaming;
  displayLayoutCfg = config.custom.display-layout;
  gameDisplaySession = pkgs.writeShellApplication {
    name = "game-display-session";

    runtimeInputs = [
      config.systemd.package
      pkgs.coreutils
      pkgs.util-linux
    ]
    ++ lib.optional displayLayoutCfg.enable config.system.build.displayLayout
    ++ lib.optional config.custom.hdr.enable config.custom.hdr.package;

    text = builtins.readFile ./game-display-session.sh;
  };
in
{
  options.custom.gaming = {
    enable = lib.mkEnableOption "gaming packages and Steam";

    displayLayout = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      example = "nvidia";
      default = null;
      description = "custom.display-layout layout that the gamescope launchers switch to while the game runs. Null leaves the layout alone.";
    };

    gamescope = {
      preferOutput = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        example = "HDMI-A-5";
        default = null;
        description = "Connector name (or comma-separated preference list) passed to gamescope (-O). Null lets the compositor choose.";
      };

      refreshRate = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        example = 240;
        default = null;
        description = "Refresh rate in Hz passed to gamescope (-r). Null leaves gamescope at its default.";
      };

      resolution = {
        height = lib.mkOption {
          type = lib.types.ints.positive;
          example = 2160;
          description = "Height in pixels that the gamescope launchers render and output at";
        };

        width = lib.mkOption {
          type = lib.types.ints.positive;
          example = 3840;
          description = "Width in pixels that the gamescope launchers render and output at";
        };
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          cfg.displayLayout == null
          || (
            displayLayoutCfg.enable
            && builtins.any (layout: layout.name == cfg.displayLayout) displayLayoutCfg.layouts
          );

        message = "custom.gaming.displayLayout must match one of custom.display-layout.layouts names.";
      }
    ];

    environment = {
      # https://github.com/jp7677/dxvk-nvapi/wiki/Passing-driver-settings
      sessionVariables = {
        DXVK_NVAPI_DRS_NGX_DLSS_RR_OVERRIDE = "on";
        DXVK_NVAPI_DRS_NGX_DLSS_RR_OVERRIDE_RENDER_PRESET_SELECTION = "render_preset_latest";
        # PROTON_DLSS_INDICATOR = 1;
        DXVK_NVAPI_DRS_NGX_DLSS_SR_OVERRIDE = "on";
        DXVK_NVAPI_DRS_NGX_DLSS_SR_OVERRIDE_RENDER_PRESET_SELECTION = "render_preset_latest";
        PROTON_DLSS_UPGRADE = 1;
        PROTON_ENABLE_WAYLAND = 1;
      };

      systemPackages =
        with pkgs;
        [
          wineWow64Packages.stableFull
          mangohud
          protonup-qt
          lutris
          faugus-launcher
          # heroic
          winetricks
        ]
        ++ (
          let
            defaultHdrSessionArg =
              if !config.custom.hdr.enable then
                "false"
              else if
                config.custom.hdr.monitorMode != null && config.custom.hdr.monitorMode.defaultMode != null
              then
                config.custom.hdr.monitorMode.defaultMode
              else
                "true";
            hasMonitorHdrMode = config.custom.hdr.enable && config.custom.hdr.monitorMode != null;
            height = toString cfg.gamescope.resolution.height;
            width = toString cfg.gamescope.resolution.width;
          in
          map
            (
              {
                flags,
                hdr,
                name,
                hdrMode ? null,
              }:
              let
                hdrSessionArg =
                  if !hdr || !config.custom.hdr.enable then
                    "false"
                  else if hdrMode != null then
                    hdrMode
                  else
                    defaultHdrSessionArg;
              in
              writeShellApplication {
                inherit name;

                runtimeInputs = [
                  coreutils
                  gameDisplaySession
                  gamescope
                ];

                text = ''
                  if [[ $# -eq 0 ]]; then
                    echo 'Usage: ${name} command [args...]' >&2
                    exit 2
                  fi

                  unset PROTON_ENABLE_WAYLAND DISABLE_GAMESCOPE_WSI ENABLE_GAMESCOPE_WSI

                  export VK_DRIVER_FILES=/run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json
                  exec game-display-session ${lib.escapeShellArg (toString cfg.displayLayout)} ${lib.escapeShellArg hdrSessionArg} \
                    gamescope --backend wayland --force-composition --force-windows-fullscreen \
                    -w ${width} -h ${height} -W ${width} -H ${height} \
                    ${
                      lib.optionalString (
                        cfg.gamescope.preferOutput != null
                      ) "-O ${lib.escapeShellArg cfg.gamescope.preferOutput}"
                    } \
                    ${
                      lib.optionalString (cfg.gamescope.refreshRate != null) "-r ${toString cfg.gamescope.refreshRate}"
                    } \
                    -f --prefer-vk-device 10de:2c05 \
                    ${lib.optionalString hdr "--hdr-enabled --sdr-gamut-wideness 0"} ${flags} -- env -u WAYLAND_DEBUG \
                    ENABLE_GAMESCOPE_WSI=1 PROTON_ENABLE_HDR=1 "$@"
                '';
              }
            )
            (
              [
                {
                  flags = "";
                  hdr = false;
                  name = "gamescope-game-sdr";
                }
                {
                  flags = "--mangoapp";
                  hdr = true;
                  name = "gamescope-game-hdr-mango";
                }
                {
                  flags = "";
                  hdr = true;
                  name = "gamescope-game-hdr";
                }
                {
                  flags = "--mangoapp";
                  hdr = false;
                  name = "gamescope-game-sdr-mango";
                }
              ]
              ++ lib.optionals hasMonitorHdrMode [
                {
                  flags = "";
                  hdr = true;
                  hdrMode = "500";
                  name = "gamescope-game-hdr500";
                }
                {
                  flags = "--mangoapp";
                  hdr = true;
                  hdrMode = "500";
                  name = "gamescope-game-hdr500-mango";
                }
                {
                  flags = "";
                  hdr = true;
                  hdrMode = "1000";
                  name = "gamescope-game-hdr1000";
                }
                {
                  flags = "--mangoapp";
                  hdr = true;
                  hdrMode = "1000";
                  name = "gamescope-game-hdr1000-mango";
                }
              ]
            )
        );
    };

    programs = {
      gamemode.enable = true;

      gamescope = {
        enable = true;
        enableWsi = true;
      };

      steam = {
        enable = true;

        extraCompatPackages = with pkgs; [
          proton-ge-bin
          steamtinkerlaunch
        ];
      };
    };
  };
}
