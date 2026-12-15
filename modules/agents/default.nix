# modules/agents/default.nix
#
# Agents gateway: one unprivileged login account per server ("agents") that
# every agent client uses to reach this machine, whatever program drives it.
# It replaces the old per-client accounts. Each server picks a security tier:
#
#   edge  internet-facing host. Clients get restricted SSH (no forwarding
#         except declared jump targets), sudo only for systemctl verbs on
#         named units, no agenix secret owned by the account, and none of
#         the home-only groups.
#   home  trusted home server. Unrestricted SSH for declared clients, any
#         explicit sudo command (never ALL, never wildcards), may own
#         secrets and join data groups (mail, archives, intern feed).
#
# Client names, keys and any program-specific runtime live in the private
# flake input (agents/ in dotfiles-private), imported per host from flake.nix.
# Docs: docs/agents.md.
{ config, lib, ... }:

with lib;

let
  cfg = config.modules.agents;
  isEdge = cfg.tier == "edge";

  keyOptions = client:
    if isEdge then
      concatStringsSep "," ([ "restrict" "pty" ]
        ++ optionals (client.jumpTargets != [ ])
          ([ "port-forwarding" ] ++ map (t: "permitopen=\"${t}\"") client.jumpTargets))
    else
      "";

  withOptions = client: key:
    let o = keyOptions client; in if o == "" then key else "${o} ${key}";

  clientKeys = concatLists (mapAttrsToList
    (_: client: map (withOptions client) client.authorizedKeys)
    cfg.gateway.clients);

  ownedSecrets = attrNames (filterAttrs (_: s: (s.owner or "root") == cfg.user)
    (config.age.secrets or { }));

  # Edge sudo must be exactly: systemctl <verb> <unit>.service
  edgeSudoOk = c: builtins.match
    "/run/current-system/sw/bin/systemctl (status|start|stop|restart|reload) [A-Za-z0-9@_.-]+[.]service" c != null;
  wildcard = c: hasInfix "*" c || c == "ALL";
in
{
  options.modules.agents = {
    enable = mkEnableOption "the agents gateway account";

    tier = mkOption {
      type = types.enum [ "edge" "home" ];
      description = "Security tier of this server. See the header of this file and docs/agents.md.";
    };

    user = mkOption {
      type = types.str;
      default = "agents";
      description = "Login account shared by all agent clients on this host.";
    };

    home = mkOption {
      type = types.str;
      default = "/var/lib/agents";
      description = "Home of the agents account. The stack checkouts live under it.";
    };

    stack = mkOption {
      type = types.attrsOf (types.submodule {
        options.path = mkOption {
          type = types.str;
          description = "Directory name under home.";
        };
      });
      default = {
        soul.path = "soul";
        dotfiles.path = "dotfiles";
        vault.path = "vault";
      };
      description = ''
        Working copies the account carries (soul, dotfiles, vault). Activation
        only creates the empty setgid directories; the account clones and
        syncs them itself, so activation never needs a credential.
      '';
    };

    gateway.clients = mkOption {
      default = { };
      description = "Agent clients allowed to log in, keyed by a neutral name.";
      type = types.attrsOf (types.submodule {
        options = {
          authorizedKeys = mkOption {
            type = types.listOf types.str;
            description = "SSH public keys for this client.";
          };
          jumpTargets = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "rook:22" ];
            description = "Edge only: host:port pairs this client may use the host as a jump to (permitopen).";
          };
        };
      });
    };

    access = {
      extraGroups = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Supplementary groups (never wheel).";
      };
      sudoCommands = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Exact commands (absolute path and args) runnable with passwordless sudo.";
      };
    };

    runtime = {
      user = mkOption {
        type = types.str;
        default = cfg.user;
        defaultText = literalExpression "config.modules.agents.user";
        description = ''
          Account an always-on agent runtime runs as, when the private input
          enables one. Public modules reference this instead of naming it.
        '';
      };
      stateDir = mkOption {
        type = types.str;
        default = cfg.home;
        defaultText = literalExpression "config.modules.agents.home";
        description = "State directory of that runtime (same caveat as runtime.user).";
      };
      dataDir = mkOption {
        type = types.str;
        default = cfg.runtime.stateDir;
        defaultText = literalExpression "config.modules.agents.runtime.stateDir";
        description = "Data directory inside stateDir where the runtime keeps working files (VPN profiles, workspace).";
      };
    };

    policy.edgeForbiddenGroups = mkOption {
      type = types.listOf types.str;
      default = [ "wheel" "artemis-law" "intern-ds" "caddy" ];
      description = "Groups the agents account may never join on an edge host.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = !(elem "wheel" cfg.access.extraGroups);
        message = "modules.agents: the ${cfg.user} account must not be in wheel.";
      }
      {
        assertion = !(any wildcard cfg.access.sudoCommands);
        message = "modules.agents: sudoCommands must be exact commands (no ALL, no wildcards).";
      }
      {
        assertion = !isEdge || intersectLists cfg.policy.edgeForbiddenGroups cfg.access.extraGroups == [ ];
        message = "modules.agents: edge tier may not join ${concatStringsSep ", " cfg.policy.edgeForbiddenGroups}.";
      }
      {
        assertion = !isEdge || all edgeSudoOk cfg.access.sudoCommands;
        message = "modules.agents: edge tier sudo is limited to systemctl status/start/stop/restart/reload of a named unit.";
      }
      {
        assertion = !isEdge || ownedSecrets == [ ];
        message = "modules.agents: edge tier account may not own agenix secrets (owns: ${concatStringsSep ", " ownedSecrets}).";
      }
    ];

    users.groups.${cfg.user} = { };

    users.users.${cfg.user} = {
      isNormalUser = true;
      description = "Agents gateway (${cfg.tier} tier)";
      group = cfg.user;
      home = cfg.home;
      createHome = true;
      # 0750: sshd StrictModes rejects keys when the home is group/other writable.
      homeMode = "750";
      hashedPassword = "!";
      extraGroups = cfg.access.extraGroups;
      openssh.authorizedKeys.keys = clientKeys;
    };

    systemd.tmpfiles.rules = mapAttrsToList
      (_: s: "d ${cfg.home}/${s.path} 2770 ${cfg.user} ${cfg.user} -")
      cfg.stack;

    security.sudo.extraRules = optional (cfg.access.sudoCommands != [ ]) {
      users = [ cfg.user ];
      commands = map (command: { inherit command; options = [ "NOPASSWD" ]; }) cfg.access.sudoCommands;
    };
  };
}
