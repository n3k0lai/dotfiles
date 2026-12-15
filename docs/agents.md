# Agents gateway and agent tiers (3.5.0 draft)

Status: first draft for review. Nothing here has been rebuilt or switched on any host.

## Why

Agents that work for Nicholai reached ene.nix and rook.nix through one login account per client program, declared in a public module named after that program, while the always-on agent runtime and its settings sat in public host files. Two goals drive this release:

1. **Better orchestration.** Give every agent client one stable, program-agnostic way into each server: an `agents` account that carries the working stack (soul, dotfiles, vault where it belongs), reachable from the cloud, with the two servers offering different security tiers.
2. **A program-neutral public tree.** Someone reading these public dotfiles should not be able to tell which agent programs Nicholai uses. Program-specific names, keys, endpoints and modules move to the private flake input (`n3k0lai/dotfiles-private`, directory `agents/`) or stay in agenix secrets.

## Version

3.5.0, the next milestone. It is a big change to agent hosting, but it keeps every existing login working until a cleanup step, and nothing outside the agent hosts changes shape, so it does not warrant a new major. The cleanup step (migration step 7) removes an option path, which is the only breaking part and happens when Nicholai chooses. Git history and older tags are left as they are; 3.5.0 is simply where the tree goes neutral.

## What was there (read on 2026-12-15)

Read-only inspection over SSH, no logs read, nothing restarted.

| | ene.nix | rook.nix |
|---|---|---|
| Role | public VPS (2 vCPU, ~3 GB RAM, 77 GB disk, 81% used) | home server (4 cores, 15 GB RAM, 226 GB NVMe, 59% used) |
| Running system | NixOS 26.05 (2026-10-04 nixpkgs) | NixOS 26.05 (2026-10-04 nixpkgs) |
| Agent runtime service | active, runs as its own system user | active, runs as its own system user |
| Client login account | one per-client account: groups minecraft, systemd-journal, fdroid-inbox; sudo for minecraft and caddy units | one per-client account: groups systemd-journal, intern-ds, artemis-law; sudo for home-assistant, octoprint, intern runner units; owns the Proton Bridge password |
| Other agent data | none for the client account | intern runner (active), Proton Bridge (active), Artemis archive |

Public module layout before this change: a `users/` module that created the per-client accounts, a 1,051-line runtime module under `modules/servers/` imported by both servers, and runtime settings (A2A peers, remote backend, dashboard) inline in both host files.

## Decisions (Nicholai, 2026-12-15)

- **Version 3.5.0.** See above.
- **One shared `agents` account per server for every client.** All agents get the same access, so they are treated the same. The consequence is accepted: any client holding a key can touch what another client set up on that host. The orchestrating client is responsible for supervising the others. Per-client keys stay separate, so sshd's log attributes each login to a key even though the account is shared.
- **rook.nix is the vault host.** ene.nix is the high-uptime edge for difficult connections such as phones, and stays lean. Phone Obsidian use is mostly showing work and auditing emergency soul mistakes, and it runs on Obsidian's own sync, not on ene.
- **Git history is left alone.**

Calls made while drafting, open to veto: ene holds no git credentials (rook pushes in what ene needs); the runtime flake input is renamed to a neutral name; the runtime keeps its own system user for now.

## Design

### Public: `modules/agents`

Imported by `configuration-server.nix` (so every server can opt in) and off by default. One host sets:

```nix
modules.agents = {
  enable = true;
  tier = "edge";            # or "home"
  access.extraGroups = [ ... ];
  access.sudoCommands = [ ... ];
  stack = { ... };          # which working copies, and how each is filled
};
```

It creates:

- the `agents` user and group, home `/var/lib/agents` (mode 0750 for sshd StrictModes), no password, never wheel;
- setgid working directories for the stack. Activation only makes empty directories; the account or the sync client fills them, so activation never needs a credential;
- `authorized_keys` built from `gateway.clients.<name>.authorizedKeys`, with tier-specific SSH options;
- an exact-command sudo rule.

Each `stack` entry has an `origin`:

| origin | meaning | allowed on |
|---|---|---|
| `own` | the account clones and pushes with its own credentials | home only |
| `anonymous` | the account clones a public repo over https, no credential | both |
| `synced` | the home host pushes the copy in; directory lives under `/var/lib/agents/sync` | both |

A client marked `syncOnly` gets `restrict,command="rrsync /var/lib/agents/sync"`: it can run rsync inside the sync directory and nothing else (no shell, no forwarding). rook holds a dedicated key for this and pushes to ene, so ene never holds a credential and has no way back to any remote.

The module also declares `modules.agents.runtime.{user,stateDir,dataDir}`. A runtime enabled from the private input fills these in, and public modules (for example the staging VPN on rook) refer to them instead of naming the runtime.

### Private: `dotfiles-private/agents/`

`flake.nix` appends `agentModules "<host>"` to ene and rook. It imports, when present:

- `agents/default.nix`: the runtime service module (moved from the public tree apart from secret paths, which now come from the `agentSecretsDir` special argument) and the previous per-client account module, kept only for the transition;
- `agents/hosts/<host>.nix`: client keys, jump targets, the runtime settings for that host, and the transition block.

Public-only clones still evaluate every host that does not enable agents. The artemis.nix server was deleted and is retired (it may or may not be revived later); its config and flake output stay in the repo, and it is not part of this release or its checks. ene and rook now need the private input to evaluate (see open questions).

### Runtime flake input

The runtime's flake input is renamed to `agent-runtime`, in `flake.nix` and `flake.lock`, and the pin-watch script, bump script, fish helper text and tests now use the new input name. Its upstream URL (and so the owner and repo in the lock entry) still show; hiding that would need a vendored copy or a private re-export, which is not worth it in this release (open question 9). `hosts/kiss.nix` still reads the old module argument name, so `flake.nix` binds that legacy argument to the renamed input until the kiss patch lands.

### Security tiers

| | edge (ene.nix) | home (rook.nix) |
|---|---|---|
| Exposure | public IP, internet-facing, high uptime | tailnet only, reached by jumping through ene |
| Job | stay lean and reachable: Minecraft and Caddy ops, F-Droid uploads, small synced copies | vault host, interns, mail, archive, long jobs |
| SSH key options | `restrict,pty` plus `port-forwarding` and `permitopen` only for declared jump targets (rook:22). Sync keys: rrsync only | unrestricted for declared clients |
| sudo | only `systemctl status/start/stop/restart/reload <unit>.service`, checked by an assertion | any exact command; `ALL` and wildcards rejected on both tiers |
| Secrets | the account may own no agenix secret (assertion) | may own secrets (Proton Bridge password) |
| Git credentials | none; stack entries may only be anonymous or synced (assertion) | yes; holds the keys and pushes |
| Groups | never wheel, artemis-law, intern-ds, caddy, systemd-journal (assertion, list in `policy.edgeForbiddenGroups`) | data groups allowed: artemis-law, intern-ds, systemd-journal |
| Stack | dotfiles (anonymous clone), soul (synced copy), no vault | soul, dotfiles, vault (own) |

The edge restrictions are a proposal built from host-placement.md (ene is the most public host and not a data host; rook is held to higher standards and keeps the sensitive data). systemd-journal is dropped on edge because `sudo systemctl status` covers unit state; the previous account keeps it during the transition.

### Vault placement

Recommendation: **no vault on ene.** rook is the vault host. Phone Obsidian uses Obsidian's own sync, so nothing on ene is needed for showing work or auditing. If an emergency audit ever needs the vault reachable through ene, the module already supports a read-only style copy: set `stack.vault.origin = "synced"` on ene and let rook push it. That is one line plus a sync job, so it can wait until it is wanted. The runtime's existing vault sync on ene is untouched by this PR; whether to retire it is an open question.

### Transition shims (deleted in the cleanup step)

- `modules/servers/` keeps an empty file at the old runtime module path because `hosts/ene.nix` still imports it. Host files ene.nix and kiss.nix are not edited by agents in this PR; `agents/patches/ene.nix.patch` (private, applies cleanly with `git apply`) and its companion `private-ene.nix.patch` carry the ene change.
- The previous per-client accounts stay, with identical groups and sudo, until the box logs in as `agents`. On rook the Proton password stays owned by the previous account and it stays in the intern feed group until then.

## Migration

Every step before 7 is additive. Rebuilds are Nicholai's.

1. Review and merge the private PR (`ene/agents-nix-release` in dotfiles-private).
2. Review and merge this PR, then bump the lock for the private input (`nix flake update private`) in a follow-up commit. This PR already carries the lock change for the renamed runtime input; the pinned revision is unchanged.
3. **rook:** build first, then switch, the usual way (host-placement.md, "Rebuilding rook.nix"). Check: `id agents`, `ssh -J ene agents@rook true` from the box, previous account still works, intern runner and Proton Bridge unaffected, the runtime service did not restart unexpectedly.
4. **ene:** same build then switch. Check: `ssh agents@ene true`, `ssh -J agents@ene agents@rook true` (proves the edge `permitopen`), a plain local forward through ene is refused, runtime service unchanged.
5. **Sync key:** on rook, create a dedicated key for the agents account, add its public half to `agents/hosts/ene.nix` as a `syncOnly` client (a commented example is there), rebuild ene, then check that rook can rsync into `/var/lib/agents/sync/soul` and that the same key cannot open a shell or write outside `sync`. The push job itself is not in this draft (open question 4).
6. **Box:** Ene points her SSH config at `agents@ene` and `agents@rook` and runs a day of routines (morning deploy, interns, Proton read) on it.
7. **ene host file:** apply `agents/patches/ene.nix.patch` here and `private-ene.nix.patch` in the private repo, delete the empty shim, rebuild ene. Evaluation of this exact state was checked (below).
8. **Cleanup:** drop the transition blocks in `agents/hosts/{ene,rook}.nix`, the Proton `mkForce`, and `agents/legacy-accounts.nix`. Rebuild both. The previous accounts disappear (their home directories stay on disk until removed by hand).
9. **Next release:** neutralize the remaining traces listed below, and the kiss patch.

## Rollback

- Steps 3 to 5: switch back to the previous generation (nixos-rebuild rollback, or pick it at boot on rook). Nothing was removed, so the previous accounts never stop working.
- After step 7 or 8: revert the merge commit(s) in both repos, bump the private lock back, rebuild. The `agents` home directories can stay; they hold only checkouts and synced copies.
- The input rename rolls back with the same revert; the pinned revision never changed.

## Making the public tree program-neutral

### Audit

The word list and the per-file allow list are private (`dotfiles-private/agents/trace-patterns.txt` and `trace-allow.txt`, with a path-level table in `agents/AUDIT.md`), so this document can describe the audit without repeating the names. The list covers the client programs, the runtime, the model providers and the editor integrations.

Counts are tracked files in this repo (content lines matched case-insensitively, plus file paths whose names match).

| Category | master (3.4.0+38) | this branch | after the ene patch |
|---|---|---|---|
| All content hits | 74 files, 1,011 lines | 60 files, 629 lines | 59 files, 610 lines |
| Of which ordinary words (terminal and editor pointer settings, one binary video) | 18 files, 84 lines | 18 files, 84 lines | 18 files, 84 lines |
| File paths with a matching name | 20 | 19 | 18 |

How each category is handled:

| Category | Files | This release | Next |
|---|---|---|---|
| Per-client account module | 1 | removed; replaced by `modules/agents` | n/a |
| Runtime service module | 1 | moved to the private input; empty shim left at the old path | shim deleted at step 7 |
| rook host file | 1 | runtime block and keys moved private; comments neutral; 4 lines remain (imports of two modules renamed in the next release) | clean after the next release |
| ene host file | 1 | untouched (agents may not stage it) | clean after the patch (checked) |
| kiss host file | 1 | untouched | desktop client settings move private; patch to write next release |
| Docs and comments in server modules | 10 | neutralized | n/a |
| Runtime-adjacent server modules (bridges, memory, usage API, vault sync, glasses, interns, secrets rules, .age names, pin watcher and tests) | 17 | listed; pin watcher, bump script and tests follow the input rename | move private, or rename to neutral names and read `modules.agents.runtime` |
| Client and editor packaging, CLI wrappers, host helper scripts, per-host imports | 21 | listed | move private or rename |
| Flake input name and lock | 2 | input renamed; upstream URL and legacy argument name remain | legacy argument goes with the kiss patch |
| Ordinary words | 18 | allowed permanently | n/a |

### The check

```sh
scripts/check-agent-traces.sh /path/to/dotfiles-private
```

It reads the private word list, counts content and path hits in tracked files, and fails on any hit that is not on the private allow list. Every allowed entry has a phase and a reason. Output on this branch:

```
content hits: 60 files, 629 lines; path-name hits: 19
  generic: 18 files, 84 lines
  inputs: 2 files, 8 lines
  phase2-clients: 21 files, 244 lines
  phase2-runtime: 17 files, 260 lines
  transition: 2 files, 33 lines
OK: every hit is on the allow list
```

On master the same check fails with 13 unexplained entries. The goal for the next release is an allow list holding only the `generic` phase. New files in this release (`modules/agents`, this document, the release notes, the check script) have zero hits.

What a grep cannot catch: git history, tags, merged PR titles and bodies, the deleted file names shown in this PR's diff, and the commit author identity. These are left as they are by decision; 3.5.0 is where the tree goes neutral.

## How it was checked

On the agent box (nix 2.26, local chroot store), with the private input overridden to the private branch and the lock file held fixed:

- `nix eval .#nixosConfigurations.{rook,ene,artemis}.config.system.build.toplevel.drvPath` succeeds for both live servers, rook and ene. With the lock fixed, no input is reported as added or removed for the renamed runtime input, so the lock edit is consistent.
- A probe of the evaluated configs, master against this branch:
  - rook and ene: the runtime unit's ExecStart is byte-identical (so the input rename did not change the pinned package), tailscale0 firewall ports are unchanged, rook's staging VPN config hash is unchanged, previous accounts keep identical groups and sudo, Proton owner unchanged during the transition.
  - New on both: the `agents` user and its sudo rule (7 commands on ene, 9 on rook). On rook: stack directories soul, dotfiles, vault. On ene: dotfiles, and `sync/soul` only; groups minecraft and fdroid-inbox, no journal.
  - On ene the box key line starts `restrict,pty,port-forwarding,permitopen="rook:22",permitopen="<rook tailnet IP>:22"`. A dummy `syncOnly` client evaluates to `restrict,command="<rrsync>/bin/rrsync /var/lib/agents/sync"`; the rrsync package exists in this nixpkgs and was fetched from the cache.
- Negative tests with `extendModules` on ene: adding artemis-law, systemd-journal or wheel, a non-systemctl sudo command, `ALL`, an agenix secret owned by `agents`, or an `own` stack entry each trips the matching assertion; master-equivalent rook and ene configs trip none.
- The ene patch state (both patches applied, shim deleted) evaluates to the same ene system derivation as this branch, both patches pass a git apply dry run, and `hosts/ene.nix` has zero hits.
- The pin-watch unit tests (16) pass after the input rename.
- Not done: no `nix build` of any system, no `nix flake check` (the flake has no checks output), no kiss or blade evaluation (unchanged by this PR), nothing deployed. Untested until steps 4 and 5: sshd behavior of the edge key options, and the rrsync confinement (rrsync is documented to refuse paths outside its directory, but rsync can create symlinks, so a hardening pass on symlinks is worth doing before relying on it).

## Open questions

Defaults below are what the draft assumes; say if one is wrong.

1. **Runtime user merged into `agents`?** Not done, and recommended not to do yet. It would rename the runtime's state directory, change the owner of secrets and the staging VPN files, and move data on both hosts, which is a data migration, not a config edit. In the spirit of "treat them the same", the runtime stays a separate service user that `modules.agents.runtime` bridges to. Suggest revisiting in the next release once the tiers have run for a while.
2. **Retire the runtime's own vault sync on ene?** Today the runtime keeps a vault copy on ene through `modules.servers.obsidian-headless` (enabled in the ene host file, which agents may not stage). With rook as vault host it could go; that would be one more line in the ene patch. Default: leave it.
3. **Soul on ene.** The edge stack carries a synced copy of soul. soul is private, so its contents would sit on the public-facing host (read access only for the agents account, no credential to change it). Keep, or drop soul from the ene stack so the edge holds only the public dotfiles?
4. **The sync job on rook.** This draft has the receiving side (synced directories, `syncOnly` keys). The sender, a timer on rook running rsync as the agents account to ene, is not written. Include it in this PR, or a follow-up?
5. **rook has two vault copies?** The agents account's `vault` directory and the runtime's own vault checkout would both live on rook. Should the account's vault be the same directory as the runtime's, or a separate sync?
6. **Other tunnels through ene.** Default: only rook:22. Add `jumpTargets` if anything else (for example kiss, other tailnet services) should be reachable through ene.
7. **Encrypted secrets and the private repo.** The private README says no credentials. Default: keep the runtime's age files in the public repo (age ciphertext is safe to publish) and rename them to neutral names in the next release, rather than moving ciphertext private.
8. **Public-only evaluation.** Default: no stub; ene and rook need the private input to evaluate in 3.5.0 because public modules still read the runtime's options. The next release removes that, which also makes a stub unnecessary.
9. **Runtime upstream URL in the public lock.** Accept it for now. Options if it matters later: vendor a copy of the upstream under a neutral name, or have the private input fetch it and re-export the module (its URL would then show up as a transitive input in the lock instead).
10. **kiss.nix.** Its desktop client and runtime client settings are the last host-file traces. Default: next release, as a patch for Nicholai to apply, since agents may not stage kiss.nix.
