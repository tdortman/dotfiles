{
  description = "CUDA development environment";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    treefmt-nix = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:numtide/treefmt-nix";
    };
  };

  outputs =
    {
      nixpkgs,
      self,
      treefmt-nix,
      ...
    }:
    let
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          config.allowUnfree = true;
        };
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      treefmtEval = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
        in
        treefmt-nix.lib.evalModule pkgs {
          programs = {
            clang-format = {
              enable = true;
              package = pkgs.llvmPackages_22.clang-tools;
            };

            meson.enable = true;
            nixfmt.enable = true;
            prettier.enable = true;
            ruff-check.enable = true;
            ruff-format.enable = true;

            shellcheck = {
              enable = true;
              includes = [ "*.sh" ];
            };

            shfmt = {
              enable = true;
              indent_size = 2;
            };

            taplo.enable = true;
          };

          projectRootFile = "flake.nix";

          settings = {
            excludes = [
              "subprojects/packagefiles/**/*.patch"
              "subprojects/*.wrap"
              "flake.lock"
            ];

            formatter = {
              clang-format.includes = [
                "*.cu"
                "*.cuh"
              ];

              # A sandboxed check cannot let uv fetch imports: add what scripts import to this python with withPackages.
              ty = {
                options = [
                  "check"
                  "--python"
                  "${pkgs.python3}"
                  "--config"
                  ''project-manager.script = "none"''
                ];

                command = pkgs.lib.getExe pkgs.ty;

                includes = [
                  "*.py"
                  "*.pyi"
                ];
              };
            };
          };
        }
      );
    in
    {
      checks = forAllSystems (system: {
        formatting = treefmtEval.${system}.config.build.check self;
      });

      devShells = forAllSystems (
        system:
        let
          buildInputs = [
            cudaToolkit
            pkgs.stdenv.cc.cc.lib
          ];
          cuda = {
            version = {
              complete = cudaPkgs.cudaMajorMinorVersion;
              major = cudaPkgs.cudaMajorVersion;
              minor = lib.lists.last (builtins.splitVersion cuda.version.complete);
            };

            arch = "1200";
            path = cudaToolkit;
            smTarget = "sm_120";
          };
          cudaPkgs = pkgs.cudaPackages_13_5;
          cudaToolkit = pkgs.symlinkJoin {
            name = "cuda-toolkit";

            paths = with cudaPkgs; [
              cccl
              cuda_crt
              cuda_cudart
              cuda_cuobjdump
              cuda_gdb.bin
              cuda_nvcc
              cuda_nvdisasm
              cuda_profiler_api.include
              cuda_sanitizer_api
              nsight_compute
              nsight_systems
            ];
          };
          lib = pkgs.lib;
          llvmPkgs = pkgs.llvmPackages_22;
          nativeBuildInputs = with pkgs; [
            llvmPkgs.clang
            llvmPkgs.clang-tools
            meson
            ninja
            pkg-config
            treefmtEval.${system}.config.build.wrapper
          ];
          pkgs = pkgsFor system;
        in
        {
          default = pkgs.mkShell {
            inherit buildInputs nativeBuildInputs;

            env = {
              CPATH = lib.makeIncludePath [ cuda.path ];
              CUDA_HOME = cuda.path;

              LD_LIBRARY_PATH = "${
                lib.makeLibraryPath (buildInputs ++ nativeBuildInputs)
              }:/run/opengl-driver/lib";
            };

            shellHook = ''
              export PATH="${cuda.path}/compute-sanitizer:$PATH"

              if [ ! -e .clangd ]; then
                cat > .clangd <<EOF
              CompileFlags:
                Compiler: ${llvmPkgs.clang}/bin/clang++
                Add:
                  - -std=c++20
                  - -D__INTELLISENSE__
                  - -D__CLANGD__
                  - -I${cuda.path}/include
                  - -I$(pwd)/include
                  - -idirafter
                  - $(g++ -print-file-name=include)

                Remove:
                  - -Xcompiler=*
                  - -G
                  - "-arch=*"
                  - "-rdc=*"
                  - "-isystem=*"
                  - "-Xfatbin*"
                  - "-Xnvlink*"
                  - "-Xptxas*"
                  - "-gencode*"
                  - "--generate-code*"
                  - "--generate-line-info"
                  - "--compiler-options*"
                  - "--expt-extended-lambda"
                  - "--expt-relaxed-constexpr"
                  - "-forward-unknown-to-host-compiler"
                  - "-Werror=cross-execution-space-call"

              Diagnostics:
                UnusedIncludes: None

              ---

              If:
                PathMatch: .*\.(cu|cuh)$

              CompileFlags:
                Add:
                  - -xcuda
                  - --cuda-path=${cuda.path}
                  - --cuda-gpu-arch=${cuda.smTarget}
                  - -D__LIBCUDACXX__STD_VER=${cuda.version.major}
                  - -D__CUDACC_VER_MAJOR__=${cuda.version.major}
                  - -D__CUDACC_VER_MINOR__=${cuda.version.minor}
                  - -D__CUDA_ARCH__=${cuda.arch}
                  - -D__CUDACC_EXTENDED_LAMBDA__

              Diagnostics:
                Suppress:
                  - variadic_device_fn
                  - attributes_not_allowed
                  - undeclared_var_use_suggest
                  - typename_invalid_functionspec
                  - expected_expression
                  - deduction_guide_target_attr
              EOF

                echo ".clangd created by flake shellHook"
              fi
            '';
          };
        }
      );

      formatter = forAllSystems (system: treefmtEval.${system}.config.build.wrapper);
    };
}
