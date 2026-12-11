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
  cups,
  curl,
  dbus,
  expat,
  fontconfig,
  glib,
  gst_all_1,
  gtk3,
  libdrm,
  libgbm,
  libglvnd,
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
  pipewire,
  systemdLibs,
  vulkan-loader,
  wayland,
  xdg-utils,
  xz,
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
    rev = "839a0ad57e7e70b14f6f64bd3693b9b46e478e03";
    hash = "sha256-usV5dQ+7CKx8XOsy/3BLofog3NO3ZAX6UsiBYj0540M=";
  };
  # Sunbird hooks specific Phoenix builds declared in its web/discord.json,
  # handles the access gate itself, and loads via LD_PRELOAD.
  sunbird = {
    version = "0.8.1";
    discordHash = "sha256-DXwvix5nLvluDtKT46Urf/IEvJfuE2pXh/3+V73aVAI=";
    discordVersion = "2.0.100825";

    loader = fetchurl {
      url = "https://github.com/sunbird-tools/sunbird/releases/download/v${sunbird.version}/libphoenix-linux-x86_64.so";
      hash = "sha256-vwpo/y7fbVGxsEVItaSmar1DZQ8n5QAqVdc65SY+OmU=";
    };
  };
  upstreamHash = "sha256-K+P726PTtGfe2AYHEwbVYcjPT+GEY6wFbSVZkd6wTLY=";
  upstreamVersion = "2.0.101081";
in
stdenv.mkDerivation (finalAttrs: {
  pname = "discord-phoenix";
  version = if withSunbird then sunbird.discordVersion else upstreamVersion;

  src = fetchurl {
    url = "https://development.dl2.discordapp.net/distro/phoenix/development/linux/x64/${finalAttrs.version}/full.distro";
    hash = if withSunbird then sunbird.discordHash else upstreamHash;
  };

  nativeBuildInputs = [
    autoPatchelfHook
    copyDesktopItems
    makeWrapper
  ]
  ++ lib.optionals withSunbird [ brotli ]
  ++ lib.optionals (!withSunbird) [ nodejs_24 ];

  # DT_NEEDED dependencies of discord-phoenix, libdiscord_media_core.so, and libcef.so.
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

    ${lib.optionalString withSunbird ''
      install -Dm755 ${sunbird.loader} \
        $out/libexec/discord-phoenix/lib/libphoenix.so
    ''}

    install -Dm644 ${./icon.png} \
      $out/share/icons/hicolor/256x256/apps/discord-phoenix.png

    wrapperArgs=(
      --prefix GST_PLUGIN_SYSTEM_PATH_1_0 : ${lib.escapeShellArg gstPluginPath}
      --prefix PATH : ${lib.makeBinPath [ xdg-utils ]}
      --prefix XDG_DATA_DIRS : "${gtk3}/share/gsettings-schemas/${gtk3.name}"
      --suffix VK_ADD_DRIVER_FILES : "${addDriverRunpath.driverLink}/share/vulkan/icd.d"
    )
    ${lib.optionalString withSunbird ''
      wrapperArgs+=(--prefix LD_PRELOAD : "$out/libexec/discord-phoenix/lib/libphoenix.so")
    ''}

    makeWrapper $out/libexec/discord-phoenix/bin/discord-phoenix $out/bin/discord-phoenix \
      "''${wrapperArgs[@]}"

    runHook postInstall
  '';

  # Applied to both executables and shared libraries (e.g. libdiscord_media_core.so):
  # preserves dlopen lookup of bundled media libs, system graphics/video drivers
  # (CUDA/NVENC/NVDEC/Vulkan/VA-API), and media-core runtime deps.
  appendRunpaths = [
    "${placeholder "out"}/libexec/discord-phoenix/lib/discord-phoenix"
    "${addDriverRunpath.driverLink}/lib"
  ]
  ++ map (pkg: "${lib.getLib pkg}/lib") (
    [
      libdrm
      libglvnd
      libva
      vulkan-loader
      wayland
    ]
    ++ lib.optionals withSunbird [
      curl
      fontconfig
      gst_all_1.gstreamer
      libxcb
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
