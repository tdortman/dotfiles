_:

final: prev: {
  kdePackages = prev.kdePackages.overrideScope (
    _: kprev: {
      kwin = kprev.kwin.overrideAttrs (oldAttrs: {
        patches = (oldAttrs.patches or [ ]) ++ [
          # A synchronized subsurface whose own synchronized children commit
          # twice before the parent makes the window's transaction wait on
          # itself, so the window gets no more frame callbacks or buffer
          # releases. Tern's browser blocks do this and freeze the window.
          # Drop once KWin ships it: https://bugs.kde.org/show_bug.cgi?id=529709
          (final.fetchpatch2 {
            hash = "sha256-E0Rk97RqlBNyYIpFMr98n0YX8ekeabCUN3v61wMQt1k=";
            includes = [ "src/*" ];
            name = "kwin-transaction-merge-nested-subsurfaces.patch";
            url = "https://invent.kde.org/plasma/kwin/-/commit/b27866ddb92c344037ed7a7455f9d201de091f5b.patch";
          })
        ];
      });
    }
  );
}
