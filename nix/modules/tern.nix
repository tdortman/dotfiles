{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  inherit (config.custom.common) username;
  cfg = config.custom.tern;
  # Tern itself is installed system-wide, so `tern` resolves via the user PATH.
  tern-focus = pkgs.writeShellApplication {
    name = "tern-focus";
    runtimeInputs = [ pkgs.kdotool ];

    text = ''
      window=$(kdotool search --limit 1 --class '^so\.stencil\.tern$')

      if [[ -n $window ]]; then
        exec kdotool windowactivate "$window"
      fi

      exec tern
    '';
  };
  tern-terminal = pkgs.writeShellApplication {
    name = "tern-terminal";
    runtimeInputs = [ pkgs.kdotool ];

    text = ''
      window=$(kdotool search --limit 1 --class '^so\.stencil\.tern$')
      if [[ -z $window ]]; then
        exec tern "$@"
      fi

      args=(new tab --cwd "$PWD")
      if (( $# )); then
        if [[ $1 != -e || $# -lt 2 ]]; then
          echo "Usage: tern-terminal [-e COMMAND [ARGS...]]" >&2
          exit 2
        fi
        shift
        args+=(-- "$@")
      fi

      # Give the window focus before selecting its new tab.
      kdotool windowactivate "$window"
      block=$(tern "''${args[@]}")
      exec tern focus "$block"
    '';
  };
in
{
  options.custom.tern = {
    enable = lib.mkEnableOption "Tern terminal integration and focus shortcut";

    autoStart = lib.mkEnableOption "opening a Tern window at login" // {
      default = true;
    };

    remote = lib.mkEnableOption "Tern's remote server for the primary user";
    remoteLan = lib.mkEnableOption "Tern remote access from private network addresses";
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${username} =
      { config, ... }:
      {
        agent-sandbox.tern-oauth.enable = true;

        home = {
          # Tern and omp replace an environment that does not match their Ghidra with a real
          # directory, which home.file would refuse to overwrite.
          activation.ternPyghidra = inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            run mkdir -p "$HOME/.omp/agent/ghidra"
            for env in ${pkgs.custom.tern.pyghidra}/pyghidra-*; do
              run rm -rf "$HOME/.omp/agent/ghidra/''${env##*/}"
              run ln -s "$env" "$HOME/.omp/agent/ghidra/"
            done
          '';

          # A Tern release that breaks one of the plugins fails the home's build, and so does an
          # agy-account that no longer rotates the accounts of Tern's Antigravity agents.
          extraDependencies = [
            pkgs.custom.agy-account-checks
            pkgs.custom.tern-plugin-checks
          ];

          packages = [ tern-terminal ];
        };

        programs.plasma = {
          # KDE launches terminals in the requested directory as the working directory.
          configFile.kdeglobals.General = {
            TerminalApplication = "tern-terminal";
            TerminalService = "tern-terminal.desktop";
          };

          shortcuts."services/tern-focus.desktop"._launch = "Meta+Return";
        };

        # Mirrors the unit `tern remote install --user` writes, but follows the current package.
        # Direct LAN connections only: no relay, STUN lookup or router port mapping.
        systemd.user.services.tern-remote = lib.mkIf cfg.remote {
          Install.WantedBy = [ "default.target" ];

          Service = {
            Type = "exec";
            ExecStart = "${lib.getExe pkgs.custom.tern} remote serve --user --state-dir ${config.xdg.configHome}/tern --relay none --no-stun --no-portmap";
            # The session daemon and its shells outlive the server; a stop signals only the server.
            KillMode = "process";
            Restart = "on-failure";
            RestartPreventExitStatus = 2;
            RestartSec = 2;
            TimeoutStopSec = 10;
          };

          Unit = {
            Description = "Tern remote sessions (this user)";
            StartLimitBurst = 10;
            StartLimitIntervalSec = 60;
          };
        };

        xdg = {
          configFile = {
            # Tern's Start at login entry only starts the daemon; a window also starts it.
            "autostart/so.stencil.tern.login.desktop" = lib.mkIf cfg.autoStart {
              text = ''
                [Desktop Entry]
                Type=Application
                Name=Tern
                Exec=tern
                NoDisplay=true
                X-GNOME-Autostart-enabled=true
              '';
            };

            # Tern refuses a sheet's url() that leads out of its plugin's directory,
            # so each plugin links whole, icons included.
            "tern/plugins/material-file-icons".source =
              "${pkgs.custom.tern-material-icons}/material-file-icons";

            "tern/plugins/material-folder-icons".source =
              "${pkgs.custom.tern-material-icons}/material-folder-icons";
          };

          desktopEntries = {
            tern-focus = {
              comment = "Focus Tern, or launch it if it isn't running";
              exec = lib.getExe tern-focus;
              name = "Focus or launch Tern";
              noDisplay = true;
              startupNotify = false;
            };

            tern-terminal = {
              categories = [
                "System"
                "TerminalEmulator"
              ];

              comment = "Open and focus a terminal tab in the existing Tern window";
              exec = lib.getExe tern-terminal;
              icon = "so.stencil.tern";
              name = "Tern (new tab)";
              noDisplay = true;
              settings.X-TerminalArgExec = "-e";
              startupNotify = false;
              terminal = false;
            };
          };
        };
      };

    networking.firewall.extraCommands = lib.mkIf cfg.remoteLan ''
      for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do
        iptables -A nixos-fw -p udp -s "$net" --dport 8376 -j nixos-fw-accept
      done
      for net in fc00::/7 fe80::/10; do
        ip6tables -A nixos-fw -p udp -s "$net" --dport 8376 -j nixos-fw-accept
      done
    '';
  };
}
