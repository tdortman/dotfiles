_:

_:

prev: {

  teams-for-linux = prev.teams-for-linux.overrideAttrs (oldAttrs: {
    patches = (oldAttrs.patches or [ ]) ++ [
      # With auth.reauthRecovery on, a stale session gets
      # Teams' ignorable "sign in again" banner (click = in-app recovery)
      # instead of an automatic reload into the account picker.
      ./no-silent-auth-recovery-reload.patch
      # Tenants that hide "Stay signed in?" only issue a
      # session-cookie login, so restarts force a new sign-in once the 24 h
      # SPA refresh token runs out. Persist it and keep it in use.
      ./keep-entra-session-across-restarts.patch
    ];
  });
}
