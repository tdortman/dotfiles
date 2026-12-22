{
  cachix,
  curl,
  jq,
  writeShellApplication,
}:

writeShellApplication {
  name = "push-laptop-cache";
  runtimeEnv.SKIPPED_SOURCES = "${./skipped-sources.nix}";

  runtimeInputs = [
    cachix
    curl
    jq
  ];

  text = builtins.readFile ./push-laptop-cache.sh;
}
