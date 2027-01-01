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

  age.secrets.restic-password.file = inputs.self + /nix/secrets/restic-password.age;

  agent-sandbox = {
    network = {
      egressInterfaces.jgu0 = [
        "134.93.0.0/16" # JGU
        "131.246.0.0/16" # RPTU
      ];

      httpProxy.http3.enable = true;

      loopback.tcpPorts = [
        3080 # DSH
      ];
    };

    packages = [
      {
        package = inputs.llm-agents.packages.${system}.dsh;

        launchHook = {
          sandboxed = config.custom.agent-sandbox.commonLaunchHook;
          unsandboxed = config.custom.agent-sandbox.commonLaunchHook;
        };

        readwriteDirs = [
          "~/.dsh"
          "~/.local/share/ponytail/skills"
        ];
      }
    ];
  };

  boot = {
    kernelModules = [ "i915" ];
    kernelPackages = pkgs.linuxPackages_latest;
  };

  custom = {
    agent-sandbox.enable = true;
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
              mode = "3840x2160@240";
              primary = true;
              scale = 1.3;
            }
            {
              output = "DP-2";
              gpu = "0000:07:00.0";
              mode = "2560x1440@240";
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
              mode = "3840x2160@240";
              primary = true;
              scale = 1.0;
            }
            {
              output = "DP-2";
              gpu = "0000:07:00.0";
              mode = "2560x1440@240";
            }
          ];
        }
      ];

      loginLayout = "intel";
    };

    flatpak = {
      enable = true;
      packages = [ "com.github.jeromerobert.pdfarranger" ];
    };

    gaming = {
      enable = true;
      displayLayout = "nvidia";

      gamescope = {
        preferOutput = "HDMI-A-5";
        refreshRate = 240;

        resolution = {
          height = 2160;
          width = 3840;
        };
      };
    };

    hdr = {
      enable = true;
      extraScripts = true;

      monitorMode = {
        ddcGpu = "0000:07:00.0";
        ddcOutput = "DP-1";

        outputs = [
          "DP-1"
          "HDMI-A-5"
        ];
      };

      # Cap HDR reference white at 203 nits so KWin skips tonemapping and keeps NVIDIA direct scanout.
      sdrBrightness = 203;
    };

    intel.enable = true;

    jgu-vpn = {
      enable = true;
      autoStart = false;
    };

    kde = {
      enable = true;
      autoMinimizeCovered.enable = true;
      patches.enable = true;
    };

    mime.enable = true;

    nextdns = {
      enable = true;
      hostName = "NixOS--PC";
    };

    nvidia = {
      cuda.enable = true;

      driver = {
        enable = true;
        package = config.boot.kernelPackages.nvidiaPackages.latest;
        powerLimits."0000:0d:00.0" = 250;

        resetBeforeResume = {
          enable = true;
          pciAddress = "0000:0d:00.0";
        };
      };
    };

    onepassword.enable = true;
    openrgb.enable = true;
    printing.enable = true;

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

    teams = {
      enable = true;
      camera1080p = true;
    };

    tern = {
      enable = true;
      remote = true;
      remoteLan = true;
    };

    thunderbird.enable = true;
    vpn-run.enable = true;
    wireguard.enable = true;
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
      # Enable hardware plane color pipelines so HDR direct scanout on NVIDIA
      # does not fall back to cross-GPU compositing on Arc.
      KWIN_DRM_USE_COLOR_PIPELINE = "1";
      # omp's built-in llama.cpp discovery defaults to :8080, which the qBittorrent web UI holds.
      LLAMA_CPP_BASE_URL = "http://127.0.0.1:${toString config.services.llama-cpp.settings.port}";
      MAKEFLAGS = "-j 22";
      MOZ_ENABLE_WAYLAND = "1";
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
      [
        cuda.llama-cpp
        cuda.lmstudio
        dbeaver-bin
        ghidra
        # inputs.codex-desktop-linux.packages.${system}.codex-desktop-maximal-directory-watch
        lsfg-vk
        lsfg-vk-ui
        piper
        podman-compose
        unblob
        winboat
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
  };

  networking = {
    hostName = "nixos-pc";
    networkmanager.enable = true;
  };

  nix.settings.cores = 22;
  programs.streamcontroller.enable = true;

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

    kache = {
      enable = true;
      rustcWrapper = true;
    };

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

    ratbagd.enable = true;

    udev.extraRules = ''
      # Colon-free aliases avoid escaping PCI paths in KWin's device list.
      SUBSYSTEM=="drm", KERNEL=="card[0-9]*", KERNELS=="0000:07:00.0", SYMLINK+="dri/intel-arc"
      SUBSYSTEM=="drm", KERNEL=="card[0-9]*", KERNELS=="0000:0d:00.0", SYMLINK+="dri/nvidia-gaming"
    '';

    udisks2.enable = true;
  };

  system.stateVersion = "25.05";

  virtualisation = {
    containers.enable = true;

    libvirtd = {
      enable = true;
      qemu.vhostUserPackages = with pkgs; [ virtiofsd ];
    };

    podman = {
      enable = true;
      defaultNetwork.settings.dns_enabled = true;
      dockerCompat = true;
    };
  };

  xdg.portal.xdgOpenUsePortal = true;
}
