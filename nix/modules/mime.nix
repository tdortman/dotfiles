{
  config,
  lib,
  pkgs,
  ...
}:

let
  defaults =
    opens "librewolf" [
      "application/pdf"
      "text/html"
      "x-scheme-handler/about"
      "x-scheme-handler/http"
      "x-scheme-handler/https"
    ]
    // opens "dev.lathe.lathe" [
      "application/json"
      "application/sql"
      "application/toml"
      "application/x-fishscript"
      "application/x-shellscript"
      "application/x-tiled-tsx" # .tsx
      "application/x-yaml"
      "application/xml"
      "application/yaml"
      "text/css"
      "text/javascript"
      "text/markdown"
      "text/plain"
      "text/rust"
      "text/vnd.trolltech.linguist" # .ts
      "text/vnd.typst"
      "text/x-c++hdr"
      "text/x-c++src"
      "text/x-chdr"
      "text/x-cmake"
      "text/x-csrc"
      "text/x-go"
      "text/x-java"
      "text/x-kotlin"
      "text/x-log"
      "text/x-lua"
      "text/x-makefile"
      "text/x-nix"
      "text/x-patch"
      "text/x-python"
      "text/x-qml"
      "text/x-shellscript"
      "text/x-tex"
    ]
    // opens "org.kde.gwenview" [
      "image/avif"
      "image/bmp"
      "image/gif"
      "image/jpeg"
      "image/jxl"
      "image/png"
      "image/svg+xml"
      "image/tiff"
      "image/webp"
    ]
    // opens "mpv" [
      "video/mp4"
      "video/quicktime"
      "video/vnd.avi"
      "video/webm"
      "video/x-matroska"
      "video/x-msvideo"
    ]
    // opens "thunderbird" [
      "message/rfc822"
      "x-scheme-handler/mailto"
      "x-scheme-handler/mid"
    ]
    // opens (if config.custom.qbittorrent.enable then "qbittorrent-magnet" else "shiru") [
      "x-scheme-handler/magnet"
    ];
  opens = app: types: lib.genAttrs types (_: "${app}.desktop");
in
{
  options.custom.mime.enable = lib.mkEnableOption "default applications via XDG MIME associations";

  config = lib.mkIf config.custom.mime.enable {
    environment.variables = {
      BROWSER = "${pkgs.librewolf}/bin/librewolf";
      DEFAULT_BROWSER = "${pkgs.librewolf}/bin/librewolf";
    };

    xdg.mime = {
      # A default only counts for types the app declares itself or gains here, and Lathe
      # declares little more than text/plain.
      addedAssociations = defaults;
      defaultApplications = defaults;
    };
  };
}
