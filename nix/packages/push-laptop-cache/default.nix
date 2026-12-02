{
  cachix,
  curl,
  jq,
  writeShellApplication,
}:

writeShellApplication {
  name = "push-laptop-cache";
  runtimeEnv.UNFREE_SOURCES = "${./unfree-sources.nix}";

  runtimeInputs = [
    cachix
    curl
    jq
  ];

  text = builtins.readFile ./push-laptop-cache.sh;
}
