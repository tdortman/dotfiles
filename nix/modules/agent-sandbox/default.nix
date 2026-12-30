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
  noDungeonHook = ''
    export AGENT_NO_DUNGEON=1
    export PATH="${noDungeonSsh}/bin''${PATH:+:$PATH}"
  '';
  # Wrapper directory prepended to PATH for both sandboxed and unsandboxed agents.
  noDungeonSsh =
    let
      impl = pkgs.writeShellApplication {
        name = "no-dungeon-ssh";

        runtimeEnv = {
          NO_DUNGEON_REAL_RSYNC = "${pkgs.rsync}/bin/rsync";
          NO_DUNGEON_REAL_SCP = "${pkgs.openssh}/bin/scp";
          NO_DUNGEON_REAL_SFTP = "${pkgs.openssh}/bin/sftp";
          NO_DUNGEON_REAL_SSH = "${pkgs.openssh}/bin/ssh";
        };

        text = builtins.readFile ./no-dungeon-ssh.sh;
      };
    in
    pkgs.runCommand "no-dungeon-ssh-bin" { } ''
      mkdir -p "$out/bin"
      for tool in ssh scp sftp rsync; do
        ln -s ${lib.getExe impl} "$out/bin/$tool"
      done
    '';
in
{
  options.custom.agent-sandbox = {
    enable = lib.mkEnableOption "shared agent-sandbox configuration";

    commonLaunchHook = lib.mkOption {
      type = lib.types.lines;
      default = noDungeonHook;
      readOnly = true;
      description = "Launch hook applied to both sandboxed and unsandboxed agent binaries.";
    };
  };

  config = lib.mkIf cfg.enable {
    agent-sandbox = {
      enable = true;

      gates = {
        resources.enable = true;
        syscalls.enable = true;
      };

      network = {
        enable = true;

        declarativeDeny = [
          {
            host = "*.informatik.uni-mainz.de";
            port = 22;
          }
          {
            host = "mogon*.zdv.uni-mainz.de";
            port = 22;
          }
          {
            host = "gputest*.zdv.uni-mainz.de";
            port = 22;
          }
          {
            host = "sshgate.zdv.uni-mainz.de";
            port = 22;
          }
        ];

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

            launchHook = {
              sandboxed = noDungeonHook;
              unsandboxed = noDungeonHook;
            };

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

            launchHook = {
              sandboxed = noDungeonHook;
              unsandboxed = noDungeonHook;
            };

            readwriteDirs = [ "~/.codex" ];
          }
          {
            package = agents.mistral-vibe;

            binaries = [
              {
                launchArgs.sandboxed = [ "--auto-approve" ];

                launchHook = {
                  sandboxed = noDungeonHook;
                  unsandboxed = noDungeonHook;
                };

                name = "vibe";
              }
              {
                launchHook = {
                  sandboxed = noDungeonHook;
                  unsandboxed = noDungeonHook;
                };

                name = "vibe-acp";
              }
              {
                launchHook = {
                  sandboxed = noDungeonHook;
                  unsandboxed = noDungeonHook;
                };

                name = "vibe-app-server";
              }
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
            launchHook = {
              sandboxed = ''
                ${noDungeonHook}
                export OPENCODE_CONFIG_CONTENT='{"permission":"allow"}'
              '';

              unsandboxed = noDungeonHook;
            };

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
                  ${noDungeonHook}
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
