{ config, lib, ... }:

let
  setUsbWakeup = state: ''
    for f in /sys/bus/usb/devices/*/power/wakeup; do
      [ -e "$f" ] || continue
      echo ${state} > "$f" 2>/dev/null || true
    done
  '';
in
{
  options.custom.disableWakeFromHibernate.enable = lib.mkEnableOption "service to disable wakeup from hibernate for usb devices";

  config.powerManagement = lib.mkIf config.custom.disableWakeFromHibernate.enable {
    powerDownCommands = setUsbWakeup "disabled";
    resumeCommands = setUsbWakeup "enabled";
  };
}
