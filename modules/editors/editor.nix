# modules/editors/editor.nix
# Grok Build desktop as the main GUI coding client on the Linux GUI client
# hosts, kiss and blade.
#
# Usage: import this module and set modules.editors.editor.enable = true.
#   - Grok Build desktop is installed from modules/editors/editor/package.nix.
#   - modules.editors.editor.wayland.enable = true adds native Wayland flags
#     to the launcher wrapper (off by default).
#   - modules.editors.cursor.enable is forced off where that option is
#     declared (kiss still imports modules/editors/cursor.nix; blade no
#     longer does). This removes pkgs.code-cursor.
#   - modules.editors.vscode.enable is forced off where declared (kiss).
#   - zed-editor is listed directly in hosts/kiss.nix systemPackages, so on
#     kiss it is removed with agents/patches/kiss.nix.patch.
#   - Workspace files and the cursor:// and vscode:// URL schemes open in
#     Grok Build.
#   - The in-app updater is turned off for nicho through the Linux policy
#     file ~/.cursor/policy.json (policy name UpdateMode), so the pinned
#     version only changes when the package is bumped.
{ config, options, lib, pkgs, ... }:

let
  cfg = config.modules.editors.editor;
  grok-build = pkgs.callPackage ./editor/package.nix { waylandSupport = cfg.wayland.enable; };
  hasOption = path: lib.hasAttrByPath path options;
in
{
  options.modules.editors.editor = {
    enable = lib.mkEnableOption "Grok Build desktop as the main GUI coding client";
    wayland.enable = lib.mkEnableOption "native Wayland for Grok Build desktop (ozone Wayland platform, Wayland window decorations and Wayland IME)";
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      environment.systemPackages = [ grok-build ];

      environment.sessionVariables.NIXOS_OZONE_WL = "1";

      home-manager.users.nicho.home.file.".cursor/policy.json".text =
        builtins.toJSON { UpdateMode = "none"; } + "\n";

      xdg.mime.enable = true;
      xdg.mime.defaultApplications = {
        "application/x-cursor-workspace" = lib.mkForce "grok-build.desktop";
        "x-scheme-handler/cursor" = lib.mkForce "grok-build-url-handler.desktop";
        "x-scheme-handler/vscode" = lib.mkForce "grok-build-url-handler.desktop";
      };
    }
    (lib.optionalAttrs (hasOption [ "modules" "editors" "cursor" "enable" ]) {
      modules.editors.cursor.enable = lib.mkForce false;
    })
    (lib.optionalAttrs (hasOption [ "modules" "editors" "vscode" "enable" ]) {
      modules.editors.vscode.enable = lib.mkForce false;
    })
  ]);
}
