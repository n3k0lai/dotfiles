# modules/servers/intern-ds.nix
# DeepSeek ("Chinese") interns on rook.nix, as an isolated unprivileged user.
#
# Hard rules this module enforces (Nicholai, Dec 4 2026):
#   - fun projects only: no access to /var/lib/artemis or any other service data,
#     never in the artemis-law group, no Artemis paths or tools in their clones
#   - never reach, or know of, the work network: the unit may only use the LAN NIC
#     (no tun0 / tailscale0), may not reach private ranges, and the sandbox sees a
#     synthetic /etc and only the nix store paths of its toolchain closure
#   - no secrets except their own DEEPSEEK_API_KEY (agenix, owner intern-ds, 0400);
#     no GitHub credential: Ene prepares each job's clone on her box and Ene alone
#     pushes the resulting branches (they commit to local branches only)
#
# The key is agenix secret deepseek_api_key (/run/agenix/deepseek_api_key, intern-ds 0400).
#
# Layout under dataDir (NVMe, /var/lib/intern-ds):
#   code/interns   runner code, deployed by Ene (no tests, no monitor)
#   .grok/bin/grok harness binary (static), deployed by Ene
#   state/         runner state: deepseek/{scratch,runtime.key,spend.csv}, jobs/, ...
#   spool/         backlog.toml written by Ene's feeder
# Group intern-ds (feed members: rw on state/ spool/ scratch/ code/ so Ene can import history and feed jobs;
# the sandbox never sees any of it) is for
# the agents account (feedGroupMembers), which monitors, feeds and fetches branches over ssh.
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.modules.servers.intern-ds;
  d = cfg.dataDir;

  pyEnv = pkgs.python3.withPackages (ps: with ps; [ pytest lupa pillow cbor2 textual pyyaml ]);

  # Everything an intern job may execute. Nothing outside this closure is mounted
  # into the sandbox (the full /nix/store holds the system config and private flake inputs).
  toolenv = pkgs.buildEnv {
    name = "intern-ds-toolenv";
    paths = [
      pkgs.bashInteractive pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.gawk pkgs.findutils
      pkgs.gnutar pkgs.gzip pkgs.diffutils pkgs.patch pkgs.gnumake pkgs.which pkgs.less
      pkgs.git pkgs.ripgrep pkgs.jq pkgs.zip pkgs.unzip pkgs.sqlite pkgs.shellcheck
      (lib.lowPrio pkgs.luajit) pkgs.lua5_1 pkgs.nodejs pkgs.cacert pkgs.tzdata
      pyEnv
    ];
    pathsToLink = [ "/bin" "/etc/ssl" "/share/zoneinfo" ];
  };
  closure = pkgs.closureInfo { rootPaths = [ toolenv ]; };
  keyFile = config.age.secrets.deepseek_api_key.path;
in
{
  options.modules.servers.intern-ds = {
    enable = mkEnableOption "DeepSeek interns runner as the isolated intern-ds user (rook)";

    user = mkOption { type = types.str; default = "intern-ds"; };

    dataDir = mkOption {
      type = types.path;
      default = "/var/lib/intern-ds";
      description = "Home and state of the interns. Keep on the NVMe, never on Svalbard (NTFS).";
    };

    networkInterface = mkOption {
      type = types.str;
      default = "enp0s31f6";
      description = "The only network interface the runner and its sandboxes may use (the LAN NIC with the default route).";
    };

    sandboxDns = mkOption {
      type = types.listOf types.str;
      default = [ "1.1.1.1" "9.9.9.9" ];
      description = "Public resolvers written into the sandbox's synthetic resolv.conf (private ranges are blocked).";
    };

    autoStart = mkOption {
      type = types.bool;
      default = false;
      description = "Start intern-ds-runner at boot. Off until the cutover from the box runner is done.";
    };

    feedGroupMembers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Accounts added to group intern-ds (read state, feed jobs, fetch branches). Never sudo, never artemis-law.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [{
      assertion = !(elem cfg.user config.users.groups.artemis-law.members or [ ]);
      message = "intern-ds must never be in artemis-law.";
    }];

    users.groups.${cfg.user}.members = cfg.feedGroupMembers;
    users.users.${cfg.user} = {
      isSystemUser = true;
      group = cfg.user;
      home = d;
      createHome = false;
      description = "DeepSeek interns (isolated)";
      shell = "${pkgs.bashInteractive}/bin/bash";
      extraGroups = [ ];
    };

    # Key: decrypted at activation, readable by intern-ds only. The auto-mapped
    # entry (secrets.nix lists rook) is the same name; this sets owner and mode.
    age.secrets.deepseek_api_key = {
      owner = cfg.user;
      group = cfg.user;
      mode = "0400";
    };

    environment.etc."intern-ds/toolenv".source = toolenv;
    environment.etc."intern-ds/store-paths".source = "${closure}/store-paths";

    systemd.tmpfiles.rules = [
      "d ${d}                    2750 ${cfg.user} ${cfg.user} -"
      "d ${d}/.grok              0750 ${cfg.user} ${cfg.user} -"
      "d ${d}/.grok/bin          2770 ${cfg.user} ${cfg.user} -"
      "d ${d}/code               2770 ${cfg.user} ${cfg.user} -"
      "d ${d}/spool              2770 ${cfg.user} ${cfg.user} -"
      "d ${d}/state              2770 ${cfg.user} ${cfg.user} -"
      "d ${d}/state/deepseek     2770 ${cfg.user} ${cfg.user} -"
      "d ${d}/state/jobs         2770 ${cfg.user} ${cfg.user} -"
      "d ${d}/state/deepseek/scratch 2770 ${cfg.user} ${cfg.user} -"
    ];

    systemd.services.intern-ds-runner = {
      description = "DeepSeek interns overnight runner (isolated user, budgeted)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = optional cfg.autoStart "multi-user.target";
      path = [ pyEnv pkgs.tmux pkgs.git pkgs.bubblewrap pkgs.coreutils pkgs.bash pkgs.procps pkgs.util-linux ];
      environment = {
        HOME = d;
        INTERNS_AGENT = "ene";
        INTERNS_OVERNIGHT = "1";
        INTERNS_STATE_DIR = "${d}/state";
        INTERNS_BACKLOG = "${d}/spool/backlog.toml";
        INTERNS_DEEPSEEK_KEY_FILE = keyFile;
        INTERNS_SANDBOX_TOOLENV = "${toolenv}";
        INTERNS_SANDBOX_STORE_PATHS = "${closure}/store-paths";
        INTERNS_SANDBOX_DNS = concatStringsSep "," cfg.sandboxDns;
        INTERNS_SANDBOX_NET = "proxy";
        PYTHONDONTWRITEBYTECODE = "1"; # code/ is deployed by a feed member; stray intern-ds bytecode would block redeploys
      };
      serviceConfig = {
        User = cfg.user;
        Group = cfg.user;
        UMask = "0027";
        WorkingDirectory = "${d}/code/interns";
        ExecStart = "${pyEnv}/bin/python3 -m interns.cli --agent ene ds-overnight --source toml --backlog ${d}/spool/backlog.toml";
        Restart = "always";
        RestartSec = 120;

        # --- isolation ---
        NoNewPrivileges = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ReadWritePaths = [ d ];
        PrivateTmp = true;
        InaccessiblePaths = [
          "-/var/lib/artemis" "-/var/lib/hermes" "-/var/lib/forgejo" "-/var/lib/postgresql"
          "-/var/lib/private" "-/var/lib/tailscale" "-/var/lib/openvpn" "-/var/lib/acme"
          "-/var/backup" "-/mnt" "-/media" "-/srv" "-/etc/openvpn" "-/etc/netaudit"
        ];
        RestrictSUIDSGID = true;
        LockPersonality = true;
        RestrictRealtime = true;
        SystemCallArchitectures = "native";
        # AF_NETLINK: bubblewrap brings up loopback in the sandbox's own network namespace
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK" ];
        # Network: LAN NIC only (no tun0 = work VPN, no tailscale0), and never a private range. The harness itself
        # runs in a loopback-only network namespace and reaches api.deepseek.com only through the runner's
        # allow-list proxy (soul interns/netproxy.py); `lo` and 127/8 stay open because that sandbox loopback
        # (bridge to the proxy) is inside it. The cgroup filters apply in every netns.
        RestrictNetworkInterfaces = [ "lo" cfg.networkInterface ];
        IPAddressAllow = [ "127.0.0.0/8" "::1/128" ];
        IPAddressDeny = [
          "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16" "100.64.0.0/10"
          "169.254.0.0/16" "fc00::/7" "fe80::/10"
        ];
        # keep a runaway job from starving rook's services
        Nice = 10;
        CPUWeight = 20;
        MemoryHigh = "6G";
        MemoryMax = "8G";
        TasksMax = 4096;
      };
    };

    # DeepSeek balance for the monitor (the key never leaves intern-ds).
    systemd.services.intern-ds-balance = {
      description = "Record DeepSeek balance for the intern monitor";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        Group = cfg.user;
        UMask = "0027";
        ExecStart = "${pyEnv}/bin/python3 ${d}/code/interns/bin/ds-balance ${keyFile} ${d}/state/deepseek/balance.json";
        NoNewPrivileges = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ReadWritePaths = [ "${d}/state/deepseek" ];
        PrivateTmp = true;
      };
    };
    systemd.timers.intern-ds-balance = {
      wantedBy = [ "timers.target" ];
      timerConfig = { OnCalendar = "*:0/30"; Persistent = false; };
    };
  };
}
