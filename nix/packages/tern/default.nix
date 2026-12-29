{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  bubblewrap,
  callPackage,
  desktop-file-utils,
  glib,
  glib-networking,
  gsettings-desktop-schemas,
  jdk25,
  libGL,
  libnotify,
  libsecret,
  libxkbcommon,
  linux-pam,
  makeWrapper,
  openssh,
  openssl,
  perf,
  pipewire,
  vulkan-loader,
  wayland,
  webkitgtk_4_1,
  xdg-utils,
  zenity,
}:

let
  ghidra = callPackage ./ghidra.nix { };
  pyghidra = callPackage ./pyghidra.nix { inherit ghidra; };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "tern";
  version = "1.0.6";

  src = fetchurl {
    url = "https://github.com/stencil-hq/tern/releases/download/v${finalAttrs.version}/Tern-${finalAttrs.version}-linux-x86_64.tar.gz";
    hash = "sha256-f8yho0RAT8ktccT6MmWPC/2yqGMHGTrukiwvLpYdKvs=";
  };

  nativeBuildInputs = [
    autoPatchelfHook
    desktop-file-utils
    makeWrapper
  ];

  buildInputs = [
    openssl
    stdenv.cc.cc.lib
  ];

  installPhase = ''
    runHook preInstall

    install -Dm755 tern $out/lib/tern/tern

    # Without the schemas GTK reports -1 DPI on Wayland, breaking WebKit page
    # geometry and font sizing; glib-networking is WebKit's TLS backend.
    # PATH supplies sandboxing, credentials, desktop integration and profiling.
    # The disassembler otherwise downloads a generic Linux Ghidra and JDK.
    makeWrapper $out/lib/tern/tern $out/bin/tern \
      --prefix PATH : ${
        lib.makeBinPath [
          bubblewrap
          glib
          libnotify
          libsecret
          openssh
          perf
          xdg-utils
          zenity
        ]
      } \
      --set GHIDRA_INSTALL_DIR ${ghidra}/lib/ghidra \
      --set JAVA_HOME ${jdk25}/lib/openjdk \
      --prefix GIO_EXTRA_MODULES : ${glib-networking}/lib/gio/modules \
      --prefix XDG_DATA_DIRS : ${gsettings-desktop-schemas}/share/gsettings-schemas/${gsettings-desktop-schemas.name}

    runHook postInstall
  '';

  # `tern register` executes the ELF, so patch it before the fixup phase.
  # Every desktop entry needs the wrapper for WebKit and file dialogs.
  postInstall = ''
    autoPatchelf $out/lib/tern/tern

    HOME=$TMPDIR/home $out/lib/tern/tern register
    mkdir -p $out/share
    cp -r $TMPDIR/home/.local/share/{applications,icons} $out/share/
    rm -f $out/share/icons/hicolor/icon-theme.cache

    substituteInPlace $out/share/applications/so.stencil.tern{,.open,.url}.desktop \
      --replace-fail 'Exec="'$out'/lib/tern/tern"' "Exec=$out/bin/tern"

    desktop-file-edit \
      --set-key=Exec --set-value="$out/bin/tern open --tab %f" \
      $out/share/applications/so.stencil.tern.open.desktop

    desktop-file-edit \
      --set-generic-name="Terminal Emulator" \
      --set-comment=${lib.escapeShellArg finalAttrs.meta.description} \
      --add-category=System \
      --add-category=TerminalEmulator \
      $out/share/applications/so.stencil.tern.desktop
  '';

  runtimeDependencies = [
    libGL
    libxkbcommon
    linux-pam
    pipewire
    vulkan-loader
    wayland
    webkitgtk_4_1
  ];

  passthru = {
    inherit ghidra pyghidra;
    updateScript = [ ./update.sh ];
  };

  meta = {
    description = "GPU-accelerated terminal emulator";
    homepage = "https://build.stencil.so/tern";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "tern";
  };
})
