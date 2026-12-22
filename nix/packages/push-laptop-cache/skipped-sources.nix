# Evaluates a NixOS system again with every nixpkgs instance tracing the
# sources of the unfree packages whose license does not allow redistribution
# (`unfree-src <drv>`) and of the packages that only repackage upstream binaries
# (`binary-src <drv>`), and returns the toplevel drvPath. The traces are the
# output; the assertion makes sure the traced evaluation produced the same
# derivations.
system:
let
  inherit (system) pkgs;
  inherit (pkgs) lib;
  inherit (traced.config.system.build.toplevel) drvPath;
  # The channels overlay imports these from other nixpkgs inputs.
  nested =
    _: prev: lib.genAttrs [ "cuda" "master" ] (name: reimport prev.${name} prev.${name}.overlays);
  reimport =
    instance: overlays:
    import instance.path {
      inherit overlays;
      config = traceSources instance.config;
      localSystem = instance.stdenv.hostPlatform;
    };
  traceSources =
    config:
    config
    // {
      # Only asked about packages with a provenance other than source.
      allowNonSource = false;

      allowNonSourcePredicate =
        attrs:
        lib.elem lib.sourceTypes.fromSource (lib.toList attrs.meta.sourceProvenance)
        || traceSrcs "binary" attrs;

      allowUnfree = false;

      allowUnfreePredicate =
        attrs:
        lib.all (license: license.redistributable or false) (lib.toList (attrs.meta.license or [ ]))
        || traceSrcs "unfree" attrs;
    };
  traceSrcs =
    kind: attrs:
    lib.foldr (src: acc: builtins.trace "${kind}-src ${src.drvPath or ""}" acc) true (
      lib.toList (attrs.srcs or attrs.src or [ ])
    );
  traced = system.extendModules {
    modules = [ { _module.args.pkgs = lib.mkForce (reimport pkgs (pkgs.overlays ++ [ nested ])); } ];
  };
in
assert lib.assertMsg (
  drvPath == system.config.system.build.toplevel.drvPath
) "the traced evaluation built a different system";
drvPath
