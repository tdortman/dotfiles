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
      resources.enable = true;
      syscalls.enable = true;
    };

    network = {
      enable = true;

      egressInterfaces.jgu0 = [
        "134.93.0.0/16" # JGU
        "131.246.0.0/16" # RPTU
      ];

      httpProxy = {
        enable = true;
        http3.enable = true;

        websocketHttp11Urls = [
          "https://api.openai.com/v1/live/rtc_*"
        ];
      };

      loopback.tcpPorts = [
        3080 # DSH
      ];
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
          package = agents.dsh;

          readwriteDirs = [
            "~/.dsh"
            "~/.local/share/ponytail/skills"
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
          package = pkgs.omp;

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

  boot = {
    kernelModules = [ "i915" ];
    kernelPackages = pkgs.linuxPackages_latest;
  };

  custom = {
    arr-stack.enable = true;

    audio = {
      enable = true;
      input = "alsa_input.usb-Antlion_Audio_Antlion_USB_adapter_20180707-00.mono-fallback";
      inputChannels = "mono";
      output = "alsa_output.usb-Schiit_Audio_Schiit_Modi_Uber-00.analog-stereo";
      mutedInputs = [ "alsa_input.usb-046d_Brio_100_2602ZBR396W8-02.mono-fallback" ];

      appCategories = {
        Browser.appNames = [ "LibreWolf" ];

        Discord = {
          appNames = [
            "Discord.*"
            "Slack.*"
          ];

          binaries = [
            ".Discord-wrapped"
            "fluxer"
          ];
        };

        Music.appNames = [
          "foobar2000 Application"
          "spotify"
        ];

        System = { };
      };

      fallbackCategory = "System";

      eq = {
        enable = true;
        file = "/home/${config.custom.common.username}/.local/share/auto_eq/hd6xx_he-1_parametric.txt";
      };

      micProcess = {
        enable = true;

        compressor = {
          attackTime = 10.6;
          makeupGain = 5.9;
          ratio = 4.0;
          releaseTime = 500;
          threshold = -18.3;
        };

        vadThreshold = 50.0;
      };
    };

    backups = {
      flatpakApps = [ "com.core447.StreamController" ];
      librewolfProfile = "f9ugjznf.default";

      local = {
        device = "/dev/disk/by-uuid/dfbdb886-3344-4e83-8403-f5ea43187f61";
        enable = true;
        fsType = "btrfs";
        timer = "*-*-* 18:00:00";
      };

      passwordFile = config.age.secrets.restic-password.path;
      remote.enable = true;
      snapshots.enable = true;
    };

    common.ternRemoteLan = true;
    disableWakeFromHibernate.enable = true;

    display-layout = {
      enable = true;
      ddc.enable = true;

      layouts = [
        {
          disabledOutputs = [ "DP-4" ];
          name = "intel";

          outputs = [
            {
              input = 15;
              output = "DP-1";
              gpu = "0000:07:00.0";
              primary = true;
              scale = 1.3;
            }
            {
              output = "DP-2";
              gpu = "0000:07:00.0";
            }
          ];
        }
        {
          disabledOutputs = [ "DP-4" ];
          name = "nvidia";

          outputs = [
            {
              input = 17;
              output = "HDMI-A-5";

              ddcControl = {
                output = "DP-1";
                gpu = "0000:07:00.0";
              };

              gpu = "0000:0d:00.0";
              primary = true;
              scale = 1.0;
            }
            {
              output = "DP-2";
              gpu = "0000:07:00.0";
            }
          ];
        }
      ];

      loginLayout = "intel";
    };

    flatpak = {
      enable = true;
      extraOverrides."com.gitbutler.gitbutler".Environment.WEBKIT_DISABLE_DMABUF_RENDERER = "1";

      packages = [
        "com.gitbutler.gitbutler"
        "com.github.jeromerobert.pdfarranger"
        "com.surfshark.Surfshark"
      ];
    };

    gaming.enable = true;

    hdr = {
      enable = true;
      extraScripts = true;
    };

    intel.enable = true;

    jgu-vpn = {
      enable = true;
      autoStart = false;

      dnsServers = [
        "134.93.144.2"
        "134.93.144.3"
      ];

      secretsFile = config.age.secrets."jgu-vpn-swanctl".path;
      username = "tdortman@uni-mainz.de";
    };

    kde = {
      enable = true;
      patches.enable = true;
    };

    mime.enable = true;

    nextdns = {
      enable = true;
      configFile = config.age.secrets."nextdns-resolved.conf".path;
      hostName = "NixOS--PC";
    };

    nvidia = {
      cuda.enable = true;

      driver = {
        enable = true;
        package = config.boot.kernelPackages.nvidiaPackages.latest;

        resetBeforeResume = {
          enable = true;
          pciAddress = "0000:0d:00.0";
        };
      };
    };

    onepassword = {
      enable = true;
      user = config.custom.common.username;
    };

    openrgb.enable = true;

    qbittorrent = {
      enable = true;
      port = 32882;

      webui = {
        hashedPassword = "@ByteArray(ld9tpxX1BfxpzgEImGXLJA==:yxC2mw6+EfF14jJNV9ppuS0sqNas7ENWXAccUu+gCVNP0h7NokJA1dgnkoWejmDfp5mq6OEFXEHPGkLJNUZNiw==)";
        port = 8080;
        username = "admin";
      };

      wireguard.interface = "wg0";
    };

    spicetify.enable = true;
    thunderbird.enable = true;

    vpn-run = {
      enable = true;
      allowedUsers = [ config.custom.common.username ];
      defaultInterface = "wg0";
    };
  };

  environment = {
    sessionVariables = {
      CARGO_BUILD_JOBS = 22;
      CARGO_MAKEFLAGS = "-j 22";
      CMAKE_CUDA_COMPILER_LAUNCHER = lib.getExe pkgs.kache;
      CMAKE_CXX_COMPILER_LAUNCHER = lib.getExe pkgs.kache;
      CMAKE_C_COMPILER_LAUNCHER = lib.getExe pkgs.kache;
      CODEX_CLI_PATH = "/run/current-system/sw/bin/codex";
      KACHE_FALLBACK = lib.getExe pkgs.sccache;
      # Stable PCI selection keeps the desktop on Arc regardless of DRM enumeration.
      KWIN_DRM_DEVICES = "/dev/dri/intel-arc:/dev/dri/nvidia-gaming";
      # omp's built-in llama.cpp discovery defaults to :8080, which the qBittorrent web UI holds.
      LLAMA_CPP_BASE_URL = "http://127.0.0.1:${toString config.services.llama-cpp.settings.port}";
      MAKEFLAGS = "-j 22";
      MOZ_ENABLE_WAYLAND = 1;
      NINJAFLAGS = "-j 22";
      NIXOS_OZONE_WL = "1";
      # Read by Nix's cc-wrapper, so every gcc/clang link (cmake, make, ninja, cargo) in devShells uses mold.
      # gcc rejects paths in -fuse-ld; -B makes it pick the wrapped ld.mold, keeping Nix rpath handling.
      NIX_CFLAGS_LINK = "-B${pkgs.mold}/bin -fuse-ld=mold";
      RUSTC_WRAPPER = lib.getExe pkgs.kache;
      SCCACHE_CACHE_SIZE = "50G";
      SCCACHE_DIR = "$HOME/.cache/sccache";
    };

    systemPackages =
      with pkgs;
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
                -w 3840 -h 2160 -W 3840 -H 2160 -f --prefer-vk-device 10de:2c05 \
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
      ++ [
        (custom.discord-phoenix.override { withSunbird = true; })
        (discord.override {
          enableAutoscroll = true;
          withVencord = true;
        })
        antigravity-ide-fhs
        btrfs-progs
        code-cursor-fhs
        cuda.llama-cpp
        cuda.lmstudio
        custom.artcraft
        custom.danbooru-rs
        custom.fluxer
        custom.lathe
        custom.rea
        custom.shiru
        custom.tern
        dbeaver-bin
        ghidra
        ghostty
        glib
        google-chrome # Used by antigravity
        gvfs
        inputs.agenix.packages."${system}".default
        # inputs.codex-desktop-linux.packages.${system}.codex-desktop-maximal-directory-watch
        kdePackages.xdg-desktop-portal-kde
        libfido2 # fido2-token/-cred/-assert, used by teams-for-linux WebAuthn
        libnotify
        libratbag
        libreoffice-qt6
        librewolf
        lsfg-vk
        lsfg-vk-ui
        mpv
        nheko
        ntfs3g
        piper
        podman-compose
        samba
        teams-for-linux
        unblob
        vlc
        winboat
        xdg-desktop-portal
        xdg-utils
      ]
      ++ (with inputs.llm-agents.packages.${system}; [
        (t3code.override { providerPackages = [ ]; }).desktop
      ]);
  };

  hardware = {
    bluetooth = {
      enable = true;
      input.General.UserspaceHID = false;
      powerOnBoot = true;
      settings.General.Experimental = true;
    };

    firmware = with pkgs; [
      rtl8761b-firmware
    ];

    logitech.wireless.enable = true;

    nvidia.prime = {
      intelBusId = "PCI:7:0:0";
      nvidiaBusId = "PCI:13:0:0";

      offload = {
        enable = true;
        enableOffloadCmd = true;
      };
    };

    nvidia-container-toolkit.enable = true;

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
  };

  networking = {
    hostName = "nixos-pc";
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

            # The first refresh can run before the network is up; retry soon instead of after 300 s.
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

            # The first refresh can run before the network is up; retry soon instead of after 300 s.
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

  nix.settings.cores = 22;

  programs = {
    dconf.enable = true;
    mtr.enable = true;
    streamcontroller.enable = true;
    thunderbird.enable = true;
    virt-manager.enable = true;
  };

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
      # No font-size: kmscon then fits the font to the screen, alike on the framebuffer
      # before i915 loads and on every monitor after.
      font-name = "ComicCodeLigatures Nerd Font Mono";
      hwaccel = true;
    };

    lact = {
      enable = true;

      # The NVIDIA card's limit is set by nvidia-power-limit.service.
      settings = {
        apply_settings_timer = 5;
        auto_switch_profiles = false;

        daemon = {
          admin_group = "wheel";
          disable_clocks_cleanup = false;
          log_level = "info";
        };

        gpus."8086:56A5-172F:3943-0000:07:00.0" = {
          fan_control_enabled = false;
          power_cap = 43.0;
        };

        version = 7;
      };
    };

    libinput.enable = true;

    llama-cpp = {
      enable = true;
      package = pkgs.cuda.llama-cpp;

      # Router mode loads a model on the first request naming it; POST /models/unload frees the GPU
      # on demand without root.
      settings = {
        # Cadence at full context and HIP do not fit in 16 GB together, so loading one evicts the other.
        models-max = 1;

        models-preset = pkgs.writeText "llama-models.ini" (
          lib.generators.toINIWithGlobalSection { } {
            globalSection.version = 1;

            sections = {
              # Sampling and thinking-off follow the Cadence-9B model card; repeat-last-n spans the
              # whole context like vLLM's repetition_penalty. q8_0 KV fits the full 262k context in 16 GB.
              cadence-9b = {
                cache-type-k = "q8_0";
                cache-type-v = "q8_0";
                ctx-size = 262144;
                flash-attn = "on";
                min-p = 0.05;

                model = "${pkgs.fetchurl {
                  hash = "sha256-cfMHvT2Szh00aeRTfIsViienLCytNPC1dqaNwd2caCA=";
                  url = "https://huggingface.co/bartowski/abhisheke203_cadence-9b-GGUF/resolve/22d452aa4e02a8218afda394e4ad8e0e96ddeb3c/abhisheke203_cadence-9b-Q8_0.gguf";
                }}";

                n-gpu-layers = 99;
                reasoning = "off";
                repeat-last-n = 262144;
                repeat-penalty = 1.02;
                temp = 0.9;
                top-p = 1.0;
              };

              # HIP (arXiv 2605.19516): the paper's paraphraser LoRA on its Qwen3-14B base, driven by
              # ~/.local/bin/hip, which sends the paper's sampling with every request.
              hip-14b = {
                cache-type-k = "q8_0";
                cache-type-v = "q8_0";
                ctx-size = 8192;
                flash-attn = "on";

                # The adapter is released as PEFT safetensors; llama.cpp loads LoRA adapters as GGUF.
                lora = "${pkgs.runCommand "qwen3-14b-base-hip-lora-f16.gguf"
                  {
                    nativeBuildInputs = [
                      (pkgs.python3.withPackages (
                        ps: with ps; [
                          numpy
                          pyyaml
                          requests
                          safetensors
                          sentencepiece
                          torch
                          tqdm
                          transformers
                        ]
                      ))
                    ];
                  }
                  ''
                    mkdir adapter base

                    ln -s ${
                      pkgs.fetchurl {
                        hash = "sha256-a1Jj33uz8C4Q+6Uettd6mYwGSCo+G5x/HV4xaSzNHfc=";
                        url = "https://huggingface.co/YixuanEvenXu/Qwen3-14B-Base-HIP-adapter/resolve/1ea1ba7672897b4aadf47832dc0bc123a6275165/adapter_config.json";
                      }
                    } adapter/adapter_config.json

                    ln -s ${
                      pkgs.fetchurl {
                        hash = "sha256-i9WwxAfcXjb3h1fnjUmiIhwgLNzbpO/sRSwdq5bRkyE=";
                        url = "https://huggingface.co/YixuanEvenXu/Qwen3-14B-Base-HIP-adapter/resolve/1ea1ba7672897b4aadf47832dc0bc123a6275165/adapter_model.safetensors";
                      }
                    } adapter/adapter_model.safetensors

                    # The converter needs only the base model's config, not its weights.
                    ln -s ${
                      pkgs.fetchurl {
                        hash = "sha256-62V3HI8Qj4jk2H93HhydQLfjW8gHC+jJckbJRGzN8Xk=";
                        url = "https://huggingface.co/Qwen/Qwen3-14B-Base/resolve/0b0bd3732e2c374d483664439ea334928b65f304/config.json";
                      }
                    } base/config.json

                    HOME=$TMPDIR PYTHONPATH=${config.services.llama-cpp.package.src}/gguf-py python \
                      ${config.services.llama-cpp.package.src}/convert_lora_to_gguf.py \
                      --base base --outtype f16 --outfile $out adapter
                  ''
                }";

                model = "${pkgs.fetchurl {
                  hash = "sha256-X+pCypyOgyc+NHRO+5oesSHiEuElrPhWUkPYOPzZus8=";
                  url = "https://huggingface.co/mradermacher/Qwen3-14B-Base-GGUF/resolve/7c835dd1a0c22634be5569f4d583279c7eb9cae0/Qwen3-14B-Base.Q6_K.gguf";
                }}";

                n-gpu-layers = 99;
                parallel = 2;
              };
            };
          }
        );

        port = 8091;
        sleep-idle-seconds = 300;
      };
    };

    printing = {
      browsed.enable = false;
      drivers = with pkgs; [ cups-filters ];
      enable = true;
    };

    ratbagd.enable = true;

    udev.extraRules = ''
      # Colon-free aliases avoid escaping PCI paths in KWin's device list.
      SUBSYSTEM=="drm", KERNEL=="card[0-9]*", KERNELS=="0000:07:00.0", SYMLINK+="dri/intel-arc"
      SUBSYSTEM=="drm", KERNEL=="card[0-9]*", KERNELS=="0000:0d:00.0", SYMLINK+="dri/nvidia-gaming"

      # StreamController text input
      KERNEL=="uinput", SUBSYSTEM=="misc", OPTIONS+="static_node=uinput", TAG+="uaccess", GROUP="input", MODE="0660"
    '';

    udisks2.enable = true;
  };

  services.kache = {
    enable = true;
    rustcWrapper = true;
  };

  system.stateVersion = "25.05";

  # `lpadmin -m everywhere` asks the printer for its capabilities, and the printer only answers
  # while it is switched on. Otherwise, keep the queue as it is instead of failing cups.service.
  systemd.services.cups.postStart = lib.mkBefore ''
    if ! timeout 2 ${pkgs.runtimeShell} -c ': </dev/tcp/172.16.61.15/631' 2>/dev/null; then
      echo "Printer unreachable, skipping CUPS provisioning."
      exit 0
    fi
  '';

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
