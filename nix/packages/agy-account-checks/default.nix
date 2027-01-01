{
  inputs,
  python3,
  runCommand,
}:

let
  # Copies of the scripts alone, so that no other change to the flake reruns the checks.
  agy-account = builtins.path {
    name = "agy-account";
    path = inputs.self + /home/dot_local/bin/executable_agy-account;
  };
  agy-spotlight = builtins.path {
    name = "agy-spotlight";
    path = inputs.self + /home/dot_local/bin/executable_agy-spotlight;
  };
  spotlight-stats = builtins.path {
    name = "spotlight-stats";
    path = inputs.self + /home/dot_local/bin/executable_spotlight-stats;
  };
in

# check.py drives home/dot_local/bin/agy-account as an ACP client against a stand-in for
# `agy`, and fails this build when it no longer moves a session to the next account or shortens
# tool output through the hook agy-spotlight, or spotlight-stats miscounts what that saved.
runCommand "agy-account-checks"
  {
    nativeBuildInputs = [
      (python3.withPackages (ps: [
        ps.rich
        ps.typer
      ]))
    ];

    meta.description = "Checks that agy-account rotates Antigravity CLI accounts";
  }
  ''
    export HOME=$TMPDIR/home HOOK=${agy-spotlight} STATS=${spotlight-stats}
    python ${./.}/check.py python ${agy-account}
    touch $out
  ''
