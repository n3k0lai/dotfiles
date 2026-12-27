# Watch the Grok Bot Desktop changelog and wake Grok Bot via webhook only when
# a new release version appears.
#
# The webhook URL (GROKBOT_RELEASE_WEBHOOK_URL) and optional secret
# (GROKBOT_RELEASE_WEBHOOK_SECRET) are read from a runtime EnvironmentFile so
# they never enter the Nix store. The environment file may be provisioned out
# of band; missing files are tolerated by systemd.
#
#   systemctl list-timers grokbot-release-watch.timer
#   journalctl -u grokbot-release-watch.service -n 50
#   grokbot-release-watch --dry-run --from-file /tmp/changelog.html
{ config, pkgs, lib, ... }:

with lib;

let
  cfg = config.services.grokbotReleaseWatch;

  python = pkgs.python3;

  wrapper = pkgs.writeShellScriptBin "grokbot-release-watch" ''
    export PATH="${python}/bin:$PATH"
    exec ${python}/bin/python3 ${./grokbot-release-watch/grokbot-release-watch.py} "$@"
  '';
in {
  options.services.grokbotReleaseWatch = {
    enable = mkEnableOption "Grok Bot Desktop changelog release watcher";

    interval = mkOption {
      type = types.str;
      default = "15m";
      description = "How often the changelog timer runs.";
    };

    stateDir = mkOption {
      type = types.str;
      default = "/var/lib/grokbot-release-watch";
      description = "Directory holding last-version.";
    };

    environmentFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        Runtime environment file containing GROKBOT_RELEASE_WEBHOOK_URL and
        optional GROKBOT_RELEASE_WEBHOOK_SECRET. Kept outside the Nix store.
      '';
    };

    changelogScript = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        Optional path to an external changelog-version.py. When set and
        present at runtime, it is tried before the built-in network fetch.
      '';
    };

    user = mkOption {
      type = types.str;
      default = "root";
      description = "User that runs the watch service.";
    };

    group = mkOption {
      type = types.str;
      default = "root";
      description = "Group that runs the watch service.";
    };
  };

  config = mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir} 0750 ${cfg.user} ${cfg.group} - -"
    ];

    systemd.services.grokbot-release-watch = {
      description = "Check Grok Bot Desktop changelog and notify on new release";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      environment = {
        STATE_DIR = cfg.stateDir;
      } // optionalAttrs (cfg.changelogScript != null) {
        GROKBOT_CHANGELOG_VERSION_SCRIPT = cfg.changelogScript;
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${wrapper}/bin/grokbot-release-watch";
        User = cfg.user;
        Group = cfg.group;
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ReadWritePaths = [ cfg.stateDir ];
      } // optionalAttrs (cfg.environmentFile != null) {
        EnvironmentFile = [ "-${cfg.environmentFile}" ];
      };
    };

    systemd.timers.grokbot-release-watch = {
      description = "Poll Grok Bot Desktop changelog every ${cfg.interval}";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = cfg.interval;
        RandomizedDelaySec = "60s";
        AccuracySec = "1min";
      };
    };
  };
}
