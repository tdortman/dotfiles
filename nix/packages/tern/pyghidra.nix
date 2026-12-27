{
  stdenv,
  autoPatchelfHook,
  ghidra,
  python313,
}:

# The folder pyghidra-VERSION that Tern and omp otherwise build in ~/.omp/agent/ghidra from
# the wheels Ghidra bundles. They use it while .omp-ready names this version and this Ghidra.
stdenv.mkDerivation {
  inherit (ghidra) version;
  pname = "tern-pyghidra";
  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ stdenv.cc.cc.lib ];

  installPhase = ''
    runHook preInstall

    wheels=${ghidra}/lib/ghidra/Ghidra/Features/PyGhidra/pypkg/dist
    version=$(basename $wheels/pyghidra-*-py3-none-any.whl -py3-none-any.whl)
    version=''${version#pyghidra-}
    venv=$out/pyghidra-$version

    ${python313.interpreter} -m venv $venv
    $venv/bin/python -m pip install --disable-pip-version-check \
      --no-index --find-links $wheels pyghidra==$version
    printf '%s\n' $version ${ghidra}/lib/ghidra > $venv/.omp-ready

    runHook postInstall
  '';

  dontUnpack = true;
  meta.description = "PyGhidra environment for the disassembler of Tern and omp";
}
