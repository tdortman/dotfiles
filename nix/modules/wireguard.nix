{
  config,
  lib,
  inputs,
  ...
}:

let
  inherit (config.age) secrets;

  tunnel = ip: key: peer: {
    allowedIPsAsRoutes = false;
    dynamicEndpointRefreshSeconds = 300;
    ips = [ ip ];

    peers = [
      (
        {
          allowedIPs = [
            "0.0.0.0/0"
            "::/0"
          ];

          # The first refresh can run before the network is up; retry soon instead of after 300 s.
          dynamicEndpointRefreshRestartSeconds = 10;
        }
        // peer
      )
    ];

    privateKeyFile = key.path;
  };
in
{
  options.custom.wireguard.enable = lib.mkEnableOption "the Surfshark (wg0) and AirVPN (wg1) tunnels";

  config = lib.mkIf config.custom.wireguard.enable {
    age.secrets =
      lib.genAttrs
        [
          "airvpn-presharedkey"
          "airvpn-privatekey"
          "surfshark-privatekey"
        ]
        (name: {
          file = inputs.self + /nix/secrets/${name}.age;
        });

    networking.wireguard.interfaces = {
      wg0 = tunnel "10.14.0.2/16" secrets.surfshark-privatekey {
        endpoint = "de-fra.prod.surfshark.com:51820";
        publicKey = "fJDA+OA6jzQxfRcoHfC27xz7m3C8/590fRjpntzSpGo=";
      };

      wg1 = tunnel "10.183.233.232/32" secrets.airvpn-privatekey {
        endpoint = "de3.vpn.airdns.org:51820";
        persistentKeepalive = 15;
        presharedKeyFile = secrets.airvpn-presharedkey.path;
        publicKey = "PyLCXAQT8KkM4T+dUsOQfn+Ub3pGxfGlxkIApuig+hk=";
      };
    };
  };
}
