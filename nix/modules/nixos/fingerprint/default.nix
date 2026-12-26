{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.custom.fingerprint;
in
{
  options.custom.fingerprint = {
    enable = lib.mkEnableOption "fingerprint scanning";
    fprintPkg = lib.mkPackageOption pkgs "fprintd" { };
    libfprintPkg = lib.mkPackageOption pkgs "libfprint" { };
  };

  config = lib.mkIf cfg.enable {
    environment = {
      # If we want to manage fingerprints via the plasma GUI we need to allow this
      # At least with the elanmoc2 driver this seems to be necessary, idk about other drivers
      etc."polkit-1/rules.d/45-fprintd.rules" = lib.mkIf config.services.desktopManager.plasma6.enable {
        mode = "0644";

        text = ''
          polkit.addRule(function(action, subject) {
            if (action.id.match(/^net\.reactivated\.fprint\.device\./)) {
              return polkit.Result.YES;
            }
          });
        '';
      };

      systemPackages = [
        cfg.fprintPkg
        cfg.libfprintPkg
      ];
    };

    nixpkgs.overlays = [
      # Fingerprint reader needs fork (04f3:0c4c)
      (_: prev: {
        fprintd = prev.fprintd.overrideAttrs (oldAttrs: {
          patches = (oldAttrs.patches or [ ]) ++ [ ./fprintd-optional-too-fast-retry.patch ];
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

    # pam_kwallet needs the typed password to unlock the wallet at login; plasmalogin substacks `login`.
    security.pam.services.login.fprintAuth =
      lib.mkIf config.services.desktopManager.plasma6.enable false;

    services.fprintd = {
      enable = true;

      package = pkgs.fprintd.override {
        libfprint = cfg.libfprintPkg;
      };
    };
  };
}
