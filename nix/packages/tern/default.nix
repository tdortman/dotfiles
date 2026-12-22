{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  bubblewrap,
  desktop-file-utils,
  gitMinimal,
  glib,
  glib-networking,
  gsettings-desktop-schemas,
  imagemagick,
  jq,
  kdotool,
  libGL,
  libnotify,
  libsecret,
  libxkbcommon,
  linux-pam,
  makeWrapper,
  mesa,
  openssh,
  openssl,
  patchelf,
  perf,
  perl,
  pipewire,
  python3,
  vulkan-loader,
  wayland,
  webkitgtk_4_1,
  xdg-utils,
  zenity,
}:

let
  # The build service's ID of the pinned release, which the download URL
  # carries. It can publish a version more than once.
  build = "20261220-234644-5803524";

  # What each patch adds, as a check that Tern passes with the patch and fails
  # without it.
  checks = {
    delete-key = ./delete-key/check.sh;
    files-watch = ./files-watch/check.sh;
    inline-code = ./inline-code/check.sh;
    marker-refresh = ./marker-refresh/check.sh;
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "tern";
  version = "1.0.1";

  src = fetchurl {
    url = "https://build.stencil.so/d/tern/${build}/Tern-${finalAttrs.version}-linux-x86_64.tar.gz";
    hash = "sha256-qfRVenGzHYBBJRl0kqe/fIhLm3tZ7EF+lfrjcYFf23E=";
  };

  nativeBuildInputs = [
    (python3.withPackages (ps: [
      ps.capstone
      ps.typer
    ]))
    autoPatchelfHook
    desktop-file-utils
    makeWrapper
    patchelf
    perl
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
      --prefix GIO_EXTRA_MODULES : ${glib-networking}/lib/gio/modules \
      --prefix XDG_DATA_DIRS : ${gsettings-desktop-schemas}/share/gsettings-schemas/${gsettings-desktop-schemas.name}

    runHook postInstall
  '';

  # `tern register` executes the ELF, so patch it before the fixup phase.
  # Every desktop entry needs the wrapper for WebKit and file dialogs.
  postInstall = ''
    autoPatchelf $out/lib/tern/tern

    # Tern builds the login environment it gives panes, and the sandbox helper
    # behind a tab's resource limits, around this baked PATH; the FHS default
    # holds nothing on NixOS, so the helper cannot find systemctl. Rust bakes a
    # literal's length into the executable, so the replacement stays 44 bytes
    # (`:/..` pads the tail) and a build fails when a release moves it.
    perl -0777 -pi -e '
      my ($old, $new) = (q{/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin},
                         q{/run/current-system/sw/bin:/usr/bin:/bin:/..});
      die "login PATH literals differ in length\n" unless length($old) == length($new);
      my $n = s/\Q$old\E/$new/g;
      die "found $n login PATH literals, want 1\n" unless $n == 1;
    ' $out/lib/tern/tern

    # The sandbox has no GPU, so the headless Tern draws with Mesa on the CPU.
    export LIBGL_ALWAYS_SOFTWARE=1 \
      __EGL_VENDOR_LIBRARY_FILENAMES=${mesa}/share/glvnd/egl_vendor.d/50_mesa.json

    # A patch is obsolete once Tern passes its check before the patch is applied:
    # the release does by itself what the patch adds. Fail then, naming the patch
    # to remove.
    mkdir -p $TMPDIR/unpatched-home
    ${lib.concatStrings (
      lib.mapAttrsToList (name: check: ''
        if HOME=$TMPDIR/unpatched-home bash ${check} $out/bin/tern >/dev/null 2>&1; then
          echo "tern-${name}: Tern $version passes ${name}/check.sh unpatched, so the patch is obsolete. Remove it" >&2
          exit 1
        fi
      '') checks
    )}

    # Delete in the Files pane moves the selection to the Trash as Ctrl+Backspace
    # does; Tern leaves the key to the rest of the window. patch.py points Delete's
    # cases, where Tern decides whether the pane takes a key and in the pane's key
    # handler, at the answer yes and at the call that trashes. It finds them by what
    # the code does and fails the build when a release changes that; the install
    # check presses Delete.
    python3 ${./delete-key/patch.py} $out/lib/tern/tern

    # Place the Markdown view's Git change markers again when it scrolls; Tern
    # places them for the paragraphs in view and leaves those scrolled into
    # view without any. locate.py finds the code the hook replaces by what it
    # does and fails the build when a release changes that; the install check
    # unfolds a section above changed paragraphs, which moves them after the
    # markers were placed.
    python3 ${./marker-refresh/locate.py} $out/lib/tern/tern --output marker_layout.hpp
    $CXX -std=c++23 -O2 -shared -fPIC -fvisibility=hidden -Wall -Wextra -I. \
      -o $out/lib/tern/libtern-marker-refresh.so ${./marker-refresh/marker_refresh.cpp}

    # Draw `code` spans in Git commit messages as inline code chips. locate.py
    # derives the hook's addresses from this executable and fails the build when
    # a release changes the code they come from; the install check looks for the
    # chips in a commit's message.
    python3 ${./inline-code/locate.py} $out/lib/tern/tern --output layout.hpp
    $CXX -std=c++23 -O2 -shared -fPIC -fvisibility=hidden -Wall -Wextra -I. \
      -o $out/lib/tern/libtern-inline-code.so ${./inline-code/inline_code.cpp}

    # Read Git status for the Files pane again when something changes in a folder
    # the tree has not opened, and after a commit: Tern only hears of changes to
    # the entries of the folders it lists. The library stands in front of libc's
    # inotify_add_watch, read and close and takes no addresses from this
    # executable; the install check fails the build when a release changes what
    # it relies on.
    $CXX -std=c++23 -O2 -shared -fPIC -fvisibility=hidden -Wall -Wextra \
      -o $out/lib/tern/libtern-files-watch.so ${./files-watch/files_watch.cpp}

    # Trash files on the home folder's mount into the home Trash, Btrfs subvolumes
    # included: Tern compares devices and gives each subvolume a .Trash-1000 of its
    # own. The library replaces that comparison, which locate.py finds by what it
    # does and fails the build when a release changes, and copies an entry into or
    # out of the home Trash when renaming it fails across subvolumes.
    python3 ${./home-trash/locate.py} $out/lib/tern/tern --output home_trash_layout.hpp
    $CXX -std=c++23 -O2 -shared -fPIC -fvisibility=hidden -Wall -Wextra -I. \
      -o $out/lib/tern/libtern-home-trash.so ${./home-trash/home_trash.cpp}

    patchelf \
      --add-needed libtern-files-watch.so \
      --add-needed libtern-home-trash.so \
      --add-needed libtern-inline-code.so \
      --add-needed libtern-marker-refresh.so \
      --add-rpath $out/lib/tern \
      $out/lib/tern/tern

    HOME=$TMPDIR/home $out/lib/tern/tern register
    mkdir -p $out/share
    cp -r $TMPDIR/home/.local/share/{applications,icons} $out/share/
    rm -f $out/share/icons/hicolor/icon-theme.cache

    substituteInPlace $out/share/applications/so.stencil.tern{,.open,.url}.desktop \
      --replace-fail 'Exec="'$out'/lib/tern/tern"' "Exec=$out/bin/tern"

    # Raise the running Plasma window before selecting the file tab.
    makeWrapper $out/bin/tern $out/bin/tern-open \
      --add-flags "open --tab" \
      --run ${lib.escapeShellArg ''
        if [[ "''${KDE_SESSION_VERSION:-}" == 6 ]]; then
          window=$(${lib.getExe' kdotool "kdotool"} search --limit 1 --class '^so\.stencil\.tern$') || exit $?
          if [[ -n $window ]]; then
            ${lib.getExe' kdotool "kdotool"} windowactivate "$window" || exit $?
          fi
        fi
      ''}

    # Only the main launcher may claim windows for Plasma taskbar grouping.
    desktop-file-edit --remove-key=StartupWMClass \
      $out/share/applications/so.stencil.tern.url.desktop

    # Reusing a window does not complete a new-window startup notification.
    desktop-file-edit \
      --set-key=Exec --set-value="$out/bin/tern-open %f" \
      --set-key=StartupNotify --set-value=false \
      --remove-key=StartupWMClass \
      $out/share/applications/so.stencil.tern.open.desktop

    desktop-file-edit \
      --set-generic-name="Terminal Emulator" \
      --set-comment=${lib.escapeShellArg finalAttrs.meta.description} \
      --add-category=System \
      --add-category=TerminalEmulator \
      $out/share/applications/so.stencil.tern.desktop
  '';

  doInstallCheck = true;

  nativeInstallCheckInputs = [
    gitMinimal
    imagemagick
    jq
  ];

  installCheckPhase = ''
    runHook preInstallCheck

    export HOME=$TMPDIR/home
    ${lib.concatStrings (lib.mapAttrsToList (_: check: "bash ${check} $out/bin/tern\n") checks)}

    runHook postInstallCheck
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

  meta = {
    description = "GPU-accelerated terminal emulator";
    homepage = "https://build.stencil.so/tern";
    license = lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "tern";
  };
})
