{
  lib,
  stdenv,
  fetchFromGitHub,
  buildGo127Module,
  installAgentSkills,
  installShellFiles,
  makeWrapper,
  util-linux,
}:

buildGo127Module (finalAttrs: {
  pname = "ovnfs";
  version = "0.13.6";

  src = fetchFromGitHub {
    owner = "stencil-hq";
    repo = "ovnfs";
    tag = "v${finalAttrs.version}";
    hash = "sha256-kwZTADU6ydVEKjsY7cIVkx6zSmAqiPIZjYlO67l6VOw=";
  };

  # Go only stamps the module version into builds made by `go install pkg@version`, so a
  # build from source reports "(devel)" and `ovnfs send` would install the latest release on
  # the remote instead of this one. `ovnfs update` keeps the real build info and refuses.
  postPatch = ''
    cat > nix_version.go <<EOF
    package main

    import "runtime/debug"

    func nixBuildInfo() (*debug.BuildInfo, bool) {
    	bi, ok := debug.ReadBuildInfo()
    	if ok {
    		bi.Main.Version = "v${finalAttrs.version}"
    	}
    	return bi, ok
    }
    EOF
    substituteInPlace main.go send.go \
      --replace-fail '"runtime/debug"' "" \
      --replace-fail 'debug.ReadBuildInfo()' 'nixBuildInfo()'

    # Where setxattr fails (Nix's sandbox filter returns ENOTSUP) the upper keeps
    # identities in a `.wh..wh.ids` table, which is overlay metadata, but `upperEmpty`
    # counts it as a change: every checkout reads as dirty and folder attaches refuse.
    substituteInPlace checkout/operations.go \
      --replace-fail 'p == ".wh..wh.work" ||' 'p == ".wh..wh.work" || p == ".wh..wh.ids" ||'
  '';

  nativeBuildInputs = [
    installAgentSkills
    installShellFiles
    makeWrapper
  ];

  vendorHash = "sha256-WtbC6l/5Y7Nle1eOlNndpG6F/maxNmXvHXNUL9O0FRY=";
  env.CGO_ENABLED = 0;

  postInstall = lib.optionalString (stdenv.buildPlatform.canExecute stdenv.hostPlatform) ''
    installShellCompletion --cmd ovnfs \
      --bash <($out/bin/ovnfs completion bash -c) \
      --fish <($out/bin/ovnfs completion fish -c) \
      --zsh <($out/bin/ovnfs completion zsh -c)
  '';

  # The daemon keeps written files in memory and loses them when it is killed, as it is whenever
  # the sandbox it runs in ends.
  #
  # A daemon's mount is only visible in the sandbox it runs in, so sandboxes of one project cannot
  # share a daemon. Each takes the first numbered state directory no other holds, notes it in its
  # private /tmp, and leaves a process holding the lock until the sandbox ends.
  postFixup = ''
    wrapProgram $out/bin/ovnfs --set-default OVNFS_MEMORY 0 --run ${lib.escapeShellArg ''
      if [[ -n "''${AGENT_SANDBOX_SESSION_ID:-}" && -z "''${OVNFS_STATE:-}" ]]; then
        exec 9>/tmp/.ovnfs-state.lock
        ${util-linux}/bin/flock 9
        if [[ ! -s /tmp/.ovnfs-state ]]; then
          number=1
          while mkdir -p "$HOME/.local/state/ovnfs/$number"; do
            exec 8>"$HOME/.local/state/ovnfs/$number.lock"
            ${util-linux}/bin/flock -n 8 && break
            number=$((number + 1))
          done
          ${util-linux}/bin/setsid sleep infinity 9>&- </dev/null >/dev/null 2>&1 &
          exec 8>&-
          echo "$HOME/.local/state/ovnfs/$number" >/tmp/.ovnfs-state
        fi
        exec 9>&-
        OVNFS_STATE="$(</tmp/.ovnfs-state)"
        export OVNFS_STATE
      fi
    ''}
  '';

  ldflags = [
    "-s"
    "-w"
  ];

  subPackages = [ "." ];

  passthru.updateScript = [
    ../lib/update-github-release.sh
    "ovnfs"
    "stencil-hq/ovnfs"
    "hash=src"
    "vendorHash=goModules"
  ];

  meta = {
    description = "Isolated copy-on-write checkouts of any folder for coding agents";
    homepage = "https://github.com/stencil-hq/ovnfs";
    changelog = "https://github.com/stencil-hq/ovnfs/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.mit;
    maintainers = [ ];
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
    mainProgram = "ovnfs";
  };
})
