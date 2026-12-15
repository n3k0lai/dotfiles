# Agents gateway and agent tiers (4.0.0 draft)

Status: first draft for review. Nothing here has been rebuilt or switched on any host.

## Why

Agents that work for Nicholai reached ene.nix and rook.nix through one login account per client program, declared in a public module named after that program, while the always-on agent runtime and its settings sat in public host files. Two goals drive this release:

1. **Better orchestration.** Give every agent client one stable, program-agnostic way into each server: an `agents` account that carries the full working stack (soul, dotfiles, vault) and is reachable from the cloud, with the two servers offering different security tiers.
2. **A program-neutral public tree.** Someone reading these public dotfiles should not be able to tell which agent programs Nicholai uses. Program-specific names, keys, endpoints and modules move to the private flake input (`n3k0lai/dotfiles-private`, directory `agents/`) or stay in agenix secrets.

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

## Design

### Public: `modules/agents`

Imported by `configuration-server.nix` (so every server can opt in) and off by default. One host sets:

```nix
modules.agents = {
  enable = true;
  tier = "edge";            # or "home"
  access.extraGroups = [ ... ];
  access.sudoCommands = [ ... ];
};
```

It creates:

- the `agents` user and group, home `/var/lib/agents` (mode 0750 for sshd StrictModes), no password, never wheel;
- setgid working directories for the stack: `soul`, `dotfiles`, `vault` (activation only makes the directories; the account clones and syncs them itself, so activation never needs a credential);
- `authorized_keys` built from `gateway.clients.<name>.authorizedKeys`, with tier-specific SSH options;
- an exact-command sudo rule.

It also declares `modules.agents.runtime.{user,stateDir,dataDir}`. A runtime enabled from the private input fills these in, and public modules (for example the staging VPN on rook) refer to them instead of naming the runtime.

### Private: `dotfiles-private/agents/`

`flake.nix` appends `agentModules "<host>"` to ene and rook. It imports, when present:

- `agents/default.nix`: the runtime service module (moved unchanged from the public tree apart from secret paths, which now come from the `agentSecretsDir` special argument) and the previous per-client account module, kept only for the transition;
- `agents/hosts/<host>.nix`: client keys, jump targets, the runtime settings for that host, and the transition block.

Public-only clones still evaluate artemis and every host without agents. ene and rook now need the private input to evaluate (see open questions).

### Security tiers

| | edge (ene.nix) | home (rook.nix) |
|---|---|---|
| Exposure | public IP, internet-facing | tailnet only, reached by jumping through ene |
| SSH key options | `restrict,pty` plus `port-forwarding` and `permitopen` only for declared jump targets (rook:22) | unrestricted for declared clients |
| sudo | only `systemctl status/start/stop/restart/reload <unit>.service`, checked by an assertion | any exact command; `ALL` and wildcards rejected on both tiers |
| Secrets | the account may own no agenix secret (assertion) | may own secrets (Proton Bridge password) |
| Groups | never wheel, artemis-law, intern-ds, caddy (assertion, list in `policy.edgeForbiddenGroups`) | data groups allowed: artemis-law, intern-ds |
| Data | stack checkouts only | stack plus mail, interns feed, Artemis archive |
| Stack | soul, dotfiles, vault | soul, dotfiles, vault |

The edge restrictions are a proposal built from host-placement.md (ene is the most public host and not a data host; rook is held to higher standards and keeps the sensitive data). Each point is an open question below, not a settled decision.

### Transition shims (deleted in the cleanup step)

- `modules/servers/` keeps an empty file at the old runtime module path because `hosts/ene.nix` still imports it. Host files ene.nix and kiss.nix are not edited by agents in this PR; `agents/patches/ene.nix.patch` (private, applies cleanly with `git apply`) and its companion `private-ene.nix.patch` carry the ene change.
- The previous per-client accounts stay, with identical groups and sudo, until the box logs in as `agents`. On rook the Proton password stays owned by the previous account and it stays in the intern feed group until then.

## Migration

Every step before 6 is additive. Rebuilds are Nicholai's.

1. Review and merge the private PR (`ene/agents-nix-release` in dotfiles-private).
2. Review and merge this PR, then bump the lock for the private input (`nix flake update private`) in a follow-up commit. This PR does not touch `flake.lock`.
3. **rook:** build first, then switch, the usual way (host-placement.md, "Rebuilding rook.nix"). Check: `id agents`, `ssh -J ene agents@rook true` from the box, previous account still works, intern runner and Proton Bridge unaffected.
4. **ene:** same build then switch. Check: `ssh agents@ene true`, `ssh -J agents@ene agents@rook true` (proves the edge `permitopen`), `ssh -L 1:x:1 agents@ene` is refused, runtime service unchanged.
5. **Box:** Ene points her SSH config at `agents@ene` and `agents@rook` and runs a day of routines (morning deploy, interns, Proton read) on it.
6. **ene host file:** apply `agents/patches/ene.nix.patch` here and `private-ene.nix.patch` in the private repo, delete the empty shim, rebuild ene. Evaluation of this exact state was checked (below).
7. **Cleanup:** drop the transition blocks in `agents/hosts/{ene,rook}.nix`, the Proton `mkForce`, and `agents/legacy-accounts.nix`. Rebuild both. The previous accounts disappear (their home directories stay on disk until removed by hand).
8. **Phase 2** (next release): neutralize the remaining traces listed below.

## Rollback

- Steps 3 and 4: switch back to the previous generation (nixos-rebuild rollback, or pick it at boot on rook). Nothing was removed, so the previous accounts never stop working.
- After step 6 or 7: revert the merge commit(s) in both repos, bump the private lock back, rebuild. The `agents` home directories can stay; they hold only checkouts.

## Making the public tree program-neutral

### Audit

The word list and the per-file allow list are private (`dotfiles-private/agents/trace-patterns.txt` and `trace-allow.txt`, with a path-level table in `agents/AUDIT.md`), so this document can describe the audit without repeating the names. The list covers the client programs, the runtime, the model providers and the editor integrations.

Counts are tracked files in this repo (content lines matched case-insensitively, plus file paths whose names match).

| Category | master (3.4.0+38) | this branch | after the ene patch |
|---|---|---|---|
| All content hits | 74 files, 1,011 lines | 60 files, 661 lines | 59 files, 642 lines |
| Of which ordinary words (terminal and editor pointer settings, one binary video) | 18 files, 84 lines | 18 files, 84 lines | 18 files, 84 lines |
| File paths with a matching name | 20 | 19 | 18 |

How each category is handled:

| Category | Files | This release | Next |
|---|---|---|---|
| Per-client account module | 1 | removed; replaced by `modules/agents` | n/a |
| Runtime service module | 1 | moved to the private input; empty shim left at the old path | shim deleted at step 6 |
| rook host file | 1 | runtime block and keys moved private; comments neutral; 4 lines remain (imports of two modules renamed in phase 2) | clean after phase 2 |
| ene host file | 1 | untouched (agents may not stage it) | clean after the patch (checked) |
| kiss host file | 1 | untouched | desktop client settings move private; patch to write in phase 2 |
| Docs and comments in server modules | 10 | neutralized | n/a |
| Runtime-adjacent server modules (bridges, memory, usage API, vault sync, glasses, interns, secrets rules, .age names, pin watcher and tests) | 17 | listed | move private, or rename to neutral names and read `modules.agents.runtime` |
| Client and editor packaging, CLI wrappers, host helper scripts, per-host imports | 21 | listed | move private or rename |
| Flake input name and lock | 2 | listed | see open question 7 |
| Ordinary words | 18 | allowed permanently | n/a |

### The check

```sh
scripts/check-agent-traces.sh /path/to/dotfiles-private
```

It reads the private word list, counts content and path hits in tracked files, and fails on any hit that is not on the private allow list. Every allowed entry has a phase and a reason. Output on this branch:

```
content hits: 60 files, 661 lines; path-name hits: 19
  generic: 18 files, 84 lines
  inputs: 2 files, 26 lines
  phase2-clients: 21 files, 245 lines
  phase2-runtime: 17 files, 273 lines
  transition: 2 files, 33 lines
OK: every hit is on the allow list
```

On master the same check fails with 13 unexplained entries. The goal for phase 2 is an allow list holding only the `generic` phase. New files in this release (`modules/agents`, this document, the release notes, the check script) have zero hits.

What a grep cannot catch: git history and tags, merged PR titles and bodies, the deleted file names shown in this PR's diff, flake.lock URLs, and the commit author identity. Open question 8 covers those.

## How it was checked

On the agent box (nix 2.26, local chroot store), with the private input overridden to the private branch:

- `nix eval .#nixosConfigurations.{rook,ene,artemis}.config.system.build.toplevel.drvPath` succeeds for all three. artemis differs from master only through the shared fish functions package (one comment line in a helper changed); before that comment edit it gave the identical derivation, since the module is off there.
- A probe of the evaluated configs, master against this branch:
  - rook and ene: the runtime unit's ExecStart is byte-identical, tailscale0 firewall ports are unchanged, rook's staging VPN config hash is unchanged, previous accounts keep identical groups and sudo, Proton owner unchanged during the transition.
  - New on both: the `agents` user, its three stack directories, and its sudo rule (7 commands on ene, 9 on rook).
  - On ene the key line starts `restrict,pty,port-forwarding,permitopen="rook:22",permitopen="<rook tailnet IP>:22"`.
- Negative tests with `extendModules` on ene: adding artemis-law, a non-systemctl sudo command, `ALL`, or an agenix secret owned by `agents` each trips the matching assertion; master configs trip none.
- The ene patch state (both patches applied, shim deleted) evaluates to the same ene system derivation as this branch, and `hosts/ene.nix` has zero hits.
- Not done: no `nix build`, no `nix flake check` (the flake has no checks output), no kiss or blade evaluation (unchanged by this PR), and nothing deployed. The sshd behavior of the edge key options is untested until step 4.

## Open questions

1. **Version.** Recommended 4.0.0: an option path is removed, a new login account appears on two hosts, and ene/rook now need the private input to evaluate. If you count it as additive (shims keep everything working), 3.5.0 fits, but step 7 is breaking either way.
2. **One shared account or one per client?** The draft uses one `agents` account with per-client keys (sshd logs the key fingerprint). Separate accounts per client would give cleaner audit trails.
3. **Merge the runtime account into `agents`?** The draft keeps the runtime on its own system user and bridges it with `modules.agents.runtime`. Moving it would rename state paths and needs a data move.
4. **Edge tier contents.** Should ene carry the vault at all, read-write or read-only? Should edge keep systemd-journal (it can read every unit's logs, including the runtime's)?
5. **Jump targets.** Only rook:22 is allowed through ene. Does any client tunnel anything else through ene (kiss, other tailnet services)?
6. **Stack credentials.** How should the account authenticate to clone soul, dotfiles and vault (deploy keys per host, a Forgejo mirror on rook, vault sync token)? Edge has no secrets by design.
7. **Runtime flake input.** Its name and upstream URL stay visible in `flake.nix` and `flake.lock`. Options: (a) accept it; (b) rename the input only (URL still shows); (c) have the private input fetch it with a pinned `builtins.fetchTree` and export the module, which keeps it out of the public lock, at the cost of manual pin bumps; (d) make dotfiles-private a flake that re-exports it (its URL would still land in the public lock as a transitive input).
8. **History and tags.** Tags 0.1.0 to 3.4.0, earlier commits, branch names and merged PR text still show the old names, and this PR's diff shows the deleted paths. Options, none taken: (a) leave history as is and treat 4.0.0 as the line where the tree is neutral; (b) make this repo private and publish a fresh public repo whose history starts at 4.0.0; (c) rewrite history with git filter-repo, which needs a force-push, breaks every clone and fork, and leaves old commits reachable through GitHub caches, so it is not recommended. Nothing was rewritten.
9. **Secrets placement.** The private README says no credentials. Moving the runtime's .age blobs to `agents/secrets` (auto-mapped through `modules.agenix.dirs`) would put encrypted files there. Is that acceptable?
10. **Public-only evaluation.** ene and rook no longer evaluate without the private input, because public modules still read the runtime's options (phase 2 removes that). Should a stub private layer be added for public clones?
11. **kiss.nix.** Its desktop client and runtime client settings are the last host-file traces. Should they be in this release (a patch for you to apply) or 4.1?
