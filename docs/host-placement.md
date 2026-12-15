# Host placement: what runs where

Rule from Nicholai (2026-12-04). Applies to dotfiles, vault, soul, every bot, and every intern.

| Host | Role | Put here |
|---|---|---|
| **rook.nix** | Physically accessible, always-on, headless server. Can run bigger programs. Large storage (NVMe 226G, Svalbard RAID 3.7T). Less always-on than ene.nix but held to higher security standards. | Durable archives and sensitive data (legal code, vault-state, backups), heavy or long jobs (interns, indexers, builds), Forgejo, Proton Bridge, Home Assistant. |
| **ene.nix** | Edge-network reachable VPS (2 vCPU, 3.8 GB RAM, ~77 GB disk). The most public host and the most reliable. Moderate storage. Major services already on it: the web host, the Minecraft server, the agent runtime, and the API gateway. | The default for API endpoints and any always-on or on-the-go service. Anything that needs to be pinged or reached over a public endpoint goes behind [api.comfy.sh](https://api.comfy.sh) (the API gateway); Nicholai calls it a perfect dumping ground for that kind of work. New work has to fit alongside those four services, so keep it light; it is not a data or compute host. |
| **artemis.nix** | Retired: the server was deleted (2026-12-15) and is not deployed. It may or may not be revived later; its config (`hosts/artemis.nix`) and flake output stay in the repo for that. Do not place anything here. | Nothing while retired. |
| **kiss.nix** | Gaming desktop. For things he has to see right now and client tools that need a UI (the game, Obsidian app, Firefox session, Hyprland). Its CPU and GPU are his, not a compute farm. | The WoW client, Drawer in-game tooling and installs, Obsidian app and its Sync, anything needing a GUI session. |

Test before placing anything: *does it need his screen, the game, or his logged-in apps right now?* If no, it does not go on kiss.nix. Does it need to be reachable from the internet or his phone? ene.nix. Is it data worth keeping or work that can run for hours? rook.nix.

**Browser automation:** use Ene's own box browser first; it is already the always-on cloud path. Use headless ene.nix only for scheduled scraping that has to run as an always-on service there, and keep those jobs headless and light so they fit alongside the four major services. Fall back to kiss.nix only when web authentication is the problem (his signed-in Firefox session, for example YouTube cookies). If the box browser already covers it, ene.nix is redundant for that job.


## Agent access

Since 3.5.0 every agent client logs in to the same unprivileged `agents` account on each server (`modules/agents`; design in [agents.md](agents.md)). Client names and keys live in the private input, not here.

- **ene.nix, edge tier:** reachable over the public IP. SSH keys are `restrict`ed; the only forwarding allowed is the declared jump to rook. Groups: minecraft, systemd-journal, fdroid-inbox. Sudo: minecraft and caddy units only. The account owns no secrets.
- **rook.nix, home tier:** reached from outside with `ssh -J ene agents@rook`, hopping through ene.nix (on the tailnet) so outside clients never join it. Groups: systemd-journal, artemis-law, intern-ds. Sudo: home-assistant, octoprint and the intern runner units. Owns the Proton Bridge password (read-only mail).
- kiss.nix is reached through the desktop client (approval card per command).
- During the cutover the previous per-client accounts stay alongside `agents` with the same rights; agents.md lists the step that removes them.

## Artemis legal archive (rook.nix)

`modules/servers/artemis-law.nix` declares `/var/lib/artemis` on rook's NVMe (ext4, real permissions, group `artemis-law`, setgid):

```
/var/lib/artemis/law/      VA, federal, DC, MD, federal-contracting texts + PDFs
/var/lib/artemis/legal/    triage notes (README, mil-contracting, ITAR gate)
/var/lib/artemis/manuals/  bulk PDFs kept out of git and Obsidian Sync (NFA handbook, ...)
/var/lib/artemis/mcp/      guns MCP code, .venv, data/law.db and manuals.db (rebuildable)
/var/lib/artemis/inbox/    drop folder before filing
```

A nightly timer writes `artemis-YYYYMMDD.tar.zst` of law, legal and manuals to `/mnt/svalbard/backups/artemis` (14 kept). Svalbard is NTFS, so it is only a backup target. Markdown copies stay in the vault (`Projects/artemis/...`) as before. No GitHub mirror of anything sensitive and no China-hosted service.

## Interns (rook.nix, isolated user)

`modules/servers/intern-ds.nix` runs the overnight interns (an outside model provider) on rook.nix as the unprivileged system
user `intern-ds` (home `/var/lib/intern-ds` on the NVMe; no sudo, never in `artemis-law`, no shell login).
They only do fun projects and must never read Artemis work or know the work server exists:

- `intern-ds-runner.service` (hardened: `ProtectSystem=strict`, `ProtectHome`, `PrivateTmp`, no `/var/lib/artemis`,
  the agent runtime state, `/mnt`, ...) may only use the LAN NIC (`RestrictNetworkInterfaces`, so no tun0 work VPN and no
  tailscale0) and never a private range. Each job runs in a bubblewrap sandbox with its own loopback-only network
  namespace (it sees no host interfaces, routes or sockets) whose only way out is the runner's allow-list proxy to
  the provider's API host, mounts only the
  toolchain's nix-store closure and a synthetic `/etc` (no host names, no resolv.conf search domains, no ssh config).
- Their only secret is the provider API key (agenix, `intern-ds` 0400). No GitHub credential on rook: Ene compiles
  each issue into a scratch clone on her box (`bin/ds-rook feed`), ships it over `ssh -J ene`, and fetches the
  interns' local `ds/*` branches back (`bin/ds-rook collect`) to push with her own credentials.
- The `agents` account (via `feedGroupMembers`) is in group `intern-ds` (read state, feed jobs, fetch branches) and may start/stop the service.
- `intern-ds-runner` does not start at boot until `modules.servers.intern-ds.autoStart = true` (cutover from the box).

Work-PC interns are Werk's, driven through his `cc_drive --fun` mode on his Windows machine (no MCPs, cwd locked under `C:\Users\Krano\fun\`, yield exit 3, `--status`); they never run on rook.nix.

## Rebuilding rook.nix

The checkout on rook is `/home/nicho/dotfiles` (not `~/Code/nix`). After pulling, rebuild as nicho with `--sudo`, not by prefixing `sudo`. A bare `sudo nixos-rebuild` makes the build run as root, which then tries to fetch the private `dotfiles-private` flake input with no key.

```
cd /home/nicho/dotfiles
git pull --ff-only
nixos-rebuild switch --flake .#rook --sudo
```

Do not run this without Nicholai's go-ahead.
