# Intern control loops (systemd on rook/ene)

The `intern-monitor` and `intern-ds-feed` loops are provided by
`modules/services/intern-loops.nix` as opt-in systemd services/timers under
`services.internLoops`. They replace the tmux loops that used to run on the
ephemeral shared Grok Bot box.

## What the module runs

- `intern-monitor.service` on a 15-minute timer (`*:0/15`): runs
  `intern-monitor --ds-host rook` once per tick. The `--loop 900` argument is
  intentionally omitted because the systemd timer owns the cadence. Output goes
  to local state under `/var/lib/intern-loops` (`status/` and `armada.json`);
  the unit is sandboxed and never gets a vault checkout, so it does not commit
  `Interns/status.md` to `n3k0lai/vault` `main` every 15 minutes.
- `intern-ds-feed.service` on a 15-minute timer: polls `intern:ready` issues and
  keeps its state in `/var/lib/intern-loops/feed`.
- Both run as the unprivileged `intern-loops` user and use
  `EnvironmentFile` for credentials; no tokens are stored in Nix.

## Enabling

1. Copy the loop executables to `/var/lib/intern-loops/bin/` on the target host
   (or set `monitorPath` / `feedPath` / the package options). The intern runner
   code under `/var/lib/intern-ds/code/interns` intentionally does not include
   the monitor.
2. Create a root-readable runtime environment file holding the GitHub token
   (for example `/etc/intern-loops/env`, mode 0600). Do not put tokens
   in the Nix store.
3. In `hosts/rook.nix` or `hosts/ene.nix`:

   ```nix
   services.internLoops = {
     enable = true;
     dsHost = "rook";
     environmentFile = "/etc/intern-loops/env";
     # On rook, if the feeder writes the spool directly:
     # dsSpoolDir = "/var/lib/intern-ds/spool";
     # supplementaryGroups = [ "intern-ds" ];
   };
   ```

4. Rebuild the host and verify:

   ```sh
   systemctl list-timers 'intern-*'
   sudo systemctl start intern-monitor.service intern-ds-feed.service
   journalctl -u intern-monitor -u intern-ds-feed -n 100 --no-pager
   ls -l /var/lib/intern-loops/armada.json
   ```

## Cutover: stopping the shared-box tmux loops

Once both systemd timers are active and a manual run succeeds:

1. On the shared Grok Bot box, list and stop the old tmux sessions running
   `intern-monitor --ds-host rook --loop 900` and `intern-ds-feed` (attach and
   Ctrl-C, or kill those sessions). Remove them from any box startup snippet.
2. Confirm the processes/sessions stay gone:

   ```sh
   tmux ls
   pgrep -af 'intern-(monitor|ds-feed)'
   ```

3. Confirm the periods are no longer produced twice and that
   `n3k0lai/vault` `main` stops receiving automated `Interns/status.md`
   commits.
