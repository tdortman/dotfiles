{
  pkgs,
  inputs,
}:

let
  python = [
    "*.py"
    "*.pyi"
    "home/dot_local/bin/executable_agy-account"
    "home/dot_local/bin/executable_agy-shell-changes"
    "home/dot_local/bin/executable_agy-spotlight"
    "home/dot_local/bin/executable_spotlight-stats"
    "home/dot_local/bin/executable_tern-agy-acp"
    "home/dot_local/bin/executable_xdg-open-impl"
    "home/dot_local/bin/hip"
  ];
in
inputs.treefmt-nix.lib.evalModule pkgs {
  imports = [ inputs.pedantix.treefmtModules.default ];

  programs = {
    pedantix = {
      enable = true;

      settings = {
        attrs = {
          blank-lines = 1;
          blank-lines-mode = "multiline";
          flatten = true;
          merge = true;
          name-style = "identifier";
        };

        formatter = "nixfmt";
        inherit-placement = "front";
        inherits.name-style = "identifier";
        lets.name-style = "identifier";
        lists.sort = false;
      };
    };

    ruff-check = {
      enable = true;
      includes = python;
    };

    ruff-format = {
      enable = true;
      includes = python;
    };

    shellcheck = {
      enable = true;
      # These are zsh, which shellcheck cannot read.
      excludes = [ "home/dot_config/zsh/*" ];
      # A check script takes its helpers from the lib.sh next to its folder.
      external-sources = true;
      includes = [ "*.sh" ];
      source-path = "SCRIPTDIR";
    };
  };

  projectRootFile = "flake.nix";

  settings = {
    # ty reads what the scripts import from here. They name uv to fetch it, which
    # the sandbox of a check cannot.
    formatter.ty = {
      options = [
        "check"
        "--python"
        "${pkgs.python3.withPackages (packages: [
          packages.capstone
          packages.click
          packages.typer
        ])}"
        "--config"
        ''project-manager.script = "none"''
      ];

      command = pkgs.lib.getExe pkgs.ty;
      includes = python;
    };

    # Other people's files, kept as they came.
    global.excludes = [
      "home/dot_agents/*"
      "home/dot_nano/*"
    ];
  };
}
