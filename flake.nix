{
  description = "There are many NixOS configs, but this one is mine";

  outputs =
    inputs:
    import ./nix/lib/mk-flake.nix {
      inherit inputs;

      homeModules = with inputs; [
        agent-sandbox.homeModules.agent-sandbox
        plasma-manager.homeModules.plasma-manager
        sonora.homeModules.default
        voxtype.homeManagerModules.default
      ];

      nixosModules = with inputs; [
        agenix.nixosModules.default
        agent-sandbox.nixosModules.agent-sandbox
        bootvine.nixosModules.default
        disko.nixosModules.disko
        home-manager.nixosModules.home-manager
        kache.nixosModules.default
        nix-flatpak.nixosModules.nix-flatpak
        nix-index-database.nixosModules.nix-index
        spicetify-nix.nixosModules.default
      ];

      nixpkgsConfig = {
        allowUnfree = true;

        permittedInsecurePackages = [
          "olm-3.2.16" # nheko
        ];
      };

      overlays = with inputs; [
        kache.overlays.default
      ];

      root = ./nix;
      system = "x86_64-linux";

      templates = {
        basic = "Basic development environment";
        cpp = "C++ development environment using llvm";
        cuda = "CUDA development environment";
        cuda-oxide = "Rust development environment for cuda-oxide projects";
        package = "Package development environment";
        rust = "Rust development environment using rust-overlay";
        rust-shell = "Rust shell using rust-overlay";
        shell = "Shell environment";
      };
    };

  inputs = {
    agenix = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:ryantm/agenix";
    };

    agent-sandbox = {
      inputs = {
        pedantix.follows = "pedantix";
        treefmt-nix.follows = "treefmt-nix";
      };

      url = "github:tdortman/agent-sandbox";
    };

    bootvine = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "git+https://codeberg.org/wvhulle/bootvine";
    };

    codex-desktop-linux = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:ilysenko/codex-desktop-linux";
    };

    disko = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:nix-community/disko";
    };

    home-manager = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:nix-community/home-manager";
    };

    kache = {
      inputs = {
        nixpkgs.follows = "nixpkgs";
        treefmt-nix.follows = "treefmt-nix";
      };

      url = "github:kunobi-ninja/kache/v2.1.0";
    };

    llm-agents.url = "github:numtide/llm-agents.nix";
    nix-flatpak.url = "github:gmodena/nix-flatpak/?ref=latest";

    nix-index-database = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:nix-community/nix-index-database";
    };

    nixos-wsl = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:nix-community/NixOS-WSL/main";
    };

    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs-flox.url = "github:flox/nixpkgs/unstable";
    nixpkgs-libreoffice.url = "github:NixOS/nixpkgs/cdaea047fcab9e534ffff5011e32872ec500665d";
    nixpkgs-master.url = "github:NixOS/nixpkgs/master";

    omp = {
      inputs = {
        nixpkgs.follows = "nixpkgs";
        nixpkgs-darwin-x64.follows = "nixpkgs";
      };

      url = "github:can1357/oh-my-pi/nix-release";
    };

    pedantix = {
      inputs = {
        nixpkgs.follows = "nixpkgs";
        treefmt-nix.follows = "treefmt-nix";
      };

      url = "github:swarsel/pedantix";
    };

    plasma-manager = {
      inputs = {
        home-manager.follows = "home-manager";
        nixpkgs.follows = "nixpkgs";
      };

      url = "github:nix-community/plasma-manager";
    };

    # No nixpkgs.follows: sonora.cachix.org only has builds against its own pin.
    sonora.url = "github:sonorahq/sonora/stable";

    spicetify-nix = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:tdortman/spicetify-nix";
    };

    tern-plugins = {
      inputs = {
        nixpkgs.follows = "nixpkgs";
        pedantix.follows = "pedantix";
        treefmt-nix.follows = "treefmt-nix";
      };

      url = "github:tdortman/tern-plugins";
    };

    treefmt-nix = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:numtide/treefmt-nix";
    };

    voxtype = {
      inputs.nixpkgs.follows = "nixpkgs-flox";
      url = "github:peteonrails/voxtype";
    };
  };
}
