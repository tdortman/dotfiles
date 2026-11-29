{
  lib,
  stdenv,
  fetchPypi,
  inputs,
}:

# llm-agents builds vibe 3.1.5 against agent-client-protocol 0.10.1, but it pins
# 0.11.0 and `vibe-acp` fails to import without it.
let
  acp =
    lib.findFirst isAcp
      (throw "mistral-vibe no longer depends on agent-client-protocol; delete nix/packages/mistral-vibe")
      vibe.dependencies;
  isAcp = dep: dep.pname or null == "agent-client-protocol";
  vibe = inputs.llm-agents.packages.${stdenv.hostPlatform.system}.mistral-vibe;
in
assert lib.assertMsg (lib.versionOlder acp.version "0.11.0")
  "llm-agents now builds mistral-vibe with agent-client-protocol ${acp.version}; delete nix/packages/mistral-vibe and use the llm-agents package again";

vibe.overridePythonAttrs (old: {
  dependencies = map (
    dep:
    if isAcp dep then
      dep.overridePythonAttrs rec {
        version = "0.11.0";

        src = fetchPypi {
          inherit version;
          hash = "sha256-iSCjsnvcyFL9fHMGb0erUyV9v75XtQXiCkDGn4ClORw=";
          pname = "agent_client_protocol";
        };
      }
    else
      dep
  ) old.dependencies;
})
