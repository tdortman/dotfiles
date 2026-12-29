{
  config,
  pkgs,
  inputs,
  ...
}:

{
  imports = [
    ./disko.nix
    ./hardware-configuration.nix
  ];

  age.secrets.restic-password.file = inputs.self + /nix/secrets/restic-password.age;
  boot.kernelPackages = pkgs.linuxPackages_latest;

  custom = {
    agent-sandbox.enable = true;
    backups.snapshots.enable = true;
    fingerprint.enable = true;
    flatpak.enable = true;
    intel.enable = true;
    jgu-vpn.enable = true;

    kde = {
      enable = true;
      autoMinimizeCovered.enable = true;
    };

    mime.enable = true;

    nextdns = {
      enable = true;
      hostName = "NixOS--Laptop";
    };

    onepassword.enable = true;
    printing.enable = true;
    teams.enable = true;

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
