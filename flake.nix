{
  description = "NixOS configurations for kiss, blade, ene, rook, pati0 (patio Pi), droid, and waves";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Newer nixpkgs used only to wrap the Komai AppImage. The official
    # 2026.10.25.0 build needs glibc >= 2.43; 26.05 and this flake's
    # nixpkgs-unstable lock still have 2.42. Do not use this for kiss
    # system packages, and do not bump nixpkgs-unstable just for Komai.
    nixpkgs-komai.url = "github:NixOS/nixpkgs/0bb8272318b4ca41bf0edc6224df3e3e3046b70d";
    # Waves and droid stay on 25.05. nix-darwin is glitchy until Omarchy
    # runs on M4. nix-on-droid is still release-24.05 and must not ride
    # the fleet pin.
    nixpkgs-25_05.url = "github:NixOS/nixpkgs/nixos-25.05";

    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager-25_05 = {
      url = "github:nix-community/home-manager/release-25.05";
      inputs.nixpkgs.follows = "nixpkgs-25_05";
    };

    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    emacs-overlay = {
      url = "github:nix-community/emacs-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    agent-runtime = {
      # Upstream versioned release of the always-on agent runtime. PRs go back
      # to that upstream. The private input (agents/) holds the service module.
      url = "github:NousResearch/hermes-agent/v2026.9.24";
    };

    nix-on-droid = {
      url = "github:nix-community/nix-on-droid/release-24.05";
    };

    nix-darwin = {
      url = "github:LnL7/nix-darwin/nix-darwin-25.05";
      inputs.nixpkgs.follows = "nixpkgs-25_05";
    };

    nix-homebrew = {
      url = "github:zhaofengli-wip/nix-homebrew";
    };

    # Core Linux video editor (our fork). flake = false: raw source for rustPlatform.
    opencut-src = {
      url = "github:n3k0lai/OpenCut";
      flake = false;
    };

    # Private host inventory (LAN / Tailscale / MACs / labels). Stay private.
    private = {
      url = "git+ssh://git@github.com/n3k0lai/dotfiles-private";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, nixpkgs-unstable, nixpkgs-komai, nixpkgs-25_05, home-manager, home-manager-25_05, agenix, emacs-overlay, agent-runtime, nix-on-droid, nix-darwin, nix-homebrew, opencut-src, private, ... }:
  let
    # Legacy module argument name still read by hosts/kiss.nix and the private
    # runtime module. The kiss patch (next release) removes it; until then it
    # is bound to the agent-runtime input in each specialArgs below.
    system = "x86_64-linux";
    pkgs-unstable = import nixpkgs-unstable { inherit system; config.allowUnfree = true; };
    pkgs-komai = import nixpkgs-komai { inherit system; };
    # Private agents layer (dotfiles-private agents/): runtime-specific
    # modules and per-host client keys. Absent in public-only clones.
    agentModules = host: builtins.filter builtins.pathExists [
      "${private}/agents/default.nix"
      "${private}/agents/hosts/${host}.nix"
    ];
    agentSecretsDir = ./modules/servers/secrets;
    privateHosts = nixpkgs.lib.recursiveUpdate
      (import ./modules/private/hosts.example.nix)
      (if builtins.pathExists "${private}/hosts.nix" then import "${private}/hosts.nix" else { });
  in {
    packages.x86_64-linux.opencut = pkgs-unstable.callPackage ./modules/editors/opencut/package.nix {
      src = opencut-src;
    };
    packages.x86_64-linux.komai = pkgs-komai.callPackage ./modules/desktop/komai/package.nix { };

    nixosConfigurations = {
      # Desktop workstation
      kiss = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit pkgs-unstable pkgs-komai opencut-src privateHosts; hermes-agent = agent-runtime; };
        modules = [
          ./hardware-configuration.nix
          ./configuration.nix
          ./hosts/kiss.nix
          # Discord Phoenix from the unmerged nixpkgs PR 599792; drop once it is in nixpkgs.
          ./modules/desktop/discord-phoenix.nix
          home-manager.nixosModules.home-manager
          agenix.nixosModules.default
          agent-runtime.nixosModules.default
          {
            nixpkgs.overlays = [
              agenix.overlays.default
              emacs-overlay.overlays.default
            ];
          }
        ];
      };

      # DigitalOcean server
      ene = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        # pkgs-unstable: mautrix-gmessages follows Google's monthly changes
        # (modules/servers/matrix.nix).
        specialArgs = { inherit privateHosts pkgs-unstable agentSecretsDir; hermes-agent = agent-runtime; };
        modules = [
          ./hosts/ene-hardware.nix
          ./configuration-server.nix
          ./hosts/ene.nix
          home-manager.nixosModules.home-manager
          agenix.nixosModules.default
          agent-runtime.nixosModules.default
          {
            nixpkgs.overlays = [ agenix.overlays.default ];
          }
        ] ++ agentModules "ene";
      };

      # Artemis telemetry server
      artemis = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit privateHosts; };
        modules = [
          ./hosts/artemis-hardware.nix
          ./configuration-server.nix
          ./hosts/artemis.nix
          home-manager.nixosModules.home-manager
          agenix.nixosModules.default
          {
            nixpkgs.overlays = [ agenix.overlays.default ];
          }
        ];
      };

      # Razer Blade portable workstation + Forscan VM host
      # Stays on nixpkgs-unstable. nixos-25.05 lacked the modules.builtin.modinfo
      # fix for the linux 6.12 initrd (modules-shrunk). See nixpkgs#484105.
      # Gen 11 on 26.05 / kernel 6.18 stalled after initrd on UUID-only disks.
      blade = nixpkgs-unstable.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit privateHosts; };
        modules = [
          { nixpkgs.config.allowUnfree = true; }
          ./hosts/blade-hardware.nix
          ./hosts/blade.nix
          home-manager.nixosModules.home-manager
          agenix.nixosModules.default
          { nixpkgs.overlays = [ agenix.overlays.default ]; }
        ];
      };

      # Work agent server (formerly Chat)
      rook = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit privateHosts agentSecretsDir; hermes-agent = agent-runtime; };
        modules = [
          ./hosts/rook-hardware.nix
          ./configuration-server.nix
          ./hosts/rook.nix
          # bin/default.nix (fish functions) comes via configuration-server.nix
          home-manager.nixosModules.home-manager
          agenix.nixosModules.default
          agent-runtime.nixosModules.default
          {
            nixpkgs.overlays = [ agenix.overlays.default ];
          }
        ] ++ agentModules "rook";
      };

      # Patio edge Pi (aarch64) — camera + BT fans; NOT a second HA
      # Switch on-device: nixos-rebuild switch --flake .#pati0
      pati0 = nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = { inherit privateHosts; };
        modules = [
          ./hosts/pati0-hardware.nix
          ./hosts/pati0.nix
        ];
      };
    };

    # M4 MacBook Air (nix-darwin)
    darwinConfigurations.waves = nix-darwin.lib.darwinSystem {
      system = "aarch64-darwin";
      specialArgs = {
        inherit self agenix;
        hostname = "waves";
        username = "nicho";
        inputs = { nixpkgs = nixpkgs-25_05; inherit agenix; };
      };
      modules = [
        ./hosts/waves.nix
        home-manager-25_05.darwinModules.home-manager
        {
          nixpkgs.overlays = [ agenix.overlays.default ];
        }
      ];
    };

    # Android phone (nix-on-droid)
    nixOnDroidConfigurations.droid = nix-on-droid.lib.nixOnDroidConfiguration {
      pkgs = import nixpkgs-25_05 { system = "aarch64-linux"; config.allowUnfree = true; };
      modules = [ ./hosts/droid.nix ];
      # nix-on-droid 24.05 otherwise uses its own 2024 home-manager input.
      # Keep the 25.05 pin. The fleet home-manager is 26.05.
      home-manager-path = home-manager-25_05.outPath;
      extraSpecialArgs = {
        pkgs-unstable = import nixpkgs-unstable {
          system = "aarch64-linux";
          config.allowUnfree = true;
        };
      };
    };
  };
}
