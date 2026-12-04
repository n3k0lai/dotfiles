# modules/servers/artemis-law.nix
# Durable home for Artemis's legal-code archive and the guns MCP code/index,
# on rook (large storage, higher security bar) instead of kiss.nix.
#
# Layout (default dataDir = /var/lib/artemis, on rook's NVMe: ext4, real POSIX
# perms; Svalbard is NTFS so it only holds the nightly offload):
#   law/      corpus: VA, federal, DC, MD, federal-contracting texts + PDFs
#   legal/    triage notes (README, mil-contracting, ITAR gate)
#   manuals/  bulk PDFs that never go in git or Obsidian Sync (NFA handbook, ...)
#   mcp/      guns MCP code checkout, .venv and data/*.db (indexes are rebuildable)
#   inbox/    drop folder for fetched/uploaded files before they are filed
# Access: group artemis-law (setgid, 2770). Add agent accounts via extraGroups.
# Nothing here is China-hosted and nothing is mirrored to GitHub; markdown copies
# stay in the vault (n3k0lai/vault, Projects/artemis/...) as before.
{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.modules.servers.artemis-law;
in
{
  options.modules.servers.artemis-law = {
    enable = mkEnableOption "Artemis legal-code archive storage (rook)";

    dataDir = mkOption {
      type = types.path;
      default = "/var/lib/artemis";
      description = "Root of the archive. Keep it off kiss.nix and off Svalbard (NTFS, no POSIX perms).";
    };

    owner = mkOption {
      type = types.str;
      default = "nicho";
      description = "Owning user of the archive tree.";
    };

    offloadDir = mkOption {
      type = types.nullOr types.str;
      default = "/mnt/svalbard/backups/artemis";
      description = "Nightly tar.zst of law/, legal/ and manuals/ is copied here when Svalbard is mounted. null = no offload.";
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      users.groups.artemis-law = { };

      systemd.tmpfiles.rules = map (d: "d ${cfg.dataDir}${d} 2770 ${cfg.owner} artemis-law -")
        [ "" "/law" "/legal" "/manuals" "/mcp" "/inbox" ];
    }

    (mkIf (cfg.offloadDir != null) {
      systemd.services.artemis-law-offload = {
        description = "Archive Artemis law/legal/manuals to Svalbard";
        serviceConfig = { Type = "oneshot"; Nice = 19; IOSchedulingClass = "idle"; };
        path = [ pkgs.util-linux pkgs.coreutils pkgs.gnutar pkgs.zstd ];
        script = ''
          set -euo pipefail
          mnt=${escapeShellArg config.hardware.svalbard.mountPoint}
          if ! mountpoint -q "$mnt"; then echo "Svalbard not mounted, skipping"; exit 0; fi
          dest=${escapeShellArg cfg.offloadDir}
          mkdir -p "$dest"
          out="$dest/artemis-$(date +%Y%m%d).tar.zst"
          tar --zstd -C ${escapeShellArg cfg.dataDir} -cf "$out.tmp" law legal manuals
          mv "$out.tmp" "$out"
          # keep 14 on Svalbard
          ls -1t "$dest"/artemis-*.tar.zst | tail -n +15 | xargs -r rm -f
        '';
      };
      systemd.timers.artemis-law-offload = {
        wantedBy = [ "timers.target" ];
        timerConfig = { OnCalendar = "*-*-* 04:50:00"; Persistent = true; };
      };
    })
  ]);
}
