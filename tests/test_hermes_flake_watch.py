"""Offline unit tests for the pure helpers in scripts/hermes-flake-watch.py.

Only lock parsing and report formatting are exercised. Nothing here starts a
subprocess, runs `gh`, or touches the network: collect(), gh_json(),
latest_release(), repo_head() and running_hermes() are never called.
"""

from __future__ import annotations

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "hermes-flake-watch.py"


def _load_script():
    # The filename has a dash, so it cannot be imported by name.
    spec = importlib.util.spec_from_file_location("hermes_flake_watch", SCRIPT)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load {SCRIPT}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


hf = _load_script()

LOCK = {
    "nodes": {
        "root": {"inputs": {"agent-runtime": "agent-runtime", "nixpkgs": "nixpkgs"}},
        "agent-runtime": {
            "inputs": {},
            "locked": {
                "lastModified": 1760000000,
                "narHash": "sha256-AAAA1111",
                "owner": "NousResearch",
                "repo": "hermes-agent",
                "rev": "0123456789abcdef0123456789abcdef01234567",
                "type": "github",
            },
            "original": {
                "owner": "NousResearch",
                "ref": "main",
                "repo": "hermes-agent",
                "type": "github",
            },
        },
        "nixpkgs": {
            "locked": {
                "lastModified": 1750000000,
                "narHash": "sha256-BBBB2222",
                "owner": "NixOS",
                "repo": "nixpkgs",
                "rev": "fedcba9876543210fedcba9876543210fedcba98",
                "type": "github",
            },
            "original": {"owner": "NixOS", "ref": "nixos-unstable", "repo": "nixpkgs"},
        },
    },
    "root": "root",
    "version": 7,
}


def _write_lock(directory: Path, data: dict = LOCK) -> Path:
    (directory / "flake.lock").write_text(json.dumps(data))
    (directory / "flake.nix").write_text("{}\n")
    return directory


def _info(**overrides) -> dict:
    info = {
        "dotfiles": "/tmp/dotfiles",
        "input": "agent-runtime",
        "repo": "NousResearch/hermes-agent",
        "locked": {
            "rev": "0123456789abcdef0123456789abcdef01234567",
            "narHash": "sha256-AAAA1111",
            "lastModified": 1760000000,
            "owner": "NousResearch",
            "repo": "hermes-agent",
            "ref": "main",
            "type": "github",
        },
        "running": {"available": False},
        "latest_release": {
            "tag": "v1.2.3",
            "name": "Hermes Agent v1.2.3",
            "published_at": "2026-11-20",
            "sha": "abcdef1234567890abcdef1234567890abcdef12",
        },
        "head": {
            "sha": "9876543210fedcba9876543210fedcba98765432",
            "msg": "chore: tidy docs",
        },
        "lock_vs_release": {"ahead_by": 0, "commits": []},
        "lock_vs_head": {"ahead_by": 0, "commits": []},
        "model_catalog_hits": [],
    }
    info.update(overrides)
    return info


class LockNodeTest(unittest.TestCase):
    def test_reads_node_for_input_name(self):
        with tempfile.TemporaryDirectory() as tmp:
            dotfiles = _write_lock(Path(tmp))
            node = hf.lock_node(dotfiles, "agent-runtime")
        self.assertEqual(
            node,
            {
                "rev": "0123456789abcdef0123456789abcdef01234567",
                "narHash": "sha256-AAAA1111",
                "lastModified": 1760000000,
                "owner": "NousResearch",
                "repo": "hermes-agent",
                "ref": "main",
                "type": "github",
            },
        )

    def test_default_name_is_hermes_agent(self):
        with tempfile.TemporaryDirectory() as tmp:
            dotfiles = _write_lock(Path(tmp))
            node = hf.lock_node(dotfiles)
        self.assertEqual(node["rev"], "0123456789abcdef0123456789abcdef01234567")

    def test_picks_requested_input_not_other_nodes(self):
        with tempfile.TemporaryDirectory() as tmp:
            dotfiles = _write_lock(Path(tmp))
            node = hf.lock_node(dotfiles, "nixpkgs")
        self.assertEqual(node["rev"], "fedcba9876543210fedcba9876543210fedcba98")
        self.assertEqual(node["owner"], "NixOS")
        self.assertEqual(node["ref"], "nixos-unstable")

    def test_missing_input_exits_with_message(self):
        with tempfile.TemporaryDirectory() as tmp:
            dotfiles = _write_lock(Path(tmp))
            with self.assertRaises(SystemExit) as caught:
                hf.lock_node(dotfiles, "no-such-input")
        self.assertIn("no flake.lock node", str(caught.exception))
        self.assertIn("no-such-input", str(caught.exception))

    def test_falls_back_to_original_and_defaults(self):
        lock = {"nodes": {"agent-runtime": {"original": {"owner": "someone", "repo": "hermes"}}}, "root": "root"}
        with tempfile.TemporaryDirectory() as tmp:
            dotfiles = _write_lock(Path(tmp), lock)
            node = hf.lock_node(dotfiles)
        self.assertEqual(node["rev"], "")
        self.assertEqual(node["narHash"], "")
        self.assertIsNone(node["lastModified"])
        self.assertEqual(node["owner"], "someone")
        self.assertEqual(node["repo"], "hermes")
        self.assertEqual(node["ref"], "")
        self.assertEqual(node["type"], "github")

    def test_node_uses_project_defaults(self):
        lock = {"nodes": {"agent-runtime": {"locked": {"rev": "abc123"}}}, "root": "root"}
        with tempfile.TemporaryDirectory() as tmp:
            dotfiles = _write_lock(Path(tmp), lock)
            node = hf.lock_node(dotfiles)
        self.assertEqual(node["rev"], "abc123")
        self.assertEqual(node["owner"], "NousResearch")
        self.assertEqual(node["repo"], "hermes-agent")
        self.assertEqual(node["type"], "github")

    def test_empty_node_is_treated_as_missing(self):
        # `if not node` also catches a present-but-empty node dict.
        lock = {"nodes": {"agent-runtime": {}}, "root": "root"}
        with tempfile.TemporaryDirectory() as tmp:
            dotfiles = _write_lock(Path(tmp), lock)
            with self.assertRaises(SystemExit) as caught:
                hf.lock_node(dotfiles)
        self.assertIn("no flake.lock node 'agent-runtime'", str(caught.exception))


class ModelHitsTest(unittest.TestCase):
    def test_selects_only_catalog_commits(self):
        commits = [
            {"sha": "aaaa0001", "msg": "feat: add grok-4 to model catalog"},
            {"sha": "aaaa0002", "msg": "docs: fix typo"},
            {"sha": "aaaa0003", "msg": "chore: bump xai-sdk"},
            {"sha": "aaaa0004", "msg": "docs: mention models.dev"},
            {"sha": "aaaa0005", "msg": "refactor: catalog internals"},
            # MODEL_RE puts \b before /model, so a space-led "/model" is not a hit.
            {"sha": "aaaa0006", "msg": "gateway: route /model endpoint"},
        ]
        hits = hf.model_hits(commits)
        self.assertEqual([c["sha"] for c in hits], ["aaaa0001", "aaaa0003", "aaaa0004"])

    def test_is_case_insensitive(self):
        commits = [
            {"sha": "bbbb0001", "msg": "Feat: GROK support"},
            {"sha": "bbbb0002", "msg": "Model Catalog refresh"},
        ]
        self.assertEqual([c["sha"] for c in hf.model_hits(commits)], ["bbbb0001", "bbbb0002"])

    def test_handles_missing_or_empty_message(self):
        commits = [{"sha": "cccc0001"}, {"sha": "cccc0002", "msg": ""}, {"sha": "cccc0003", "msg": None}]
        self.assertEqual(hf.model_hits(commits), [])
        self.assertEqual(hf.model_hits([]), [])


class FormatReportTest(unittest.TestCase):
    def test_up_to_date(self):
        out = hf.format_report(_info())
        self.assertIn("HERMES_FLAKE_WATCH v1", out)
        self.assertIn("repo: NousResearch/hermes-agent", out)
        self.assertIn("dotfiles: /tmp/dotfiles", out)
        self.assertIn("lock.rev: 0123456789", out)
        self.assertIn("lock.ref: main", out)
        self.assertIn("lock.nar: sha256-AAAA1111", out)
        self.assertIn("running: unavailable", out)
        self.assertIn("github.release: v1.2.3 abcdef1234 (2026-11-20) Hermes Agent v1.2.3", out)
        self.assertIn("github.head: 9876543210 chore: tidy docs", out)
        self.assertIn("lock_vs_release: current", out)
        self.assertIn("lock_vs_head: current", out)
        self.assertIn("model_catalog_commits: none-in-compare-window", out)
        self.assertIn("action: none", out)
        self.assertNotIn("recent_gap_commits:", out)
        self.assertTrue(out.endswith("\n"))

    def test_behind_release_reports_counts_and_actions(self):
        info = _info(
            lock_vs_release={
                "ahead_by": 3,
                "commits": [
                    {"sha": "aaaabbbb", "msg": "feat: add grok-4"},
                    {"sha": "ccccdddd", "msg": "docs: typo"},
                ],
            },
            model_catalog_hits=[{"sha": "aaaabbbb", "msg": "feat: add grok-4"}],
        )
        out = hf.format_report(info)
        self.assertIn("lock_vs_release: behind 3", out)
        self.assertIn("lock_vs_head: current", out)
        self.assertEqual(out.count("lock_vs_release:"), 1)
        self.assertIn("model_catalog_commits:", out)
        self.assertIn("  aaaabbbb feat: add grok-4", out)
        self.assertNotIn("none-in-compare-window", out)
        self.assertIn("recent_gap_commits:", out)
        self.assertIn("  ccccdddd docs: typo", out)
        self.assertIn("nix flake lock --update-input agent-runtime", out)
        self.assertIn("action: nicho activates (ene switch). hermes never switch.", out)
        self.assertNotIn("action: none", out)

    def test_head_ahead_while_release_current_notes_pre_release(self):
        info = _info(lock_vs_head={"ahead_by": 2, "commits": [{"sha": "eeeeffff", "msg": "feat: grok tweak"}]})
        out = hf.format_report(info)
        self.assertIn("lock_vs_release: current", out)
        self.assertIn("lock_vs_head: behind 2", out)
        self.assertIn("on latest GitHub *release*; main is ahead (pre-release)", out)
        self.assertNotIn("action: none", out)

    def test_caps_hits_and_renders_last_five_gap_commits(self):
        hits = [{"sha": f"h{i:07d}", "msg": f"h {i}"} for i in range(10)]
        commits = [{"sha": f"c{i:07d}", "msg": f"c {i}"} for i in range(7)]
        info = _info(
            lock_vs_release={"ahead_by": 7, "commits": commits},
            lock_vs_head={"ahead_by": 0, "commits": []},
            model_catalog_hits=hits,
        )
        out = hf.format_report(info)
        hits_block = out[out.index("model_catalog_commits:") : out.index("recent_gap_commits:")]
        self.assertEqual(
            hits_block.rstrip("\n").splitlines()[1:],
            [f"  h{i:07d} h {i}" for i in range(8)],
        )
        recent_block = out[out.index("recent_gap_commits:") : out.index("action:")]
        self.assertEqual(
            recent_block.rstrip("\n").splitlines()[1:],
            [f"  c{i:07d} c {i}" for i in range(2, 7)],
        )

    def test_missing_optional_fields_do_not_raise(self):
        # Optional fields are reached through .get(): absent model_catalog_hits,
        # release/head/locked details and compare sections must still render.
        info = {
            "dotfiles": "/tmp/dotfiles",
            "input": "agent-runtime",
            "repo": "NousResearch/hermes-agent",
            "locked": {},
            "running": {"available": False},
            "latest_release": {},
            "head": {},
            "lock_vs_release": {},
            "lock_vs_head": None,
        }
        out = hf.format_report(info)
        self.assertIn("lock.rev: ?", out)
        self.assertIn("lock.ref: (default branch)", out)
        self.assertIn("lock.nar: ?", out)
        self.assertIn("github.release: unknown", out)
        self.assertIn("lock_vs_release: compare-unavailable", out)
        self.assertIn("lock_vs_head: compare-unavailable", out)
        self.assertIn("model_catalog_commits: none-in-compare-window", out)
        self.assertIn("action: none", out)

    def test_running_binary_line_includes_version_and_cli_hint(self):
        info = _info(
            running={
                "available": True,
                "version": "0.9.1",
                "calendar": "v2026.11.20",
                "commits_behind_cli": 4,
            }
        )
        out = hf.format_report(info)
        self.assertIn("running: v0.9.1 (v2026.11.20) · cli says 4 commits behind", out)


if __name__ == "__main__":
    unittest.main()
