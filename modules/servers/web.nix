# Caddy web server module
# Serves static sites and reverse proxies to services
{ config, pkgs, lib, ... }:

let
  # Static sites fetched from GitHub at build time
  # TODO: fill sha256 hashes (run `nix-prefetch-url --unpack <url>` to get them)
  comfysh = pkgs.fetchFromGitHub {
    owner = "n3k0lai";
    repo = "comfy.sh";
    rev = "5001ca4ca6a62194c37b22135f464ff6cf6f3a7e";
    sha256 = "sha256-nl/cDb/R8qZAZC+O/MQ9xanmer7V6AC3QGYqKlwwgxo=";
  };
in
{
  imports = [ ./static-sites.nix ];

  # Pull-deployed sites (see static-sites.nix): follow a branch, not a Nix pin.
  # Vhost (root * /var/lib/static-sites/<name>/current) is generated there.
  services.staticSites.bruhxd = {
    repo = "https://github.com/n3k0lai/bruhxd.git";
    branch = "main";
    buildCommand = "npm ci && npx vite build";
    outDir = "dist";
    domain = "bruhxd.com";
    interval = "5min";
  };

  services.caddy = {
    enable = true;
    globalConfig = ''
      servers {
        timeouts {
          read_body 120s
        }
      }
    '';
    virtualHosts = {
      # === ACTIVE SITES ===

      # bruhxd.com: services.staticSites.bruhxd above.

      # Ene agent runtime dashboard: Tailscale Serve on MagicDNS only (private agents layer).
      # Private *.comfy.sh services proxied to Rook — basic auth via auth.conf
      "rook.comfy.sh" = {
        extraConfig = ''
          import /etc/caddy/auth.conf
          reverse_proxy {$ROOK_TAILSCALE_IP:127.0.0.1}:9119
        '';
      };

      # === PLANNED BUT NOT YET LIVE ===
      # Uncomment as DNS records are added and content is ready

      # itsnicholai.fyi — served via GitHub Pages (n3k0lai.github.io)
      # DNS CNAME points to n3k0lai.github.io, GitHub handles TLS

      "comfy.sh" = {
        extraConfig = ''
          # Matrix delegation: @user:comfy.sh lives on matrix.comfy.sh
          # (modules/servers/matrix.nix). Federation is off, but the server
          # file is harmless and saves a step if it is ever turned on.
          handle /.well-known/matrix/* {
            header Content-Type application/json
            header Access-Control-Allow-Origin *
            respond /.well-known/matrix/client `{"m.homeserver":{"base_url":"https://matrix.comfy.sh"}}`
            respond /.well-known/matrix/server `{"m.server":"matrix.comfy.sh:443"}`
            respond 404
          }
          root * ${comfysh}
          file_server
        '';
      };

      # "nicho.yoga" = {
      #   extraConfig = ''
      #     root * ${yoga}
      #     file_server
      #   '';
      # };

      # 7TV emote proxy — serves n3k0lai's emote collection
      "emotes.comfy.sh" = {
        extraConfig = ''
          reverse_proxy localhost:9100
        '';
      };

      # "api.itsnicholai.fyi" = {
      #   extraConfig = ''
      #     reverse_proxy localhost:3000
      #   '';
      # };
    };
  };

  # Open ports
  networking.firewall.allowedTCPPorts = [ 80 443 ];
}
