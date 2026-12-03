{
  python3,
  runCommand,
  vscode-extensions,
}:

let
  theme = vscode-extensions.pkief.material-icon-theme;
in
runCommand "tern-material-icons-${theme.version}"
  {
    meta.description = "Tern plugins drawing Material Icon Theme's file and folder icons";
  }
  "${python3.interpreter} ${./generate.py} ${theme}/share/vscode/extensions/PKief.material-icon-theme $out"
