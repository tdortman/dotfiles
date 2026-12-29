{
  config,
  lib,
  pkgs,
  inputs,
  system,
  ...
}:

let
  cfg = config.custom.agent-sandbox;
in
{
  options.custom.agent-sandbox.enable = lib.mkEnableOption "shared agent-sandbox configuration";

  config = lib.mkIf cfg.enable {
    agent-sandbox = {
      enable = true;

      gates = {
        resources.enable = true;
        syscalls.enable = true;
      };

      network = {
        enable = true;

        httpProxy = {
          enable = true;

          websocketHttp11Urls = [
            "https://api.openai.com/v1/live/rtc_*"
          ];
        };
      };

      packages =
        let
          agents = inputs.llm-agents.packages.${system};
        in
        [
          {
            package = agents.antigravity-cli;
            launchArgs.sandboxed = [ "--dangerously-skip-permissions" ];

            readwriteDirs = [
              "~/.gemini"
              "~/.config/antigravity"
            ];
          }
          {
            package = agents.codex;

            # Config overrides, because every subcommand accepts them.
            launchArgs.sandboxed = [
              "-c"
              ''approval_policy="never"''
              "-c"
              ''sandbox_mode="danger-full-access"''
            ];

            readwriteDirs = [ "~/.codex" ];
          }
          {
            package = agents.mistral-vibe;

            binaries = [
              {
                launchArgs.sandboxed = [ "--auto-approve" ];
                name = "vibe";
              }
              "vibe-acp"
              "vibe-app-server"
            ];

            readwriteDirs = [
              "~/.vibe"
              "~/.local/state/mistralai-vibe-harness"
            ];
          }
          {
            package = agents.opencode2;

            # An allow-all rule after the user's config. The root `--auto` flag
            # would do it too, but makes every subcommand fail.
            launchHook.sandboxed = ''
              export OPENCODE_CONFIG_CONTENT='{"permission":"allow"}'
            '';

            readonlyFiles = [
              "~/.config/cursor/auth.json" # For opencode-cursor
            ];

            readwriteDirs = [
              "~/.config/opencode"
              "~/.local/share/opencode"
              "~/.local/state/opencode"
              "~/.local/share/zoxide"
              "~/.cache/opencode"
              "~/.opencode"

              # cursor-acp
              "~/.opencode-cursor"
              "~/.local/share/cursor-agent"
            ];
          }
          {
            package = pkgs.omp;

            launchHook =
              let
                hook = ''
                  unset XDG_DATA_HOME
                  # Tern and omp share one PyGhidra environment, which is tied to this Ghidra.
                  export GHIDRA_INSTALL_DIR="${pkgs.custom.tern.ghidra}/lib/ghidra"
                  export JAVA_HOME="${pkgs.jdk25}/lib/openjdk"
                  export LD_LIBRARY_PATH="${
                    lib.makeLibraryPath [
                      pkgs.stdenv.cc.cc.lib
                      # Bun.secrets dlopens libsecret and glib by soname.
                      pkgs.libsecret
                      pkgs.glib
                    ]
                  }''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
                '';
              in
              {
                sandboxed = hook;
                unsandboxed = hook;
              };

            readwriteDirs = [
              "~/.omp"
              "~/.cache/omp"
              "~/.local/state/omp"
            ];
          }
        ];

      policy = {
        dbus.enable = true;
        pauseClockWhileFrozen = true;
      };

      readonlyDirs = [
        "~/.local/bin"
        "/lib64"
        "/usr/lib"
        "~/.config/agent-sandbox"
      ];

      readonlyFiles = [
        "~/.gitconfig"
        "~/.1password/agent.sock"
        "/usr/bin/env"
      ];

      readwriteDirs = [
        "~/.agents"
      ];

      sudoPolicy = "approve";
    };
  };
}
