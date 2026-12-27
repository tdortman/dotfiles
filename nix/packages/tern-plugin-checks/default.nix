{
  lib,
  custom,
  git,
  imagemagick,
  inputs,
  jq,
  mesa,
  python3,
  runCommand,
}:

let
  # A copy of the plugins alone, so that no other change to the flake reruns the checks.
  plugins = builtins.path {
    name = "tern-plugins";
    path = inputs.self + /home/dot_config/tern/plugins;
  };
  shell-changes = builtins.path {
    name = "agy-shell-changes";
    path = inputs.self + /home/dot_local/bin/executable_agy-shell-changes;
  };
  shim = builtins.path {
    name = "tern-agy-acp";
    path = inputs.self + /home/dot_local/bin/executable_tern-agy-acp;
  };
in

# Each check in checks/ drives a headless Tern that loads the plugins of
# home/dot_config/tern/plugins and the Material icon plugins as a window does,
# and fails this build when a plugin, the shim Antigravity runs behind or its hook
# agy-shell-changes no longer does what its check looks for, or when the disassembler no
# longer starts the packaged Ghidra.
runCommand "tern-plugin-checks"
  {
    nativeBuildInputs = [
      git
      imagemagick
      jq
      python3
    ];

    meta.description = "Checks that the Tern plugins still work in the packaged Tern";
  }
  ''
    # The sandbox has no GPU, so the headless Tern draws with Mesa on the CPU.
    export HOME=$TMPDIR/home LIBGL_ALWAYS_SOFTWARE=1 \
      __EGL_VENDOR_LIBRARY_FILENAMES=${mesa}/share/glvnd/egl_vendor.d/50_mesa.json

    mkdir plugins
    cp -r ${plugins}/* ${custom.tern-material-icons}/* plugins/

    # chezmoi installs a `private_` file as a copy under the name after that prefix, which a
    # plugin's UI files need: Tern follows no symlink to them.
    chmod -R u+w plugins
    for file in plugins/*/private_*; do
      mv "$file" "''${file%/*}/''${file##*/private_}"
    done

    for check in ${./.}/checks/*.sh; do
      bash $check ${lib.getExe custom.tern} plugins ${shim} ${shell-changes} ${custom.tern.pyghidra}
    done

    touch $out
  ''
