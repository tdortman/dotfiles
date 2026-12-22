{
  inputs,
  python3,
  runCommand,
}:

let
  # A copy of the script alone, so that no other change to the flake reruns the checks.
  agy-account = builtins.path {
    name = "agy-account";
    path = inputs.self + /home/dot_local/bin/executable_agy-account;
  };
in

# check.py drives home/dot_local/bin/agy-account as an ACP client against a stand-in for
# `agy`, and fails this build when it no longer moves a session to the next account.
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
    export HOME=$TMPDIR/home
    python ${./.}/check.py python ${agy-account}
    touch $out
  ''
