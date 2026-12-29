{
  config,
  lib,
  pkgs,
  ...
}:

let
  address = "172.16.61.15";
  name = "HP_LaserJet_M402dn";
  reachable = "timeout 2 ${pkgs.runtimeShell} -c ': </dev/tcp/${address}/631' 2>/dev/null";
in
{
  options.custom.printing.enable = lib.mkEnableOption "printing on the home printer";

  config = lib.mkIf config.custom.printing.enable {
    hardware.printers = {
      ensureDefaultPrinter = name;

      ensurePrinters = [
        {
          inherit name;
          deviceUri = "ipp://${address}/ipp/print";
          model = "everywhere";
        }
      ];
    };

    services.printing = {
      browsed.enable = false;
      drivers = with pkgs; [ cups-filters ];
      enable = true;
    };

    systemd.services = {
      # `lpadmin -m everywhere` asks the printer for its capabilities, and the printer only answers
      # while it is switched on and on this network. Otherwise, keep the queue as it is instead of
      # failing cups.service.
      cups.postStart = lib.mkBefore ''
        if ! ${reachable}; then
          echo "Printer unreachable, skipping CUPS provisioning."
          exit 0
        fi
      '';

      # Provisioning only runs when CUPS starts, so a printer switched on later needs a restart.
      cups-retry-provisioning = {
        description = "Set up the printer once it is reachable";
        serviceConfig.Type = "oneshot";

        script = ''
          if ! lpstat -p ${name} >/dev/null 2>&1 && ${reachable}; then
            systemctl restart cups.service
          fi
        '';

        path = [ config.services.printing.package ];
        startAt = "*:0/2";
      };
    };
  };
}
