_:

final: prev:
let
  inherit (prev) lib;
  # The id Firefox gives an extension's toolbar button.
  button =
    id:
    lib.stringAsChars (c: if builtins.match "[a-z0-9_-]" c == null then "_" else c) (lib.toLower id)
    + "-browser-action";

  # In extensions panel order, except for those with a button in navBar.
  # uBlock Origin is missing here because LibreWolf's bundled policies install it.
  # pedantix.toml sorts every list called `extensions`, so this one has another name.
  extensionIds = [
    "deArrow@ajay.app"
    "sponsorBlocker@ajay.app"
    "idcac-pub@guus.ninja" # I still don't care about cookies
    "{e737d9cb-82de-4f23-83c6-76f70a82229c}" # C/C++ Search Extension
    "{e58d3966-3d76-4cd9-8552-1582fbc800c1}" # Buster
    "{de621c74-2aa6-4c91-a2da-28d445b66bab}" # YouTube Livestreams Theater Mode
    "{036a55b4-5e72-4d05-a06c-cba2dfcc134a}" # TWP - Translate Web Pages
    "{76ef94a4-e3d0-4c6f-961a-d38a429a332b}" # TTV LOL PRO
    "gdpr@cavi.au.dk" # Consent-O-Matic
    "{a4c4eda4-fb84-4a84-b4a1-f7c1cbf2a1ad}" # Refined GitHub
    "{04188724-64d3-497b-a4fd-7caffe6eab29}" # Rust Search Extension
    "{7a7a4a92-a2a0-41d1-9fd7-1e92480d612d}" # Stylus
    "{762f9885-5a13-4abd-9c77-433dcd38b8fd}" # Return YouTube Dislike
    "{5cce4ab5-3d47-41b9-af5e-8203eea05245}" # Control Panel for Twitter
    "{531906d3-e22f-4a6c-a102-8057b88a1a63}" # SingleFile
    "amptra@keepa.com"
    "enhancerforyoutube@maximerf.addons.mozilla.org"
    "seventv-next@7tv.app"
    "enlight_highlightjs@jetpack"
    "{eac6e624-97fa-4f28-9d24-c06c9b8aa713}" # Material Icons for GitHub
    "crxviewer-firefox@robwu.nl" # Extension source viewer
    "jid0-ezUl0hF1SPM9hLO5BMBkNoblB8s@jetpack" # Transparent Standalone Images
    "jid1-xUfzOsOFlzSOXg@jetpack" # Reddit Enhancement Suite
    "videoresumer@jetpack"
    "{1be309c5-3e4f-4b99-927d-bb500eb4fa88}" # Augmented Steam
    "{4a313247-8330-4a81-948e-b79936516f78}" # Image Search Options
    "{b8326f03-322f-4112-96bd-e7996548d99f}" # Theater Mode for YouTube
    "{b8f5b973-7a28-4787-8e94-fdb7504e3991}" # PersistentPin
    "{e7f57420-5fd4-4196-9a11-ad7fc8fc921d}" # Twitch Error AutoRefresher
    "firefox@tampermonkey.net"
    "addon@darkreader.org"
    "{d634138d-c276-4fc8-924b-40a0ea21d284}" # 1Password
  ];

  navBar = [
    "back-button"
    "forward-button"
    "stop-reload-button"
    "vertical-spacer"
    "home-button"
    "urlbar-container"
    "downloads-button"
    "fxa-toolbar-menu-button"
    (button "uBlock0@raymondhill.net")
    (button "firefox@tampermonkey.net")
    (button "addon@darkreader.org")
    (button "{d634138d-c276-4fc8-924b-40a0ea21d284}") # 1Password
    "profiler-button"
    "unified-extensions-button"
    "reset-pbm-toolbar-button"
  ];

  toolbarLayout = builtins.toJSON {
    # CustomizableUI's kVersion. If it is behind the browser's, buttons new to that version get added.
    currentVersion = 28;

    placements = {
      TabsToolbar = [
        "tabbrowser-tabs"
        "new-tab-button"
        "customizableui-special-spring1"
        "alltabs-button"
      ];

      nav-bar = navBar;
      unified-extensions-area = lib.subtractLists navBar (map button extensionIds);
    };
  };
in
{
  # Policies have to go through the wrapper: a policies.json in /etc/librewolf replaces
  # LibreWolf's bundled policies instead of merging with them.
  librewolf = prev.librewolf.override (old: {
    extraPolicies = (old.extraPolicies or { }) // {
      ExtensionSettings =
        lib.recursiveUpdate
          # Without an install_url, missing extensions come from AMO and installed ones are left alone.
          (lib.genAttrs extensionIds (_: {
            installation_mode = "normal_installed";
          }))
          {
            "firefox-extension@deepl.com".runtime_blocked_hosts = [
              "*://openrouter.ai"
              "*://*.openrouter.ai"
            ];

            # invisible recaptcha enterprise drops trust to 0 when it detects buster
            "{e58d3966-3d76-4cd9-8552-1582fbc800c1}".runtime_blocked_hosts = [
              "*://motorola.com"
              "*://*.motorola.com"
            ];
          };
    };

    # The layout is pref() because a profile's saved layout would win over a defaultPref().
    extraPrefs =
      (old.extraPrefs or "")
      + builtins.readFile ./prefs.cfg
      + ''
        pref("browser.uiCustomization.state", ${builtins.toJSON toolbarLayout});
      '';
  });
}
