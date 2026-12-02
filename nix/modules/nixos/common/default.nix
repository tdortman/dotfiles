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
    ./packages.nix
    ./security.nix
  ];

  options.custom.common.username = lib.mkOption {
    type = lib.types.str;
    description = "Primary user for this host";
  };

  config = {
    age = {
      identityPaths = [
        "/home/${config.custom.common.username}/.config/age/key"
        "/root/.config/age/key"
        "/etc/age/key"
      ];

      secrets.login-password.file = "${inputs.self}/nix/secrets/login-password.age";
    };

    boot.initrd.systemd.services.bootvine = {
      after = [ "systemd-vconsole-setup.service" ];
      wants = [ "systemd-vconsole-setup.service" ];
    };

    console = {
      colors = [
        "0b0c0f"
        "f43e5c"
        "27d797"
        "fab795"
        "26bbd9"
        "b877db"
        "25b0bc"
        "bbbbbb"
        "48494c"
        "e95678"
        "27d797"
        "fac29a"
        "26bbd9"
        "ee64ac"
        "21bfc2"
        "d5d8da"
      ];

      earlySetup = true;
      font = "${pkgs.custom.comic-code-nerd-font}/share/consolefonts/comic-code-nerd-font.psf";
      useXkbConfig = true;
    };

    custom.common.username = lib.mkDefault "tim";

    environment = {
      etc."librewolf/policies/policies.json".text = builtins.toJSON {
        policies.ExtensionSettings = {
          "firefox-extension@deepl.com".runtime_blocked_hosts = [
            "*://openrouter.ai"
            "*://*.openrouter.ai"
          ];

          # invisible recaptcha enterprise drops trust to 0 when it detects buster
          "{e58d3966-3d76-4cd9-8552-1582fbc800c1}".runtime_blocked_hosts = [
            "*://motorola.com"
            "*://*.motorola.com"
          ];
        };
      };

      interactiveShellInit = ''
        flake-template() {
          nix flake init --template $NH_FLAKE#$1
        }
      '';

      sessionVariables = {
        NH_FLAKE = "$HOME/dotfiles";
        SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
        XDG_CACHE_HOME = "$HOME/.cache";
        XDG_CONFIG_HOME = "$HOME/.config";
        XDG_DATA_HOME = "$HOME/.local/share";
        XDG_STATE_HOME = "$HOME/.local/state";
      };

      shellAliases = {
        flake-update = "nom flake update --flake $NH_FLAKE";
        hydra-check = "${lib.getExe pkgs.hydra-check} -c unstable -a x86_64-linux";
        nix-shell = ''command nix-shell --command "''${SHELL:-bash}"'';
        nixos-boot = "nh os boot";
        nixos-switch = "nh os switch";
        packages-update = "nix run $NH_FLAKE#update";

        update =
          "flake-update && packages-update && nixos-switch"
          + lib.optionalString (
            config.networking.hostName == "nixos-pc"
          ) " && nix run $NH_FLAKE#push-laptop-cache";
      };
    };

    fonts = {
      fontDir.enable = true;

      packages = with pkgs; [
        corefonts
        custom.comic-code-nerd-font
        inter
        nerd-fonts.caskaydia-mono
        nerd-fonts.fira-code
        noto-fonts-cjk-sans
        vista-fonts
      ];
    };

    hardware = {
      enableRedistributableFirmware = true;
      keyboard.qmk.enable = true;
    };

    home-manager.backupCommand = "${pkgs.trash-cli}/bin/trash";

    i18n = {
      defaultLocale = "en_GB.UTF-8";

      extraLocaleSettings = {
        LC_ADDRESS = "de_DE.UTF-8";
        LC_IDENTIFICATION = "C.UTF-8";
        LC_MEASUREMENT = "C.UTF-8";
        LC_PAPER = "C.UTF-8";
        LC_TELEPHONE = "C.UTF-8";
      };
    };

    nix = {
      # The 2.95 line has no `mimalloc` meson option, but nixpkgs passes
      # -Dmimalloc unconditionally, so meson aborts in project(). 2.96 declares
      # the option, so use that set instead of stripping the flag.
      # Update when .latest.lix points to 2.96
      package = pkgs.lixPackageSets.lix_2_96.lix;

      gc = {
        options = "--delete-older-than 14d";
        automatic = true;
        dates = "weekly";
      };

      settings = {
        # Dedupe on arrival: a nightly optimise rename()s files inside store
        # paths that running apps watch, and 1Password exits when that happens.
        auto-optimise-store = true;

        experimental-features = [
          "nix-command"
          "flakes"
        ];

        extra-substituters = [
          "https://nix-community.cachix.org"
          "https://cache.flox.dev"
          "https://cache.nixos-cuda.org"
          "https://cache.numtide.com"
          "https://agent-sandbox.cachix.org"
          "https://codex-desktop-linux.cachix.org"
          "https://oh-my-pi.cachix.org"
          "https://tdortman.cachix.org"
        ];

        extra-trusted-public-keys = [
          "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
          "flox-cache-public-1:7F4OyH7ZCnFhcze3fJdfyXYLQw/aV7GEed86nQ7IsOs="
          "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
          "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
          "agent-sandbox.cachix.org-1:x7WgdtZjoPgbKdyk5oxP2QvN7B3SfuHmGvXKJ8xtTu0="
          "codex-desktop-linux.cachix.org-1:nX/xy6AdK9hQE24A8ALGjkCKj2ObFmcnemiL5Cid4nk="
          "oh-my-pi.cachix.org-1:FRLFzcZnCIB2GfSpDkgHsl8uGa1zDrx1F+bBlVIy7Wo="
          "tdortman.cachix.org-1:dDI2moEGutVCjPz1osp4Qwq8Nczq8Bc7BOsvADJJ/oE="
        ];

        http-connections = 25; # Throttle parallel socket pool to prevent CDN resets
        narinfo-cache-negative-ttl = 0; # Don't cache failed substitutions

        trusted-users = [
          "@wheel"
        ];
      };
    };

    nixpkgs.config.freetype = {
      withGnuByteCode = true;
      withHarfbuzz = true;
    };

    programs = {
      appimage = {
        enable = true;
        binfmt = true;
      };

      direnv.enable = true;
      gnupg.agent.enable = true;

      nano = {
        enable = true;

        nanorc = ''
          set tabsize 4
          set tabstospaces
        '';
      };

      nh = {
        enable = true;
        # nh whose build and package diff tern-nom draws as a card in Tern.
        package = inputs.tern-plugins.packages.${system}.nh;
      };

      nix-index = {
        enableBashIntegration = true;
        enableZshIntegration = true;
      };

      nix-index-database.comma.enable = true;
      nix-ld.enable = true;

      wireshark = {
        enable = true;
        package = pkgs.wireshark;
        usbmon.enable = true;
      };

      ydotool.enable = true;
      zsh.enable = true;
    };

    services = {
      dbus.implementation = "broker";

      kmscon = {
        enable = true;
        useXkbConfig = true;
      };

      udev.packages = with pkgs; [
        game-devices-udev-rules
      ];

      xserver.xkb = {
        layout = "us,de";
        variant = "altgr-intl,";
      };
    };

    services.bootvine = {
      enable = true;

      # The dark-celestial-0937 palette that Tern and omp use.
      settings.colors =
        let
          base = "#0b0c0f";
          blue = "#26bbd9";
          cyan = "#25b0bc";
          darkGray = "#48494c";
          dimGray = "#5c5e60";
          gray = "#707275";
          green = "#27d797";
          peach = "#fab795";
          pink = "#e95678";
          primary = "#e95378";
          purple = "#b877db";
          red = "#f43e5c";
          surface = "#2e303e";
          teal = "#21bfc2";
          text = "#d5d8da";
        in
        {
          failures = {
            log = gray;
            overflow = dimGray;
            reason = text;
            rule = surface;
            title = red;
            unit = red;
          };

          footer = {
            done = green;
            failed = red;
            no-failures = gray;
            rule = surface;
            running = peach;
            waiting = blue;
          };

          header = {
            generation-background = blue;
            host-background = primary;
            kernel-background = teal;
            origin = text;
            segment-text = base;
            separators = darkGray;
            system-background = purple;
            total-time = gray;
          };

          password = {
            backdrop = darkGray;
            checking = gray;
            frame = primary;
            hint = dimGray;
            message = text;
            rejected = red;
          };

          stages = {
            branches = darkGray;
            current = text;
            failed-count = red;
            finished-label = gray;
            finished-time = green;
            unit-count = gray;
          };

          timeline = {
            axis = darkGray;
            failed = red;
            finished = green;
            finished-label = gray;
            milestone = green;
            queued-bar = dimGray;
            rule = surface;
            running = peach;
            running-label = text;
            title = pink;
          };

          tree = {
            branches = darkGray;
            columns = darkGray;
            current-stage = peach;
            failed-unit = red;
            finished-marker = green;
            finished-unit = dimGray;
            overflow = gray;
            reached-stage = green;
            running-marker = peach;
            running-unit = text;
            target = cyan;
            waiting-marker = blue;
            waiting-unit = gray;
          };
        };
    };

    systemd.services = {
      bootvine = {
        after = [ "systemd-vconsole-setup.service" ];
        wants = [ "systemd-vconsole-setup.service" ];

        # A switch re-pulls this via sysinit.target; kmscon would then steal DRM master from kwin.
        serviceConfig.ExecCondition = pkgs.writeShellScript "bootvine-only-during-boot" ''
          case "$(${config.systemd.package}/bin/systemctl is-system-running)" in
            initializing | starting) exit 0 ;;
          esac
          exit 1
        '';
      };

      # kmscon asks for tty12 once and then waits for the kernel's switch signal. logind resetting
      # the session's VT during shutdown can drop that pending switch, leaving kmscon blank and the
      # session's VT showing systemd's log. Switching first lets kmscon find tty12 already in front.
      bootvine-shutdown.serviceConfig.ExecStartPre = [
        "-${pkgs.writeShellScript "bootvine-bring-tty12-forward" ''
          for try in $(${pkgs.coreutils}/bin/seq 50); do
            if ${pkgs.coreutils}/bin/timeout 0.2 ${pkgs.kbd}/bin/chvt 12; then
              echo "tty12 in front after $try tries"
              exit 0
            fi
          done
          echo "tty12 still not in front after 10s" >&2
          exit 1
        ''}"
      ];
    };

    time.timeZone = "Europe/Berlin";

    users = {
      defaultUserShell = pkgs.zsh;
      mutableUsers = false;

      users = {
        ${config.custom.common.username} = {
          extraGroups = [
            "audio"
            "gamemode"
            "input"
            "kvm"
            "libvirtd"
            "networkmanager"
            "plugdev"
            "render"
            "uinput"
            "video"
            "wheel"
            "wireshark"
            "ydotool"
          ];

          hashedPasswordFile = config.age.secrets."login-password".path;
          isNormalUser = true;
        };

        root.hashedPasswordFile = config.age.secrets."login-password".path;
      };
    };
  };
}
