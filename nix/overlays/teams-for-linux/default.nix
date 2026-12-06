_:

_:

prev: {
  # Local patch: upstream cleans expired auth cookies from Profile 0's
  # session only, so a second profile can start with the stale "sign in
  # again" banner. Drop the patch once upstream cleans each profile view.
  teams-for-linux = prev.teams-for-linux.overrideAttrs (oldAttrs: {
    patches = (oldAttrs.patches or [ ]) ++ [
      ./clean-expired-auth-cookies-per-profile-session.patch
      # Local preference: with auth.reauthRecovery on, a stale session gets
      # Teams' ignorable "sign in again" banner (click = in-app recovery)
      # instead of an automatic reload into the account picker.
      ./no-silent-auth-recovery-reload.patch
      # On every shutdown the main process spins in a warning -> log -> IPC
      # loop and holds the session for the full 90s stop timeout until SIGKILL.
      ./disable-electron-log-ipc-transport.patch
      # Local workaround: tenants that hide "Stay signed in?" only issue a
      # session-cookie login, so restarts force a new sign-in once the 24 h
      # SPA refresh token runs out. Persist it and keep it in use.
      ./keep-entra-session-across-restarts.patch
    ];
  });
}
