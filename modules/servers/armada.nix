# Armada bay on ene: the Armada static site + tailnet heartbeat collector
# backend (:8798) and the game-idea Blood+Wasm static host (:8799).
#
# Both listeners bind the tailnet address only, and the firewall opens their
# ports on tailscale0 only. Nothing new is opened on the public interface.
#
# Enable from hosts/ene.nix (not done by this module):
#   imports: ../modules/servers/armada.nix
#   services.armada.enable = true;
#
# Heartbeat bearer token: a file, never an inline value. Point
# services.armada.tokenFile at an agenix secret (config.age.secrets.<name>.path)
# or keep a 0600 file owned by the service user at the default path
# /home/grokbot-ene/armada-bay/heartbeat.token. The unit passes only the path
# in ARMADA_HEARTBEAT_TOKEN_FILE.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.armada;

  # Prefer the heartbeat collector once it is deployed into collectorDir
  # (armada-collector binary, collector.py, or server.py). Until then, keep
  # serving the bay with the existing request_server.py so enabling this
  # module does not take the live site down.
  armadaStart = pkgs.writeShellScript "armada-bay-start" ''
    set -eu

    case "$ARMADA_BIND_ADDRESS" in
      0.0.0.0|::|"")
        echo "armada-bay: refusing to bind all interfaces ($ARMADA_BIND_ADDRESS); use the tailnet address" >&2
        exit 1
        ;;
    esac

    for candidate in \
      "$ARMADA_COLLECTOR_DIR/armada-collector" \
      "$ARMADA_COLLECTOR_DIR/collector" \
      "$ARMADA_COLLECTOR_DIR/collector.py" \
      "$ARMADA_COLLECTOR_DIR/server.py"
    do
      if [ -f "$candidate" ]; then
        if [ ! -r "$ARMADA_HEARTBEAT_TOKEN_FILE" ]; then
          echo "armada-bay: heartbeat collector found but token file is not readable: $ARMADA_HEARTBEAT_TOKEN_FILE" >&2
          exit 1
        fi
        echo "armada-bay: starting heartbeat collector $candidate on $ARMADA_BIND_ADDRESS:$ARMADA_PORT"
        case "$candidate" in
          *.py) exec ${pkgs.python3}/bin/python3 "$candidate" ;;
          *) exec "$candidate" ;;
        esac
      fi
    done

    if [ ! -f "$ARMADA_REQUEST_SERVER" ]; then
      echo "armada-bay: no collector in $ARMADA_COLLECTOR_DIR and no request server at $ARMADA_REQUEST_SERVER" >&2
      exit 1
    fi

    echo "armada-bay: collector not deployed yet; serving with $ARMADA_REQUEST_SERVER on $ARMADA_BIND_ADDRESS:$ARMADA_PORT"
    exec ${pkgs.python3}/bin/python3 "$ARMADA_REQUEST_SERVER" \
      --bind "$ARMADA_BIND_ADDRESS" \
      --port "$ARMADA_PORT" \
      --dir "$ARMADA_SITE_DIR" \
      --inbox "$ARMADA_INBOX" \
      --private-dir "$ARMADA_PRIVATE_DIR" \
      --tailnet-only
  '';

  # Declarative static host for the game-idea Blood+Wasm build.
  # Mirrors game-idea-bay/server.py: application/wasm plus no-store.
  gameIdeaServer = pkgs.writeText "game-idea-bay-server.py" ''
    import functools
    import http.server
    import os

    bind = os.environ["GAME_IDEA_BIND_ADDRESS"]
    port = int(os.environ["GAME_IDEA_PORT"])
    site = os.environ["GAME_IDEA_SITE_DIR"]

    if bind in ("0.0.0.0", "::", ""):
        raise SystemExit("game-idea-bay: refusing to bind all interfaces; use the tailnet address")


    class Handler(http.server.SimpleHTTPRequestHandler):
        extensions_map = {
            **http.server.SimpleHTTPRequestHandler.extensions_map,
            ".wasm": "application/wasm",
            ".js": "text/javascript",
            ".css": "text/css",
            ".html": "text/html",
        }

        def end_headers(self):
            self.send_header("Cache-Control", "no-store")
            super().end_headers()


    server = http.server.ThreadingHTTPServer(
        (bind, port),
        functools.partial(Handler, directory=site),
    )
    print(f"serving {site} on http://{bind}:{port}/", flush=True)
    server.serve_forever()
  '';

  hardening = {
    NoNewPrivileges = true;
    PrivateTmp = true;
    ProtectSystem = "strict";
    # Site, collector, and token live under /home/grokbot-ene.
    ProtectHome = false;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectControlGroups = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
  };
in
{
  options.services.armada = {
    enable = lib.mkEnableOption "Armada bay and game-idea static host on the tailnet";

    user = lib.mkOption {
      type = lib.types.str;
      default = "grokbot-ene";
      description = "User that runs both bay services.";
    };

    group = lib.mkOption {
      type = lib.types.str;
      default = "users";
      description = "Group that runs both bay services.";
    };

    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = "100.111.1.42";
      description = "Tailnet address both services bind. Never 0.0.0.0.";
    };

    armadaPort = lib.mkOption {
      type = lib.types.port;
      default = 8798;
      description = "Armada site and heartbeat collector port (tailscale0 only).";
    };

    gameIdeaPort = lib.mkOption {
      type = lib.types.port;
      default = 8799;
      description = "game-idea Blood+Wasm static host port (tailscale0 only).";
    };

    siteDir = lib.mkOption {
      type = lib.types.str;
      default = "/home/grokbot-ene/armada-bay/site";
      description = "Built Armada site directory.";
    };

    collectorDir = lib.mkOption {
      type = lib.types.str;
      default = "/home/grokbot-ene/armada-bay/collector";
      description = "Directory holding the heartbeat collector, once deployed.";
    };

    tokenFile = lib.mkOption {
      type = lib.types.str;
      default = "/home/grokbot-ene/armada-bay/heartbeat.token";
      description = ''
        Path to the heartbeat bearer token file (agenix path or a 0600 host file).
        Only the path is passed to the service; the token value is never stored in Nix.
      '';
    };

    gameIdeaDir = lib.mkOption {
      type = lib.types.str;
      default = "/home/grokbot-ene/game-idea-bay";
      description = "game-idea bay directory. The served site is <gameIdeaDir>/site.";
    };

    requestServer = lib.mkOption {
      type = lib.types.str;
      default = "/home/grokbot-ene/armada-bay/request_server.py";
      description = "Existing Armada bay server, used until the heartbeat collector is deployed.";
    };

    inbox = lib.mkOption {
      type = lib.types.str;
      default = "/home/grokbot-ene/armada-bay/requests/inbox.jsonl";
      description = "Request inbox written by the existing bay server (outside the site).";
    };

    privateDir = lib.mkOption {
      type = lib.types.str;
      default = "/home/grokbot-ene/armada-bay/private";
      description = "Private-scope files served by the existing bay server.";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Open armadaPort and gameIdeaPort on tailscale0 only.";
    };
  };

  config = lib.mkIf cfg.enable {
    networking.firewall.interfaces."tailscale0".allowedTCPPorts = lib.mkIf cfg.openFirewall [
      cfg.armadaPort
      cfg.gameIdeaPort
    ];

    systemd.services.armada-bay = {
      description = "Armada bay site and tailnet heartbeat collector";
      after = [ "network-online.target" "tailscaled.service" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      environment = {
        ARMADA_BIND_ADDRESS = cfg.bindAddress;
        ARMADA_PORT = toString cfg.armadaPort;
        ARMADA_SITE_DIR = cfg.siteDir;
        ARMADA_COLLECTOR_DIR = cfg.collectorDir;
        ARMADA_HEARTBEAT_TOKEN_FILE = cfg.tokenFile;
        ARMADA_REQUEST_SERVER = cfg.requestServer;
        ARMADA_INBOX = cfg.inbox;
        ARMADA_PRIVATE_DIR = cfg.privateDir;
      };
      serviceConfig = hardening // {
        Type = "simple";
        ExecStart = "${armadaStart}";
        Restart = "on-failure";
        RestartSec = 5;
        User = cfg.user;
        Group = cfg.group;
        # The legacy server appends to the request inbox.
        ReadWritePaths = [ (dirOf cfg.inbox) ];
      };
    };

    systemd.services.game-idea-bay = {
      description = "game-idea Blood+Wasm static host (tailnet)";
      after = [ "network-online.target" "tailscaled.service" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      environment = {
        GAME_IDEA_BIND_ADDRESS = cfg.bindAddress;
        GAME_IDEA_PORT = toString cfg.gameIdeaPort;
        GAME_IDEA_SITE_DIR = "${cfg.gameIdeaDir}/site";
      };
      serviceConfig = hardening // {
        Type = "simple";
        ExecStart = "${pkgs.python3}/bin/python3 ${gameIdeaServer}";
        Restart = "on-failure";
        RestartSec = 5;
        User = cfg.user;
        Group = cfg.group;
      };
    };
  };
}
