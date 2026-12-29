{
  lib,
  stdenv,
  fetchurl,
  fetchFromGitHub,
  addDriverRunpath,
  alsa-lib,
  at-spi2-atk,
  at-spi2-core,
  atk,
  autoPatchelfHook,
  brotli,
  cairo,
  copyDesktopItems,
  coreutils,
  cups,
  curl,
  dbus,
  desktop-file-utils,
  expat,
  fontconfig,
  gdk-pixbuf,
  glib,
  glib-networking,
  gobject-introspection,
  gst_all_1,
  gtk3,
  harfbuzz,
  kdePackages,
  krb5,
  libayatana-appindicator,
  libdrm,
  libgbm,
  libglvnd,
  libnotify,
  libpulseaudio,
  libva,
  libx11,
  libxcb,
  libxcomposite,
  libxcursor,
  libxdamage,
  libxext,
  libxfixes,
  libxi,
  libxkbcommon,
  libxrandr,
  libxrender,
  makeDesktopItem,
  makeWrapper,
  nodejs_24,
  nspr,
  nss,
  pango,
  pciutils,
  pipewire,
  python3,
  speechd,
  systemd,
  systemdLibs,
  vulkan-loader,
  wayland,
  wl-clipboard,
  xclip,
  xdg-utils,
  xsel,
  xz,
  zenity,
  enableExperiments ? true,
  withSunbird ? false,
}:

let
  gstPluginPath = lib.makeSearchPath "lib/gstreamer-1.0" [
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-good
    gst_all_1.gst-plugins-bad
    gst_all_1.gst-plugins-ugly
    gst_all_1.gst-libav
  ];
  patcher = fetchFromGitHub {
    owner = "Vendicated";
    repo = "DiscordPhoenixPatcher";
    rev = "3422a81ddeac63ddc6bef7f18d963556732fdd9e";
    hash = "sha256-Nqv2WrIR9jcQlllRlSkriD5BC88u1P8bAq5aAn8RRBI=";
  };
  # Sunbird hooks specific Phoenix builds declared in its web/discord.json
  # and handles the access gate itself.
  sunbird = {
    version = "0.8.9";
    discordChannel = "stable";
    discordHash = "sha256-UXd5pUiBUTFOCiiwI3ZQm+iWwF7L/iNf0GJpO/kaZN0=";
    discordVersion = "2.0.101652";

    loader = fetchurl {
      url = "https://github.com/sunbird-tools/sunbird/releases/download/v${sunbird.version}/libphoenix-linux-x86_64.so";
      hash = "sha256-7JMmIqLXg+aDLxL01EVzPnSThuEs4goZ4Kyfdvgeswc=";
    };
  };
  # Sunbird's tray runs `python3 -I -c` against PyGObject with the GTK 3 and AppIndicator typelibs.
  trayPython = python3.withPackages (ps: [ ps.pygobject3 ]);
  trayTypelibPath = lib.makeSearchPath "lib/girepository-1.0" (
    map lib.getLib [
      atk
      gdk-pixbuf
      gobject-introspection
      gtk3
      harfbuzz
      libayatana-appindicator
      pango
    ]
  );
  upstreamHash = "sha256-fXfDs5P2GUH5KkLZlkWxnEO3BdRQd2Vw7HzgqCXeY2Q=";
  upstreamVersion = "2.0.102043";
in
stdenv.mkDerivation (finalAttrs: {
  pname = "discord-phoenix";
  version = if withSunbird then sunbird.discordVersion else upstreamVersion;

  src =
    let
      channel = if withSunbird then sunbird.discordChannel else "development";
    in
    fetchurl {
      url = "https://${channel}.dl2.discordapp.net/distro/phoenix/${channel}/linux/x64/${finalAttrs.version}/full.distro";
      hash = if withSunbird then sunbird.discordHash else upstreamHash;
    };

  nativeBuildInputs = [
    autoPatchelfHook
    copyDesktopItems
    makeWrapper
  ]
  ++ lib.optionals withSunbird [ brotli ]
  ++ lib.optionals (!withSunbird) [ nodejs_24 ];

  # DT_NEEDED dependencies of discord-phoenix, libdiscord_media_core.so, and libcef.so,
  # plus the libva-x11 preload added in installPhase.
  buildInputs = [
    alsa-lib
    at-spi2-atk
    at-spi2-core
    atk
    cairo
    cups
    dbus
    expat
    glib
    libgbm
    libpulseaudio
    libva
    libx11
    libxcb
    libxcomposite
    libxdamage
    libxext
    libxfixes
    libxkbcommon
    libxrandr
    nspr
    nss
    pango
    stdenv.cc.cc.lib
    systemdLibs
  ];

  installPhase = ''
    runHook preInstall

    ${
      if withSunbird then
        ''
          mkdir -p patched
          brotli -dc "$src" | tar -x -C patched --strip-components=1 files
        ''
      else
        ''
          node ${patcher}/scripts/patchDesktop.ts \
            --input "$src" \
            --platform linux \
            --architecture x64 \
            --output patched \
            ${lib.optionalString (!enableExperiments) "--no-experiments"}
        ''
    }

    mkdir -p $out/libexec/discord-phoenix $out/share
    if [ -d patched/share/doc ]; then
      mv patched/share/doc $out/share/
    fi
    if [ -d patched/share/icons ]; then
      mv patched/share/icons $out/share/
    fi
    rm -rf patched/share
    mv patched/* $out/libexec/discord-phoenix/

    # The helper dlopens libopenh264 from a memfd and starts with an empty
    # environment, so libstdc++ has to be loaded before that library needs it.
    patchelf --add-needed libstdc++.so.6 \
      $out/libexec/discord-phoenix/lib/discord-phoenix/discord-openh264-helper

    # Host VA-API drivers dlopen libva-x11 from a RUNPATH that cannot reach it, so
    # every executable that can load one has it loaded already.
    for exe in bin/discord-phoenix lib/discord-phoenix/{discord_media,video-codec-probe} \
      lib/discord-phoenix/modules/discord_cef-0/discord_cef/discord-phoenix-cef-helper; do
      patchelf --add-needed libva-x11.so.2 $out/libexec/discord-phoenix/$exe
    done

    ${lib.optionalString withSunbird ''
      install -Dm755 ${sunbird.loader} \
        $out/libexec/discord-phoenix/lib/libphoenix.so
      # DT_NEEDED, not a wrapper LD_PRELOAD: Discord restarts (Ctrl+R) by
      # re-executing this binary directly, and without the loader the access
      # gate signs the account out.
      patchelf --add-needed $out/libexec/discord-phoenix/lib/libphoenix.so \
        $out/libexec/discord-phoenix/bin/discord-phoenix
    ''}

    install -Dm644 ${./icon.png} \
      $out/share/icons/hicolor/256x256/apps/discord-phoenix.png

    makeWrapper $out/libexec/discord-phoenix/bin/discord-phoenix $out/bin/discord-phoenix \
      --prefix GIO_EXTRA_MODULES : ${glib-networking}/lib/gio/modules \
      --prefix GST_PLUGIN_SYSTEM_PATH_1_0 : ${lib.escapeShellArg gstPluginPath} \
      --prefix PATH : ${
        lib.makeBinPath (
          [
            desktop-file-utils
            kdePackages.kde-cli-tools
            kdePackages.kdialog
            kdePackages.kwallet
            speechd
            systemd
            xdg-utils
            zenity
          ]
          ++ lib.optionals withSunbird [
            coreutils
            libnotify
            trayPython
            wl-clipboard
            xclip
            xsel
          ]
        )
      } \
      --prefix XDG_DATA_DIRS : "${gtk3}/share/gsettings-schemas/${gtk3.name}" \
      --suffix VK_ADD_DRIVER_FILES : "${addDriverRunpath.driverLink}/share/vulkan/icd.d" \
      ${lib.optionalString withSunbird "--prefix GI_TYPELIB_PATH : ${trayTypelibPath}"}

    runHook postInstall
  '';

  # Applied to both executables and shared libraries (e.g. libdiscord_media_core.so):
  # preserves dlopen lookup of bundled media libs, system graphics/video drivers
  # (CUDA/NVENC/NVDEC/Vulkan/VA-API), and media-core runtime deps. A dlopen only
  # searches the caller's own RUNPATH, so what libcef.so, libffmpeg.so and
  # libphoenix.so load by name has to be listed here, not only in runtimeDependencies.
  appendRunpaths = [
    "${placeholder "out"}/libexec/discord-phoenix/lib/discord-phoenix"
    "${addDriverRunpath.driverLink}/lib"
  ]
  ++ map (pkg: "${lib.getLib pkg}/lib") (
    [
      curl
      gdk-pixbuf
      gst_all_1.gst-plugins-base
      gst_all_1.gstreamer
      gtk3
      krb5
      libdrm
      libglvnd
      libpulseaudio
      libva
      libxcb
      libxcursor
      pciutils
      pipewire
      speechd
      vulkan-loader
      wayland
    ]
    ++ lib.optionals withSunbird [
      fontconfig
      glib
      xz
    ]
  );

  desktopItems = [
    (makeDesktopItem {
      categories = [
        "Network"
        "InstantMessaging"
      ];

      comment = finalAttrs.meta.description;
      desktopName = "Discord Phoenix";
      exec = "discord-phoenix --url -- %u";
      genericName = "Instant Messenger";
      icon = "discord-phoenix";
      mimeTypes = [ "x-scheme-handler/discord" ];
      name = "com.discord.libdiscord";
      startupWMClass = "com.discord.libdiscord";
    })
  ];

  dontStrip = true;
  dontUnpack = true;

  # Libraries dlopen'd at runtime by executables for Wayland/X11, Vulkan/EGL,
  # hardware video, GStreamer playback, PipeWire screen capture, and CEF checks.
  runtimeDependencies = map lib.getLib [
    at-spi2-atk
    cups
    fontconfig
    gst_all_1.gst-plugins-bad
    gst_all_1.gst-plugins-base
    gst_all_1.gstreamer
    gtk3
    libdrm
    libgbm
    libglvnd
    libpulseaudio
    libva
    libx11
    libxcb
    libxcursor
    libxi
    libxkbcommon
    libxrender
    nspr
    nss
    pipewire
    vulkan-loader
    wayland
  ];

  passthru = {
    inherit patcher sunbird;
    updateScript = [ ./update.sh ];
  };

  meta = {
    description = "Native desktop client for Discord (Phoenix)";
    homepage = "https://discord.com";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "discord-phoenix";
  };
})
