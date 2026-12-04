# Host placement: what runs where

Rule from Nicholai (2026-12-04). Applies to dotfiles, vault, soul, every bot, and every intern.

| Host | Role | Put here |
|---|---|---|
| **rook.nix** | Physically accessible, always-on, headless server. Can run bigger programs. Large storage (NVMe 226G, Svalbard RAID 3.7T). Less always-on than ene.nix but held to higher security standards. | Durable archives and sensitive data (legal code, vault-state, backups), heavy or long jobs (interns, indexers, builds), Forgejo, Proton Bridge, Home Assistant. |
| **ene.nix** | Edge-network reachable VPS (2 vCPU, 3.8 GB RAM, ~77 GB disk). The most public host and the most reliable. Moderate storage. Major services already on it: the web host, the Minecraft server, the Hermes server, and the API gateway. | The default for API endpoints and any always-on or on-the-go service. Anything that needs to be pinged or reached over a public endpoint goes behind [api.comfy.sh](https://api.comfy.sh) (the API gateway); Nicholai calls it a perfect dumping ground for that kind of work. New work has to fit alongside those four services, so keep it light; it is not a data or compute host. |
| **kiss.nix** | Gaming desktop. For things he has to see right now and client tools that need a UI (the game, Obsidian app, Firefox session, Hyprland). Its CPU and GPU are his, not a compute farm. | The WoW client, Drawer in-game tooling and installs, Obsidian app and its Sync, anything needing a GUI session. |

Test before placing anything: *does it need his screen, the game, or his logged-in apps right now?* If no, it does not go on kiss.nix. Does it need to be reachable from the internet or his phone? ene.nix. Is it data worth keeping or work that can run for hours? rook.nix.

**Browser automation:** use Ene's own box browser first; it is already the always-on cloud path. Use headless ene.nix only for scheduled scraping that has to run as an always-on service there, and keep those jobs headless and light so they fit alongside the four major services. Fall back to kiss.nix only when web authentication is the problem (his signed-in Firefox session, for example YouTube cookies). If the box browser already covers it, ene.nix is redundant for that job.


## Bot access today

- `grokbot-ene` on ene.nix: reachable from the Grok Bot box over the public IP (`ssh ene`). Groups: minecraft, systemd-journal, fdroid-inbox. Sudo: minecraft and caddy units only. Home is empty.
- `grokbot-rook` on rook.nix: reachable from the box with `ssh -J ene grokbot-rook@<rook tailscale ip>`. It hops through ene.nix, which is on the tailnet, so the box never rejoins it. Groups: systemd-journal (+ artemis-law with this change). Sudo: home-assistant and octoprint units only.
- kiss.nix is reached through the Grok Bot desktop app (approval card per command).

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

## Rebuilding rook.nix

The checkout on rook is `/home/nicho/dotfiles` (not `~/Code/nix`). After pulling, rebuild as nicho with `--sudo`, not by prefixing `sudo`. A bare `sudo nixos-rebuild` makes the build run as root, which then tries to fetch the private `dotfiles-private` flake input with no key.

```
cd /home/nicho/dotfiles
git pull --ff-only
nixos-rebuild switch --flake .#rook --sudo
```

Do not run this without Nicholai's go-ahead.
