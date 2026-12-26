{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.custom.gaming;
in
{
  options.custom.gaming = {
    enable = lib.mkEnableOption "gaming packages and Steam";

    gamescopeResolution = {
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

  config = lib.mkIf cfg.enable {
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

          gamescope-wsi
        ]
        ++ (
          let
            height = toString cfg.gamescopeResolution.height;
            width = toString cfg.gamescopeResolution.width;
          in
          map
            (
              { flags, name }:
              writeShellApplication {
                inherit name;

                runtimeInputs = [
                  coreutils
                  gamescope
                ];

                text = ''
                  if [[ $# -eq 0 ]]; then
                    echo 'Usage: ${name} command [args...]' >&2
                    exit 2
                  fi

                  unset PROTON_ENABLE_WAYLAND DISABLE_GAMESCOPE_WSI ENABLE_GAMESCOPE_WSI

                  export VK_DRIVER_FILES=/run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json
                  exec gamescope --backend wayland --force-composition --force-windows-fullscreen \
                    -w ${width} -h ${height} -W ${width} -H ${height} -f --prefer-vk-device 10de:2c05 \
                    ${flags} -- env -u WAYLAND_DEBUG \
                    ENABLE_GAMESCOPE_WSI=1 PROTON_ENABLE_HDR=1 "$@"
                '';
              }
            )
            [
              {
                flags = "";
                name = "gamescope-game-sdr";
              }
              {
                flags = "--hdr-enabled --mangoapp";
                name = "gamescope-game-hdr-mango";
              }
              {
                flags = "--hdr-enabled";
                name = "gamescope-game-hdr";
              }
              {
                flags = "--mangoapp";
                name = "gamescope-game-sdr-mango";
              }
            ]
        );
    };

    programs = {
      gamemode.enable = true;
      gamescope.enable = true;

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
