{
  config,
  lib,
  pkgs,
  inputs,
  system,
  ...
}:

{
  imports = [
    ./disko.nix
    ./hardware-configuration.nix
  ];

  age.secrets = {
    jgu-vpn-swanctl.file = inputs.self + /nix/secrets/jgu-vpn-swanctl.age;
    "nextdns-resolved.conf".file = inputs.self + /nix/secrets/nextdns-resolved.conf.age;
    restic-password.file = inputs.self + /nix/secrets/restic-password.age;
  };

  agent-sandbox = {
    enable = true;

    gates = {
      resources.enable = true;
      syscalls.enable = true;
    };

    network = {
      enable = true;

      httpProxy = {
        enable = true;

        websocketHttp11Urls = [
          "https://api.openai.com/v1/live/rtc_*"
        ];
      };
    };

    packages =
      let
        agents = inputs.llm-agents.packages.${system};
      in
      [
        {
          package = agents.antigravity-cli;
          launchArgs.sandboxed = [ "--dangerously-skip-permissions" ];

          readwriteDirs = [
            "~/.gemini"
            "~/.config/antigravity"
          ];
        }
        {
          package = agents.codex;

          # Config overrides, because every subcommand accepts them.
          launchArgs.sandboxed = [
            "-c"
            ''approval_policy="never"''
            "-c"
            ''sandbox_mode="danger-full-access"''
          ];

          readwriteDirs = [ "~/.codex" ];
        }
        {
          package = agents.mistral-vibe;

          binaries = [
            {
              launchArgs.sandboxed = [ "--auto-approve" ];
              name = "vibe";
            }
            "vibe-acp"
            "vibe-app-server"
          ];

          readwriteDirs = [
            "~/.vibe"
            "~/.local/state/mistralai-vibe-harness"
          ];
        }
        {
          package = agents.opencode2;

          # An allow-all rule after the user's config. The root `--auto` flag
          # would do it too, but makes every subcommand fail.
          launchHook.sandboxed = ''
            export OPENCODE_CONFIG_CONTENT='{"permission":"allow"}'
          '';

          readonlyFiles = [
            "~/.config/cursor/auth.json" # For opencode-cursor
          ];

          readwriteDirs = [
            "~/.config/opencode"
            "~/.local/share/opencode"
            "~/.local/state/opencode"
            "~/.local/share/zoxide"
            "~/.cache/opencode"
            "~/.opencode"

            # cursor-acp
            "~/.opencode-cursor"
            "~/.local/share/cursor-agent"
          ];
        }
        {
          package = pkgs.omp;

          launchHook =
            let
              hook = ''
                unset XDG_DATA_HOME
                # Tern and omp share one PyGhidra environment, which is tied to this Ghidra.
                export GHIDRA_INSTALL_DIR="${pkgs.custom.tern.ghidra}/lib/ghidra"
                export JAVA_HOME="${pkgs.jdk25}/lib/openjdk"
                export LD_LIBRARY_PATH="${
                  lib.makeLibraryPath [
                    pkgs.stdenv.cc.cc.lib
                    # Bun.secrets dlopens libsecret and glib by soname.
                    pkgs.libsecret
                    pkgs.glib
                  ]
                }''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
              '';
            in
            {
              sandboxed = hook;
              unsandboxed = hook;
            };

          readwriteDirs = [
            "~/.omp"
            "~/.cache/omp"
            "~/.local/state/omp"
          ];
        }
      ];

    policy = {
      dbus.enable = true;
      pauseClockWhileFrozen = true;
    };

    readonlyDirs = [
      "~/.local/bin"
      "/lib64"
      "/usr/lib"
      "~/.config/agent-sandbox"
    ];

    readonlyFiles = [
      "~/.gitconfig"
      "~/.1password/agent.sock"
      "/usr/bin/env"
    ];

    readwriteDirs = [
      "~/.agents"
    ];

    sudoPolicy = "approve";
  };

  boot.kernelPackages = pkgs.linuxPackages_latest;

  custom = {
    backups.snapshots.enable = true;
    common.ternRemoteLan = true;
    fingerprint.enable = true;

    flatpak = {
      enable = true;
      extraOverrides."com.gitbutler.gitbutler".Environment.WEBKIT_DISABLE_DMABUF_RENDERER = "1";

      packages = [
        "com.gitbutler.gitbutler"
        "com.surfshark.Surfshark"
      ];
    };

    intel.enable = true;

    jgu-vpn = {
      enable = true;

      dnsServers = [
        "134.93.144.2"
        "134.93.144.3"
      ];

      secretsFile = config.age.secrets."jgu-vpn-swanctl".path;
      username = "tdortman@uni-mainz.de";
    };

    kde.enable = true;
    mime.enable = true;

    nextdns = {
      enable = true;
      configFile = config.age.secrets."nextdns-resolved.conf".path;
      hostName = "NixOS--Laptop";
    };

    onepassword = {
      enable = true;
      user = config.custom.common.username;
    };

    printing.enable = true;
    thunderbird.enable = true;

    vpn-run = {
      enable = true;
      allowedUsers = [ config.custom.common.username ];
      defaultInterface = "wg0";
    };

    wireguard.enable = true;
  };

  environment = {
    systemPackages = with pkgs; [
      qpwgraph
      rnote
      xournalpp
    ];

    variables = {
      MOZ_DISABLE_RDD_SANDBOX = 1;
      # Setting gfx.webrender.compositor.force-enabled to true breaks the direct backend
      MOZ_ENABLE_WAYLAND = 1;
      NIXOS_OZONE_WL = "1";
    };
  };

  hardware = {
    bluetooth = {
      enable = true;
      powerOnBoot = true;
      settings.General.Experimental = true;
    };

    sensor.iio.enable = true;
  };

  networking = {
    hostName = "nixos-laptop";
    networkmanager.enable = true;
  };

  security.rtkit.enable = true;

  services = {
    avahi = {
      enable = true;
      nssmdns4 = true;
      openFirewall = true;
    };

    btrfs.autoScrub = {
      enable = true;
      fileSystems = [ "/" ];
      interval = "weekly";
    };

    kmscon.config = {
      font-name = "ComicCodeLigatures Nerd Font Mono";
      font-size = 30;
      hwaccel = true;
    };

    libinput.enable = true;

    # Let KDE PowerDevil own lid/power policy. logind should only watch the
    # hardware events, not race PowerDevil with a second hibernate request.
    logind.settings.Login = {
      HandleLidSwitch = "ignore";
      HandleLidSwitchDocked = "ignore";
      HandleLidSwitchExternalPower = "ignore";
      HandlePowerKey = "ignore";
    };

    openssh = {
      enable = true;

      settings = {
        KbdInteractiveAuthentication = false;
        PasswordAuthentication = false;
        PermitRootLogin = "no";
      };
    };

    pipewire = {
      alsa.enable = true;
      enable = true;

      extraLadspaPackages = [
        pkgs.ladspaPlugins
      ];

      pulse.enable = true;
      wireplumber.enable = true;
    };

    ratbagd.enable = true;
    udisks2.enable = true;
  };

  system.stateVersion = "26.11";
  # Set through KDE/timedatectl so it can follow travel; null leaves /etc/localtime mutable.
  time.timeZone = null;

  users.users.${config.custom.common.username}.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPsuU+Rg+TC1KPcooUpCGZg+gAvugJjRd0y+dMz1XwoD"
  ];

  virtualisation = {
    containers.enable = true;

    podman = {
      enable = true;
      defaultNetwork.settings.dns_enabled = true;
      dockerCompat = true;
    };
  };

  virtualisation.libvirtd = {
    enable = true;
    qemu.vhostUserPackages = with pkgs; [ virtiofsd ];
  };

  xdg.portal.xdgOpenUsePortal = true;
}
