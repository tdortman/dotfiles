{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.custom.nvidia;
in
{
  options.custom.nvidia = {
    cuda = {
      enable = lib.mkEnableOption "CUDA support";
      nvidia-fs.enable = lib.mkEnableOption "nvidia-fs kernel module for GPUDirect Storage";

      packages = lib.mkOption {
        # A package scope also holds strings and functions (cudaMajorMinorVersion, callPackage).
        type = lib.types.raw;

        default = lib.pipe pkgs [
          builtins.attrNames
          (lib.filter (name: builtins.match "cudaPackages_[0-9]+_[0-9]+" name != null))
          (lib.sort (
            a: b: lib.versionOlder (lib.replaceStrings [ "_" ] [ "." ] a) (lib.replaceStrings [ "_" ] [ "." ] b)
          ))
          lib.last
          (name: pkgs.${name})
        ];

        defaultText = lib.literalMD "the newest `pkgs.cudaPackages_<major>_<minor>`";
        description = "The CUDA packages to use. Defaults to the newest versioned CUDA package set in Nixpkgs";
      };
    };

    driver = {
      enable = lib.mkEnableOption "NVIDIA graphics driver";

      package = lib.mkOption {
        type = lib.types.package;
        default = config.boot.kernelPackages.nvidiaPackages.stable;
        description = "The NVIDIA driver package to use";
      };

      powerLimits = lib.mkOption {
        type = lib.types.attrsOf lib.types.ints.positive;
        example."0000:0d:00.0" = 250;
        default = { };
        description = "Power limits in watts by PCI address, applied at boot and after sleep";
      };

      resetBeforeResume = {
        enable = lib.mkEnableOption ''
          a PCI function-level reset of the GPU in the initrd before the hibernation image is restored.
          Firmware lights the display engine of a GPU with a monitor attached during resume, and the
          driver then times out allocating display window channels, which leaves the GPU's display
          stack dead until the next reboot
        '';

        pciAddress = lib.mkOption {
          type = lib.types.strMatching "[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\\.[0-7]";
          example = "0000:0d:00.0";
          description = "PCI address of the GPU to reset";
        };
      };
    };
  };

  config =
    let
      pocl-cuda = pkgs.callPackage ../../../packages/pocl-cuda/package.nix {
        cudaPkgs = cfg.cuda.packages;
      };
    in
    lib.mkMerge [
      (lib.mkIf (cfg.cuda.enable || cfg.driver.enable) {
        hardware.graphics = {
          enable = true;
          enable32Bit = true;
        };
      })

      (lib.mkIf (cfg.cuda.enable && cfg.driver.enable) {
        # https://developer.nvidia.com/nvidia-development-tools-solutions-err_nvgpuctrperm-permission-issue-performance-counters
        boot.kernelParams = [
          "nvidia.NVreg_RestrictProfilingToAdminUsers=0"
        ];
      })

      (lib.mkIf (cfg.cuda.enable && !cfg.driver.enable) {
        environment.variables.OCL_ICD_FILENAMES = "${pocl-cuda}/etc/OpenCL/vendors/pocl.icd";

        hardware.graphics.extraPackages = [
          pocl-cuda
        ];
      })

      # Base CUDA configuration
      (lib.mkIf cfg.cuda.enable {
        environment.systemPackages = [
          cfg.cuda.packages.nsight_systems
          cfg.cuda.packages.nsight_compute
        ];
      })

      # nvidia-fs  Kernel Module Integration
      (lib.mkIf (cfg.cuda.enable && cfg.cuda.nvidia-fs.enable && cfg.driver.enable) {
        boot = {
          extraModulePackages =
            let
              kernelPackages = config.boot.kernelPackages;
            in
            [
              (kernelPackages.callPackage ../../../packages/nvidia-fs/package.nix {
                cudaPkgs = cfg.cuda.packages;
                nvidiaKernelModule = config.hardware.nvidia.package.open;
                nvidiaKernelSourceDir = "${config.hardware.nvidia.package.open.src}/kernel-open/nvidia";
              })
            ];

          kernelModules = [ "nvidia-fs" ];
        };
      })

      # Driver configuration
      (lib.mkIf cfg.driver.enable {
        hardware.nvidia = {
          # nvidia-smi and the other bundled programs segfault in the loader
          # when patched with patchelf 0.19.2 (NixOS/nixpkgs#576412,
          # NixOS/patchelf#674). Drop the override once the pinned nixpkgs
          # contains NixOS/nixpkgs#576397 or a patchelf with NixOS/patchelf#672.
          package =
            cfg.driver.package.overrideAttrs (old: {
              nativeBuildInputs = [
                (pkgs.patchelf.overrideAttrs (
                  finalAttrs: _: {
                    version = "0.15.2";

                    src = pkgs.fetchurl {
                      url = "https://github.com/NixOS/patchelf/releases/download/${finalAttrs.version}/patchelf-${finalAttrs.version}.tar.bz2";
                      hash = "sha256-F3RfVkFZyOIo/EEtplogSLhGxLa0Igt3y/IkFuAvLXw=";
                    };
                  }
                ))
              ]
              ++ old.nativeBuildInputs;
            })
            // {
              open = cfg.driver.package.open.overrideAttrs (old: {
                patches = (old.patches or [ ]) ++ [
                  # (pkgs.fetchpatch {
                  #   name = "kernel-6.19";
                  #   url = "https://raw.githubusercontent.com/CachyOS/CachyOS-PKGBUILDS/master/nvidia/nvidia-utils/kernel-6.19.patch";
                  #   hash = "sha256-YuJjSUXE6jYSuZySYGnWSNG5sfVei7vvxDcHx3K+IN4=";
                  # })

                  # nvidia-modeset frees the device twice when a failed resume
                  # revokes it, oopsing inside the PM notifier. Upstream PR
                  # NVIDIA/open-gpu-kernel-modules#1395
                  (pkgs.fetchpatch {
                    hash = "sha256-aWzj+3AR7xjvWp5IL5iSNIts0SKp9kT35zgXUINBuhc=";
                    name = "nvidia-modeset-ignore-nested-revoke.patch";
                    url = "https://github.com/NVIDIA/open-gpu-kernel-modules/commit/5db24a72350ab2679376132ac8e31a06a0950343.patch";
                  })

                  # Opt-in FRL training backoff (frl_train_backoff_ms), FRL caps
                  # retention across failed re-assessments (frl_caps_retention),
                  # and a retrain when the sink drops an active FRL link, so
                  # HDMI 2.1 modes survive wake and monitor power cycles.
                  # Upstream PR NVIDIA/open-gpu-kernel-modules#1505
                  (pkgs.fetchpatch {
                    hash = "sha256-mH7jM3NWuXv5c0KkFpOOv6S3MA7Q5P6lJwHt7Wh4YNo=";
                    name = "nvidia-modeset-frl-train-backoff.patch";
                    url = "https://github.com/NVIDIA/open-gpu-kernel-modules/commit/78a0b69612db57aa207d3d2d3b97551072ae90a7.patch";
                  })
                  (pkgs.fetchpatch {
                    hash = "sha256-7HSxB+suB5I2XQTlt4n+Fc5Oa6HK+TntvX4tZnM9qlk=";
                    name = "nvidia-modeset-frl-caps-retention.patch";
                    url = "https://github.com/NVIDIA/open-gpu-kernel-modules/commit/37e0374ee41d6fbbc14f26ca610e469b810b928b.patch";
                  })
                  (pkgs.fetchpatch {
                    hash = "sha256-+hmnEzNuq5IoX+ynb7FTD+h0rrVrLjcT89UcVmJlneY=";
                    name = "nvidia-modeset-frl-lost-link-retrain.patch";
                    url = "https://github.com/NVIDIA/open-gpu-kernel-modules/commit/1b44dad507dc506a57be67f70f5c1e2793bc5d04.patch";
                  })

                  # The driver forces the kernel's suspend VT switch, so fbcon on
                  # the Intel console relights every screen while the hibernation
                  # image is written and again for ~3 s at wake before KWin turns
                  # them off. That flap can wedge the Odyssey G7 until unplugged.
                  ./nvidia-skip-suspend-vt-switch.patch
                ];
              });
            };

          open = true;
          videoAcceleration = true;
        };

        services.xserver.videoDrivers = [ "nvidia" ];
      })

      (lib.mkIf (cfg.driver.enable && cfg.driver.powerLimits != { }) {
        systemd.services.nvidia-power-limit = {
          description = "Set the NVIDIA GPU power limits";

          after = [
            "nvidia-resume.service"
            "systemd-hibernate.service"
            "systemd-hybrid-sleep.service"
            "systemd-modules-load.service"
            "systemd-suspend-then-hibernate.service"
            "systemd-suspend.service"
          ];

          wantedBy = [
            "hibernate.target"
            "hybrid-sleep.target"
            "multi-user.target"
            "suspend-then-hibernate.target"
            "suspend.target"
          ];

          serviceConfig = {
            Type = "oneshot";

            ExecStart = lib.mapAttrsToList (
              address: watts:
              "${config.hardware.nvidia.package.bin}/bin/nvidia-smi --id=${address} --power-limit=${toString watts}"
            ) cfg.driver.powerLimits;
          };
        };
      })

      (lib.mkIf (cfg.driver.enable && cfg.driver.resetBeforeResume.enable) {
        boot.initrd.systemd.services.nvidia-gpu-reset = {
          description = "Reset the NVIDIA GPU before restoring the hibernation image";
          before = [ "systemd-hibernate-resume.service" ];
          wantedBy = [ "systemd-hibernate-resume.service" ];
          serviceConfig.Type = "oneshot";
          unitConfig.DefaultDependencies = false;

          script = ''
            echo 1 > /sys/bus/pci/devices/${cfg.driver.resetBeforeResume.pciAddress}/reset
          '';
        };
      })
    ];
}
