# Rebuilds only i915, as a full kernel build per update is far slower.
# Installs to updates/, which depmod prefers over the in-tree module.
{
  stdenv,
  kernel,
  kernelModuleMakeFlags,
}:

stdenv.mkDerivation {
  pname = "i915-keep-vram-backups-in-ram";
  inherit (kernel) src version;

  nativeBuildInputs = kernel.moduleBuildDependencies;

  unpackPhase = ''
    runHook preUnpack
    tar xf $src --strip-components=1 --wildcards \
      '*/drivers/gpu/drm/i915' '*/drivers/platform/x86/*.h'
    runHook postUnpack
  '';

  prePatch = ''
    file=drivers/gpu/drm/i915/gem/i915_gem_ttm_pm.c
    if ! echo "da10857b8365a387cf450bfb91284156b356506183e08bf0288c9570db0cb866  $file" | sha256sum -c --quiet; then
      echo "Linux changed $file. If i915_ttm_backup() now keeps backups off the shrinker," \
        "delete nixos-pc/i915, otherwise update this hash." >&2
      exit 1
    fi
  '';

  patches = [ ./keep-vram-backups-in-ram.patch ];

  # The trace headers are included as <../../drivers/gpu/drm/i915/...>.
  preBuild = ''
    mkdir -p include/trace
    makeFlagsArray+=("KCFLAGS=-I$PWD/include/trace")
  '';

  makeFlags = kernelModuleMakeFlags ++ [
    "-C"
    "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)/drivers/gpu/drm/i915"
    "INSTALL_MOD_PATH=${placeholder "out"}"
    "DEPMOD=true"
  ];

  buildFlags = [ "modules" ];
  installTargets = [ "modules_install" ];
  enableParallelBuilding = true;

  meta = {
    inherit (kernel.meta) license platforms;
    description = "i915 that keeps VRAM backups in RAM across hibernation";
  };
}
