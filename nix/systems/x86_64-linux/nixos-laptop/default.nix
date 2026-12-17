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
    airvpn-presharedkey.file = inputs.self + /nix/secrets/airvpn-presharedkey.age;
    airvpn-privatekey.file = inputs.self + /nix/secrets/airvpn-privatekey.age;
    jgu-vpn-swanctl.file = inputs.self + /nix/secrets/jgu-vpn-swanctl.age;
    "nextdns-resolved.conf".file = inputs.self + /nix/secrets/nextdns-resolved.conf.age;
    restic-password.file = inputs.self + /nix/secrets/restic-password.age;
  };

  agent-sandbox = {
    enable = true;

    gates = {
      filesystem.enable = true;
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
          package = agents.cursor-agent;

          launchArgs.sandboxed = [
            "--force"
            "--approve-mcps"
          ];

          readwriteDirs = [
            "~/.cursor"
            "~/.config/cursor"
            "~/.cache/cursor-compile-cache"
          ];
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
          package = inputs.omp.packages.${system}.default;

          launchHook =
            let
              hook = ''
                unset XDG_DATA_HOME
                export GHIDRA_INSTALL_DIR="${pkgs.ghidra}/lib/ghidra"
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
    mime.librewolf.enable = true;

    nextdns = {
      enable = true;
      configFile = config.age.secrets."nextdns-resolved.conf".path;
      hostName = "NixOS--Laptop";
    };

    onepassword = {
      enable = true;
      user = config.custom.common.username;
    };

    spicetify.enable = true;

    vpn-run = {
      enable = true;
      allowedUsers = [ config.custom.common.username ];
      defaultInterface = "wg0";
    };
  };

  environment = {
    systemPackages = with pkgs; [
      (custom.discord-phoenix.override { withSunbird = true; })
      (discord.override {
        commandLineArgs = "--enable-blink-features=MiddleClickAutoscroll";
        withVencord = true;
      })
      btrfs-progs
      custom.artcraft
      custom.danbooru-rs
      custom.fluxer
      custom.lathe
      custom.rea
      custom.shiru
      custom.tern
      ghostty
      glib
      google-chrome # Used by antigravity
      gvfs
      inputs.agenix.packages."${system}".default
      kdePackages.xdg-desktop-portal-kde
      libfido2 # fido2-token/-cred/-assert, used by teams-for-linux WebAuthn
      libnotify
      libreoffice-qt6
      librewolf
      master.antigravity-ide-fhs
      master.code-cursor-fhs
      mpv
      nheko
      ntfs3g
      qpwgraph
      rnote
      samba
      teams-for-linux
      vlc
      xdg-desktop-portal
      xdg-utils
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

    printers = {
      ensureDefaultPrinter = "HP_LaserJet_M402dn";

      ensurePrinters = [
        {
          deviceUri = "ipp://172.16.61.15/ipp/print";
          model = "everywhere";
          name = "HP_LaserJet_M402dn";
        }
      ];
    };

    sensor.iio.enable = true;
  };

  networking = {
    hostName = "nixos-laptop";
    networkmanager.enable = true;

    wireguard.interfaces = {
      wg0 = {
        allowedIPsAsRoutes = false;
        dynamicEndpointRefreshSeconds = 300;
        ips = [ "10.14.0.2/16" ];

        peers = [
          {
            allowedIPs = [
              "0.0.0.0/0"
              "::/0"
            ];

            # The first refresh can run before Wi-Fi is up; retry soon instead of after 300 s.
            dynamicEndpointRefreshRestartSeconds = 10;
            endpoint = "de-fra.prod.surfshark.com:51820";
            publicKey = "fJDA+OA6jzQxfRcoHfC27xz7m3C8/590fRjpntzSpGo=";
          }
        ];

        privateKeyFile = "/home/${config.custom.common.username}/.config/wireguard/privatekey";
      };

      wg1 = {
        allowedIPsAsRoutes = false;
        dynamicEndpointRefreshSeconds = 300;
        ips = [ "10.183.233.232/32" ];

        peers = [
          {
            allowedIPs = [
              "0.0.0.0/0"
              "::/0"
            ];

            # The first refresh can run before Wi-Fi is up; retry soon instead of after 300 s.
            dynamicEndpointRefreshRestartSeconds = 10;
            endpoint = "de3.vpn.airdns.org:51820";
            persistentKeepalive = 15;
            presharedKeyFile = toString config.age.secrets."airvpn-presharedkey".path;
            publicKey = "PyLCXAQT8KkM4T+dUsOQfn+Ub3pGxfGlxkIApuig+hk=";
          }
        ];

        privateKeyFile = toString config.age.secrets."airvpn-privatekey".path;
      };
    };
  };

  nixpkgs.overlays = [
    # Fingerprint reader needs fork (04f3:0c4c)
    (_: prev: {
      fprintd = prev.fprintd.overrideAttrs (oldAttrs: {
        patches = (oldAttrs.patches or [ ]) ++ [
          (prev.writeText "fprintd-optional-too-fast-retry.patch" (
            builtins.concatStringsSep "\n" [
              "diff --git a/src/device.c b/src/device.c"
              "--- a/src/device.c"
              "+++ b/src/device.c"
              "@@ -602,8 +602,10 @@ verify_result_to_name (FpDevice *rdev, gboolean match, GError *error)"
              "         case FP_DEVICE_RETRY_REMOVE_FINGER:"
              "           return \"verify-remove-and-retry\";"
              ""
              "+#ifdef FP_DEVICE_RETRY_TOO_FAST"
              "         case FP_DEVICE_RETRY_TOO_FAST:"
              "           return \"verify-too-fast\";"
              "+#endif"
              ""
              "         default:"
              "           return \"verify-retry-scan\";"
              "@@ -654,8 +656,10 @@ enroll_result_to_name (gboolean completed, gboolean enrolled, GError *error)"
              "         case FP_DEVICE_RETRY_REMOVE_FINGER:"
              "           return \"enroll-remove-and-retry\";"
              ""
              "+#ifdef FP_DEVICE_RETRY_TOO_FAST"
              "         case FP_DEVICE_RETRY_TOO_FAST:"
              "           return \"enroll-too-fast\";"
              "+#endif"
              ""
              "         default:"
              "           return \"enroll-retry-scan\";"
              ""
            ]
          ))
        ];
      });

      libfprint = prev.libfprint.overrideAttrs (oldAttrs: {
        version = "1.94.9"; # fprintd requires libfprint-2.pc to report >= 1.94.9

        src = prev.fetchFromGitLab {
          domain = "gitlab.freedesktop.org";
          owner = "depau";
          repo = "libfprint";
          rev = "elanmoc2-working";
          hash = "sha256-uYT1qQK5Hv4AcX9AT9jc36oygiOnpoVh7W4bdsiXWog=";
        };

        buildInputs = oldAttrs.buildInputs ++ [ prev.nss ];
        patches = [ ];

        postPatch = (oldAttrs.postPatch or "") + ''
          substituteInPlace meson.build \
            --replace-fail "version: '1.94.7'" "version: '1.94.9'"
        '';
      });
    })
  ];

  programs = {
    dconf.enable = true;
    mtr.enable = true;
    thunderbird.enable = true;
    virt-manager.enable = true;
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

    gvfs.enable = true;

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

    printing = {
      browsed.enable = false;
      drivers = with pkgs; [ cups-filters ];
      enable = true;
    };

    ratbagd.enable = true;
    udisks2.enable = true;
  };

  system.stateVersion = "26.11";

  # `lpadmin -m everywhere` asks the printer for its capabilities, and the printer only answers
  # on its own network. Elsewhere, keep the queue as it is instead of failing cups.service.
  systemd.services.cups.postStart = lib.mkBefore ''
    if ! timeout 2 ${pkgs.runtimeShell} -c ': </dev/tcp/172.16.61.15/631' 2>/dev/null; then
      echo "Printer unreachable, skipping CUPS provisioning."
      exit 0
    fi
  '';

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
