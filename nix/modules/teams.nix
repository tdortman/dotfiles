{
  config,
  lib,
  ...
}:

let
  cfg = config.custom.teams;
in
{
  options.custom.teams = {
    enable = lib.mkEnableOption "Teams for Linux config and minimized login autostart";
    camera1080p = lib.mkEnableOption "forcing 1080p MJPEG camera capture in Teams";
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${config.custom.common.username} = {
      programs.plasma.startup.startupScript.teams = {
        runAlways = true;

        text = ''
          setsid teams-for-linux --wayland --window.minimized &
        '';
      };

      xdg.configFile."teams-for-linux/config.json".text = builtins.toJSON (
        {
          auth = {
            # Clicking Teams' stale "sign in again" banner recovers in-app, keeping
            # ESTSAUTHPERSISTENT so it is a one-click re-login from the account picker
            # (the overlay drops the automatic reload, so the banner can be ignored).
            reauthRecovery.enabled = true;
            # Electron/Chromium on Linux has no native FIDO2 backend
            # (electron/electron#24573), so teams-for-linux ships an opt-in
            # monkey-patch that shells out to the fido2-tools binaries.
            webauthn.enabled = true;
          };

          # Taskbar + KDE JobView progress bars and a completion notification.
          download.enabled = true;
          # Replaces the --enableIncomingCallToast CLI flag.
          incomingCalls.toast = true;
          # ADR-020 single-window profile switcher: one tray icon, warm sessions.
          # Mutually exclusive with auth.intune.enabled (which is off here).
          multiAccount.enabled = true;

          # [name, value] pairs; a bare string is a valueless switch.
          performance.electronCLIFlags = [
            [
              "enable-blink-features"
              "MiddleClickAutoscroll"
            ]
          ];
        }
        // lib.optionalAttrs cfg.camera1080p {
          # Brio 100 does 1920x1080@30 MJPEG but Teams' getUserMedia asks 720p.
          # Force 1080p capture
          media.camera.resolution = {
            enabled = true;
            height = 1080;
            mode = "override";
            width = 1920;
          };
        }
      );
    };
  };
}
