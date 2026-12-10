# Discord Phoenix, Discord's new official native desktop client written in Rust
# (Nitro early access since Dec 10, 2026).
#
# Vendored from the unmerged nixpkgs PR
# https://github.com/NixOS/nixpkgs/pull/599792 (head 4414c91). The files in
# ./discord-phoenix/ are copied verbatim from that commit.
#
# Removal plan: once discord-phoenix lands in the nixpkgs revision this flake
# pins, delete ./discord-phoenix/, drop the overlay below (the fallback branch
# already prefers nixpkgs' own copy), and keep the home.packages line.
{
  lib,
  pkgs,
  ...
}:

{
  nixpkgs.overlays = [
    (final: prev: {
      discord-phoenix =
        prev.discord-phoenix or (final.callPackage ./discord-phoenix/package.nix { });
    })
  ];

  # Alongside the stable discord client in hosts/kiss.nix, not instead of it.
  home-manager.users.nicho.home.packages = [ pkgs.discord-phoenix ];
}
