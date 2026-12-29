{
  lib,
  stdenv,
  fetchurl,
  android-tools,
  apktool,
  autoPatchelfHook,
  binutils-unwrapped,
  binwalk,
  fetchpatch,
  gdb,
  ghidra-bin,
  google-chrome,
  ilspycmd,
  inputs,
  javaPackages,
  kuna,
  makeWrapper,
  python3,
  rizin,
  runCommand,
  sigrok-cli,
  unblob,
  unzip,
  util-linux,
  wabt,
  wireshark-cli,
}:

let
  inherit (cli) version;
  cli = inputs.llm-agents.packages.${stdenv.hostPlatform.system}.rea;
  # REA only runs tools from absolute paths it is given; --set-default lets a
  # caller's environment still override each one.
  env = {
    GHIDRA_INSTALL_DIR = "${ghidraPinned}/lib/ghidra";
    JAVA_HOME = "${jdk}";
    REA_ADB_PATH = lib.getExe' android-tools "adb";
    # With Kuna also configured, automatic selection refuses targets both
    # providers support as ambiguous; an explicit provider still picks Kuna.
    REA_ANALYSIS_PROVIDER = "ghidra";
    REA_APKTOOL_COMMAND = lib.getExe apktool;
    REA_BINWALK_COMMAND = lib.getExe binwalk;
    REA_BROWSER_EXECUTABLE = lib.getExe' google-chrome "google-chrome-stable";
    REA_CAPINFOS_COMMAND = lib.getExe' wireshark-cli "capinfos";
    REA_EVM_PRLIMIT_COMMAND = prlimit;
    REA_FIRMWARE_PRLIMIT_COMMAND = prlimit;
    REA_GDB_COMMAND = lib.getExe gdb;
    REA_ILSPY_CMD_PATH = lib.getExe ilspycmd;
    REA_JADX_MCP_JAR = "${fetchPin pins.build.jadx-headless-mcp}";
    REA_JAVASCRIPT_PRLIMIT_COMMAND = prlimit;
    REA_KUNA_COMMAND = lib.getExe kuna;
    REA_MITMDUMP_COMMAND = lib.getExe' mitmproxy "mitmdump";
    REA_OBJDUMP_COMMAND = lib.getExe' binutils-unwrapped "objdump";

    REA_PWNTOOLS_PYTHON = lib.getExe (
      python3.withPackages (ps: [
        ps.pwntools
        ps.pyelftools
        ps.unicorn
      ])
    );

    REA_RIZIN_COMMAND = lib.getExe rizin;
    REA_SIGROK_COMMAND = lib.getExe sigrok;
    REA_SIGROK_PRLIMIT_COMMAND = prlimit;
    REA_TSHARK_COMMAND = lib.getExe' wireshark-cli "tshark";
    REA_TSHARK_PRLIMIT_COMMAND = prlimit;
    REA_UNBLOB_COMMAND = lib.getExe unblob;
    REA_WABT_BIN_DIRECTORY = "${wabtPinned}/bin";
    REA_WAKARU_COMMAND = "${wakaru}/bin/wakaru";
  };
  fetchPin = pin: fetchurl { inherit (pin) hash url; };
  ghidraPinned = ghidra-bin.overrideAttrs (old: {
    inherit (pins.build.ghidra) version;
    src = fetchPin pins.build.ghidra;
    nativeBuildInputs = old.nativeBuildInputs ++ [ unzip ];
  });
  # update.sh records the oldest JDK the pinned Ghidra runs on.
  jdk = javaPackages.compiler."openjdk${pins.jdk}";
  # REA admits these only at the exact release it audited.
  mitmproxy = mitmproxyPythonPackages.toPythonApplication (
    mitmproxyPythonPackages.mitmproxy.overridePythonAttrs (old: {
      inherit (pins.build.mitmproxy) version;
      src = fetchPin pins.build.mitmproxy;

      # The nixpkgs patches target the release it ships. CPython >= 3.14.10
      # rejects the compromised eMudhra chain in test_emudhra; mitmproxy 12.3.2
      # fixed it upstream, so nixpkgs dropped the patch when it moved on.
      patches =
        assert lib.assertMsg (lib.versionOlder pins.build.mitmproxy.version "12.3.2")
          "rea: pinned mitmproxy ${pins.build.mitmproxy.version} fixes test_emudhra upstream, so remove fix-test-emudhra.patch";
        if old.version == pins.build.mitmproxy.version then
          old.patches
        else
          [
            (fetchpatch {
              url = "https://github.com/mitmproxy/mitmproxy/commit/992052ee92d7ff4d240eafbe1afdf87c94b3f080.patch";
              hash = "sha256-kxCt72m8G+yoAWe8xsXjt1U6B2Sh02u8MCFiqi18lng=";
              name = "fix-test-emudhra.patch";
            })
          ];
    })
  );
  # mitmproxy pins a single aioquic release, and nixpkgs can ship a newer one.
  mitmproxyPythonPackages = python3.pkgs.overrideScope (
    _: prev: {
      aioquic = prev.aioquic.overridePythonAttrs {
        inherit (pins.build.aioquic) version;
        src = fetchPin pins.build.aioquic;

        # aioquic < 1.5 constrains pylsqpack < 0.4, while nixpkgs ships 1.x.
        pythonRelaxDeps =
          assert lib.assertMsg
            (
              lib.versionOlder pins.build.aioquic.version "1.5.0"
              && lib.versionAtLeast prev.pylsqpack.version "0.4.0"
            )
            "rea: pinned aioquic ${pins.build.aioquic.version} no longer needs pylsqpack relaxed against nixpkgs pylsqpack ${prev.pylsqpack.version}, so remove pythonRelaxDeps";
          [ "pylsqpack" ];
      };
    }
  );
  # REA accepts these from nixpkgs within a release line, matched by pins.nixpkgs.
  nixpkgsTools = {
    inherit
      binwalk
      unblob
      ;
  };
  package =
    runCommand "rea-${version}"
      {
        nativeBuildInputs = [ makeWrapper ];

        passthru = {
          inherit cli;
          updateScript = [ ./update.sh ];
        };

        meta = {
          description = "MCP server and CLI that give agents reverse-engineering tools for binaries, apps and runtime behaviour";
          homepage = "https://github.com/morluto/rea";
          changelog = "https://github.com/morluto/rea/releases/tag/rea-agents-${version}";
          license = lib.licenses.mit;
          # google-chrome and the wakaru binary are x86_64 only.
          platforms = [ "x86_64-linux" ];
          mainProgram = "rea";
        };
      }
      # Checked in the build script, not around the derivation, so update.sh can
      # still read .#rea.cli while pins.json lags a new release.
      (
        lib.throwIfNot (pins.version == version)
          "rea ${version}: pins.json was generated for REA ${pins.version}; run nix/packages/rea/update.sh"
          ''
            for program in rea rea-agents; do
              # The Python bridges are spawned as python3 from PATH.
              makeWrapper ${cli}/bin/$program $out/bin/$program \
                --prefix PATH : ${lib.makeBinPath [ python3 ]} ${
                  lib.concatStringsSep " " (
                    lib.mapAttrsToList (name: value: "--set-default ${name} ${lib.escapeShellArg value}") env
                  )
                }
            done
          ''
      );
  # Generated by update.sh from the release's own dist/ modules.
  pins = lib.importJSON ./pins.json;
  prlimit = lib.getExe' util-linux "prlimit";
  sigrok = sigrok-cli.overrideAttrs {
    inherit (pins.build.sigrok-cli) version;
    src = fetchPin pins.build.sigrok-cli;
  };
  wabtPinned = wabt.overrideAttrs {
    inherit (pins.build.wabt) version;
    src = fetchPin pins.build.wabt;
  };
  wakaru = stdenv.mkDerivation {
    inherit (pins.build.wakaru) version;
    pname = "wakaru";
    # The npm wrapper package only re-exports this platform package, which holds
    # the self-contained binary.
    src = fetchPin pins.build.wakaru;
    nativeBuildInputs = [ autoPatchelfHook ];
    # The binary links against libgcc_s from the C toolchain.
    buildInputs = [ stdenv.cc.cc.lib ];

    installPhase = ''
      runHook preInstall
      install -Dm755 wakaru $out/bin/wakaru
      runHook postInstall
    '';

    sourceRoot = "package";
  };
in
lib.foldlAttrs (
  drv: name: pattern:
  let
    toolVersion = nixpkgsTools.${name}.version;
  in
  lib.warnIf (builtins.match pattern toolVersion == null)
    "rea ${version}: nixpkgs ${name} ${toolVersion} is outside the release line REA accepts (${pattern})"
    drv
) package pins.nixpkgs
