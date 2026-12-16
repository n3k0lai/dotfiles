# modules/core/dev-tools.nix
# General command line tools that used to be installed by the VS Code module.
# Kept separate so they stay installed when a GUI editor module is disabled.
{ pkgs, ... }:

{
  environment.systemPackages = with pkgs; [
    # Emacs Lisp language server support
    eask-cli          # Emacs Lisp development tool & language server
    emacs             # Emacs interpreter for Elisp support
    
    # Development helper tools
    imagemagick
    graphicsmagick
    file
    tree
    htop
    btop
    eza
    bat
    fzf
    zoxide
    delta
    duf
    ncdu
  ];
}
