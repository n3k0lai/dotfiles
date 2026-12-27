# modules/services/intern-loops.nix
# Durable replacements for the two intern control loops that used to live in
# tmux sessions on the ephemeral shared Grok Bot box:
#
#   intern-monitor --ds-host rook --loop 900
#   intern-ds-feed
#
# Both are modelled as oneshot systemd services driven by 15-minute timers, so
# they survive box updates/rebuilds and restart after a reboot (timers are
# `Persistent = true`). The `--loop` flag is deliberately not passed: the
# timer owns the cadence and a hung run is visible in `systemctl --failed`.
#
# Status / vault policy
#   intern-monitor is intentionally a local-only producer. It writes status
#   under `statusDir` and the Armada JSON at `armadaJson` (both default under
#   `/var/lib/intern-loops`), runs as the unprivileged `intern-loops` user with
#   ProtectHome/ProtectSystem, gets no vault checkout, and has its git/vault
#   environment cleared by the wrapper. Therefore a 15-minute tick never
#   commits `Interns/status.md` to `n3k0lai/vault` `main`. If a vault-visible
#   copy is wanted later, publish it from the local JSON only when its content
#   changes and target a non-main status branch; never push from this timer.
#
# The loop binaries themselves are deployed by Ene outside this repo (the
# runner code under /var/lib/intern-ds/code/interns intentionally omits the
# monitor). Copy them to `/var/lib/intern-loops/bin/` on the durable host or
# point `monitorPath`/`feedPath` (or the package options) at their real paths.
#
# Secrets
#   No tokens live in the Nix store. Put GitHub tokens / other credentials in
#   a root-readable runtime environment file (for example `/etc/intern-loops/env`) and point
#   `environmentFile` / `feedEnvironmentFile` / `monitorEnvironmentFile` at
#   that file; systemd loads it as an EnvironmentFile.
#
# Cutover from the shared box tmux loops
#   1. On rook (or ene), install the loop binaries under
#      `/var/lib/intern-loops/bin/` (or set monitorPath/feedPath), and create
#      the runtime environment file holding its credentials.
#   2. Enable the module in hosts/rook.nix or hosts/ene.nix:
#        services.internLoops = {
#          enable = true;
#          dsHost = "rook";
#          environmentFile = "/etc/intern-loops/env";
#          # On rook, if the feeder writes the backlog directly:
#          # dsSpoolDir = "/var/lib/intern-ds/spool";
#          # supplementaryGroups = [ "intern-ds" ];
#        };
#      and rebuild that host.
#   3. Confirm the timers are active and run each service once by hand:
#        systemctl list-timers 'intern-*'
#        sudo systemctl start intern-monitor.service intern-ds-feed.service
#        journalctl -u intern-monitor -u intern-ds-feed -n 100 --no-pager
#        ls -l /var/lib/intern-loops/armada.json
#      Check `systemctl status` shows successful oneshot runs.
#   4. Stop the old loops on the Grok Bot box so they do not double-feed or
#      double-poll: `tmux ls`, attach/kill the intern-monitor and intern-ds-feed
#      sessions (or Ctrl-C them), and remove them from any box startup snippet.
#      Confirm they stay gone (`tmux ls`, `pgrep -af 'intern-(monitor|ds-feed)'`).
#   5. Confirm n3k0lai/vault `main` stops receiving automated status commits.
#
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.services.internLoops;

  monitorBin =
    if cfg.monitorPackage != null
    then "${cfg.monitorPackage}/bin/intern-monitor"
    else cfg.monitorPath;

  feedBin =
    if cfg.feedPackage != null
    then "${cfg.feedPackage}/bin/intern-ds-feed"
    else cfg.feedPath;

  monitorStateDir = "${cfg.stateDir}/monitor";
  feedStateDir = "${cfg.stateDir}/feed";
  monitorWritablePaths = unique [
    cfg.stateDir
    cfg.statusDir
    (dirOf cfg.armadaJson)
    monitorStateDir
  ];
  feedWritablePaths = unique (
    [ cfg.stateDir feedStateDir ]
    ++ optional (cfg.dsSpoolDir != null) cfg.dsSpoolDir
  );

  # PATH for the external scripts (their shebangs and API clients).
  runtimePath = with pkgs; [
    bash
    coreutils
    python3
    git
    openssh
    curl
    jq
  ];

  # Wrapper keeps the monitor one-shot and local-only. It also refuses to
  # inherit an ambient vault checkout/git environment from the service manager.
  monitorRun = pkgs.writeShellApplication {
    name = "intern-monitor-run";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      set -euo pipefail
      umask 0077

      export HOME=${escapeShellArg cfg.stateDir}
      export XDG_STATE_HOME=${escapeShellArg "${cfg.stateDir}/state"}
      export INTERN_MONITOR_STATE_DIR=${escapeShellArg monitorStateDir}
      export INTERN_MONITOR_STATUS_DIR=${escapeShellArg cfg.statusDir}
      export INTERN_MONITOR_ARMADA_JSON=${escapeShellArg cfg.armadaJson}
      export INTERN_MONITOR_DS_HOST=${escapeShellArg cfg.dsHost}
      export INTERN_MONITOR_VAULT_PUSH=0
      export INTERN_MONITOR_GIT_COMMIT=0
      export GIT_TERMINAL_PROMPT=0
      export GIT_CEILING_DIRECTORIES=${escapeShellArg cfg.stateDir}
      unset GIT_DIR GIT_WORK_TREE VAULT_DIR || true

      mkdir -p ${escapeShellArg monitorStateDir} ${escapeShellArg cfg.statusDir} ${escapeShellArg (dirOf cfg.armadaJson)}
      cd ${escapeShellArg monitorStateDir}
      exec ${escapeShellArgs ([ monitorBin "--ds-host" cfg.dsHost ] ++ cfg.monitorArgs)}
    '';
  };

  feedRun = pkgs.writeShellApplication {
    name = "intern-ds-feed-run";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      set -euo pipefail
      umask 0077

      export HOME=${escapeShellArg cfg.stateDir}
      export XDG_STATE_HOME=${escapeShellArg "${cfg.stateDir}/state"}
      export INTERN_STATE_DIR=${escapeShellArg cfg.stateDir}
      export INTERN_DS_FEED_STATE_DIR=${escapeShellArg feedStateDir}
      export INTERN_FEED_STATE_DIR=${escapeShellArg feedStateDir}
      export GIT_TERMINAL_PROMPT=0
      ${optionalString (cfg.dsSpoolDir != null) ''
      export INTERN_DS_SPOOL_DIR=${escapeShellArg cfg.dsSpoolDir}
      ''}

      mkdir -p ${escapeShellArg feedStateDir}
      cd ${escapeShellArg feedStateDir}
      exec ${escapeShellArgs ([ feedBin ] ++ cfg.feedArgs)}
    '';
  };

  envFilesFor = extra:
    optionals (cfg.environmentFile != null) [ cfg.environmentFile ]
    ++ optionals (extra != null) [ extra ];
in
{
  options.services.internLoops = {
    enable = mkEnableOption "durable intern-monitor and intern-ds-feed systemd timers";

    user = mkOption {
      type = types.str;
      default = "intern-loops";
      description = "Unprivileged system user that runs both loop services.";
    };

    group = mkOption {
      type = types.str;
      default = "intern-loops";
      description = "Primary group for the intern-loops user.";
    };

    supplementaryGroups = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Extra groups for the loop user. On rook set [ "intern-ds" ] when the
        feeder writes /var/lib/intern-ds/spool/backlog.toml directly.
      '';
    };

    stateDir = mkOption {
      type = types.str;
      default = "/var/lib/intern-loops";
      description = "State root for both loops (monitor/, feed/, status, Armada JSON).";
    };

    statusDir = mkOption {
      type = types.str;
      default = "${cfg.stateDir}/status";
      defaultText = literalExpression ''"''${stateDir}/status"'';
      description = "Local directory where intern-monitor writes human-readable status snapshots.";
    };

    armadaJson = mkOption {
      type = types.str;
      default = "${cfg.stateDir}/armada.json";
      defaultText = literalExpression ''"''${stateDir}/armada.json"'';
      description = "Local Armada JSON status file written by intern-monitor. Kept out of vault main.";
    };

    dsHost = mkOption {
      type = types.str;
      default = "rook";
      description = "DeepSeek runner host passed to intern-monitor as --ds-host.";
    };

    monitorPath = mkOption {
      type = types.str;
      default = "${cfg.stateDir}/bin/intern-monitor";
      description = "Executable used as intern-monitor when monitorPackage is null.";
    };

    feedPath = mkOption {
      type = types.str;
      default = "${cfg.stateDir}/bin/intern-ds-feed";
      description = "Executable used as intern-ds-feed when feedPackage is null.";
    };

    monitorPackage = mkOption {
      type = types.nullOr types.package;
      default = null;
      description = "Optional package providing bin/intern-monitor (overrides monitorPath).";
    };

    feedPackage = mkOption {
      type = types.nullOr types.package;
      default = null;
      description = "Optional package providing bin/intern-ds-feed (overrides feedPath).";
    };

    monitorArgs = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Extra arguments appended after `--ds-host`. Do not pass `--loop`: the
        systemd timer supplies the 15-minute cadence and one run must exit.
      '';
    };

    feedArgs = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Extra arguments passed to intern-ds-feed.";
    };

    dsSpoolDir = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        Optional DeepSeek spool directory exposed to intern-ds-feed as
        INTERN_DS_SPOOL_DIR and made writable for the feeder. On rook this is
        typically "/var/lib/intern-ds/spool" (also add "intern-ds" to
        supplementaryGroups). Leave null to keep the feeder sandboxed to its
        own state directory.
      '';
    };

    monitorSchedule = mkOption {
      type = types.str;
      default = "*:0/15";
      description = "systemd OnCalendar for intern-monitor (default every 15 minutes).";
    };

    feedSchedule = mkOption {
      type = types.str;
      default = "*:0/15";
      description = "systemd OnCalendar for intern-ds-feed (default every 15 minutes).";
    };

    environmentFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        Optional EnvironmentFile loaded by both services. Point at a root-readable runtime environment file such as `/etc/intern-loops/env`; never
        put secret values in the Nix store.
      '';
    };

    monitorEnvironmentFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        Optional extra EnvironmentFile for intern-monitor only (runtime environment file path).
        Use this instead of the shared file when the monitor only needs a
        read-only token.
      '';
    };

    feedEnvironmentFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        Optional extra EnvironmentFile for intern-ds-feed only (runtime environment file path).
        Intended for the GitHub token that polls `intern:ready` issues.
      '';
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = !(any (a: a == "--loop" || hasPrefix "--loop=" a) cfg.monitorArgs);
        message = "services.internLoops.monitorArgs must not pass --loop; the systemd timer owns the cadence.";
      }
      {
        assertion = hasPrefix "/" monitorBin;
        message = "services.internLoops: intern-monitor executable must be an absolute path.";
      }
      {
        assertion = hasPrefix "/" feedBin;
        message = "services.internLoops: intern-ds-feed executable must be an absolute path.";
      }
      {
        assertion = hasPrefix "/" cfg.stateDir && hasPrefix "/" cfg.statusDir && hasPrefix "/" cfg.armadaJson;
        message = "services.internLoops: stateDir, statusDir and armadaJson must be absolute paths.";
      }
      {
        assertion = cfg.dsSpoolDir == null || hasPrefix "/" cfg.dsSpoolDir;
        message = "services.internLoops.dsSpoolDir must be null or an absolute path.";
      }
    ];

    users.users.${cfg.user} = {
      isSystemUser = true;
      group = cfg.group;
      home = cfg.stateDir;
      createHome = false;
      description = "Intern control loops (intern-monitor + intern-ds-feed)";
      extraGroups = cfg.supplementaryGroups;
    };
    users.groups.${cfg.group} = { };

    systemd.tmpfiles.rules = map
      (d: "d ${d} 0750 ${cfg.user} ${cfg.group} -")
      (unique [
        cfg.stateDir
        "${cfg.stateDir}/state"
        monitorStateDir
        feedStateDir
        cfg.statusDir
        (dirOf cfg.armadaJson)
      ]);

    systemd.services.intern-monitor = {
      description = "Poll Rook intern status into local state/Armada JSON (no vault main push)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = runtimePath;
      environment = {
        HOME = cfg.stateDir;
        PYTHONDONTWRITEBYTECODE = "1";
        GIT_TERMINAL_PROMPT = "0";
      };
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        Group = cfg.group;
        UMask = "0077";
        WorkingDirectory = monitorStateDir;
        ExecStart = "${monitorRun}/bin/intern-monitor-run";
        TimeoutStartSec = "10min";
        Nice = 10;
        IOSchedulingClass = "idle";

        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = monitorWritablePaths;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK" ];
        SystemCallArchitectures = "native";
        CapabilityBoundingSet = "";
        MemoryMax = "512M";
      } // optionalAttrs ((envFilesFor cfg.monitorEnvironmentFile) != [ ]) {
        EnvironmentFile = envFilesFor cfg.monitorEnvironmentFile;
      };
    };

    systemd.timers.intern-monitor = {
      description = "Run intern-monitor (${cfg.monitorSchedule})";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.monitorSchedule;
        Persistent = true;
        RandomizedDelaySec = "30s";
      };
    };

    systemd.services.intern-ds-feed = {
      description = "Poll intern:ready issues and feed the DeepSeek intern backlog";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = runtimePath;
      environment = {
        HOME = cfg.stateDir;
        PYTHONDONTWRITEBYTECODE = "1";
        GIT_TERMINAL_PROMPT = "0";
      };
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        Group = cfg.group;
        UMask = "0077";
        WorkingDirectory = feedStateDir;
        ExecStart = "${feedRun}/bin/intern-ds-feed-run";
        TimeoutStartSec = "10min";
        Nice = 10;
        IOSchedulingClass = "idle";

        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = map (p: if p == cfg.dsSpoolDir then "-${p}" else p) feedWritablePaths;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK" ];
        SystemCallArchitectures = "native";
        CapabilityBoundingSet = "";
        MemoryMax = "512M";
      } // optionalAttrs ((envFilesFor cfg.feedEnvironmentFile) != [ ]) {
        EnvironmentFile = envFilesFor cfg.feedEnvironmentFile;
      };
    };

    systemd.timers.intern-ds-feed = {
      description = "Run intern-ds-feed (${cfg.feedSchedule})";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.feedSchedule;
        Persistent = true;
        RandomizedDelaySec = "30s";
      };
    };
  };
}
