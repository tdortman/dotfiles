{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.custom.hdr;
  hdr-1000-script = pkgs.writeShellApplication {
    name = "hdr-1000";
    runtimeInputs = [ hdr-toggle-script ];

    text = ''
      exec hdr-toggle 1000 "$@"
    '';
  };
  hdr-500-script = pkgs.writeShellApplication {
    name = "hdr-500";
    runtimeInputs = [ hdr-toggle-script ];

    text = ''
      exec hdr-toggle 500 "$@"
    '';
  };
  hdr-disable-script = pkgs.writeShellApplication {
    name = "hdr-disable";
    runtimeInputs = [ hdr-toggle-script ];

    text = ''
      exec hdr-toggle disable "$@"
    '';
  };
  hdr-enable-script = pkgs.writeShellApplication {
    name = "hdr-enable";
    runtimeInputs = [ hdr-toggle-script ];

    text = ''
      exec hdr-toggle enable "$@"
    '';
  };
  hdr-toggle-script = pkgs.writeShellApplication {
    name = "hdr-toggle";

    runtimeEnv = {
      DEFAULT_ICC_PROFILE = cfg.defaultIccProfile;
      DEFAULT_OUTPUT = if cfg.defaultOutput == null then "" else cfg.defaultOutput;
      HDR_SDR_BRIGHTNESS = if cfg.sdrBrightness == null then "" else toString cfg.sdrBrightness;

      MONITOR_HDR_DEFAULT_MODE =
        if cfg.monitorMode == null || cfg.monitorMode.defaultMode == null then
          ""
        else
          cfg.monitorMode.defaultMode;

      MONITOR_HDR_MODE_OUTPUTS =
        if cfg.monitorMode == null then "" else lib.concatStringsSep "," cfg.monitorMode.outputs;
    };

    runtimeInputs =
      (with pkgs; [
        gawk
        gnused
        jq
        kdePackages.kscreen
      ])
      ++ lib.optionals (cfg.monitorMode != null) [ mo32u24-hdr-mode-script ]
      ++ lib.optionals (cfg.monitorMode != null && config.custom.display-layout.enable) [
        config.system.build.displayLayout
      ];

    text = builtins.readFile ./hdr-toggle.sh;
  };
  mo32u24-hdr-mode-script = pkgs.writeShellApplication {
    name = "mo32u24-hdr-mode";
    runtimeInputs = [ pkgs.python3 ];

    text = ''
      exec python3 ${./mo32u24-hdr-mode.py} \
        ${lib.escapeShellArg cfg.monitorMode.ddcGpu} \
        ${lib.escapeShellArg cfg.monitorMode.ddcOutput} \
        "$@"
    '';
  };
in

{
  options.custom.hdr = {
    enable = lib.mkEnableOption "KDE Plasma HDR toggling support";

    package = lib.mkOption {
      type = lib.types.package;
      default = hdr-toggle-script;
      defaultText = lib.literalExpression "hdr-toggle-script";

      description = ''
        The main hdr-toggle package to use.
      '';
    };

    defaultIccProfile = lib.mkOption {
      type = lib.types.str;
      example = "/home/user/.local/share/icc/my-display-profile.icc";
      default = "";

      description = ''
        Default ICC profile path to apply when HDR is disabled.
        Leave empty to skip ICC profile application.
      '';
    };

    defaultOutput = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      example = "HDMI-A-1";
      default = null;

      description = ''
        Default display output to use when no output is specified.
        When null (the default), the enabled, connected Plasma primary
        output ("primary" in 'kscreenctl list-outputs --json') is resolved at invocation.
        Use 'kscreenctl list-outputs' to list available outputs.
      '';
    };

    extraScripts = lib.mkEnableOption "extra helper scripts (hdr-enable, hdr-disable, and hdr-500/hdr-1000 when monitorMode is set)";

    monitorMode = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            ddcGpu = lib.mkOption {
              type = lib.types.str;
              example = "0000:07:00.0";
              description = "PCI address of the GPU carrying the monitor's DDC/CI I2C bus.";
            };

            ddcOutput = lib.mkOption {
              type = lib.types.str;
              example = "DP-1";
              description = "DRM connector name on ddcGpu carrying the monitor's DDC/CI bus.";
            };

            defaultMode = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.enum [
                  "500"
                  "1000"
                ]
              );

              default = "500";
              description = "HDR mode ensured by 'hdr-toggle enable' / 'toggle' on matching outputs. Null leaves the monitor mode alone.";
            };

            outputs = lib.mkOption {
              type = lib.types.listOf lib.types.str;

              example = [
                "DP-1"
                "HDMI-A-5"
              ];

              description = "KScreen output names corresponding to this monitor.";
            };
          };
        }
      );

      default = null;
      description = "Optional Gigabyte MO32U24 HDR mode switching (500 / 1000) via DDC/CI virtual OSD joystick.";
    };

    sdrBrightness = lib.mkOption {
      type = lib.types.nullOr (lib.types.ints.between 100 1000);
      example = 203;
      default = null;
      description = "SDR content brightness in nits applied via kscreenctl whenever HDR is enabled or switched. Null leaves KWin's saved value alone.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      cfg.package
      pkgs.vulkan-hdr-layer-kwin6
    ]
    ++ lib.optionals cfg.extraScripts (
      [
        hdr-enable-script
        hdr-disable-script
      ]
      ++ lib.optionals (cfg.monitorMode != null) [
        hdr-500-script
        hdr-1000-script
      ]
    )
    ++ (
      let
        mpv-hdr-auto-script = pkgs.writeShellApplication {
          name = "mpv-hdr-auto";

          runtimeInputs = [
            hdr-toggle-script
            mpv-hdr-script
          ];

          text = ''
            hdr-toggle enable
            mpv-hdr "$@"
            hdr-toggle disable
          '';
        };
        mpv-hdr-script = pkgs.writeShellApplication {
          name = "mpv-hdr";
          runtimeInputs = [ pkgs.mpv ];

          text = ''
            ENABLE_HDR_WSI=1 mpv           \
              --vo=gpu-next                \
              --target-colorspace-hint     \
              --gpu-api=vulkan             \
              --gpu-context=waylandvk "$@"
          '';
        };
      in
      [
        mpv-hdr-script
        mpv-hdr-auto-script
      ]
    );

    home-manager.users.${config.custom.common.username}.programs.plasma.shortcuts."services/net.local.hdr-toggle.desktop"._launch =
      "Meta+Alt+B";
  };
}
