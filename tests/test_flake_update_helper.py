import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "flake_update_helper.py"
WORKFLOW = ROOT / ".github" / "workflows" / "nightly-flake-update.yml"

spec = importlib.util.spec_from_file_location("flake_update_helper", SCRIPT)
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)


class FlakeInputSelectionTest(unittest.TestCase):
    def setUp(self):
        self.flake_text = (ROOT / "flake.nix").read_text(encoding="utf-8")
        self.classification = helper.classify_flake_inputs(self.flake_text)

    def test_rolling_inputs_include_fleet_branches(self):
        rolling = self.classification["rolling"]
        for name in ("nixpkgs", "nixpkgs-unstable", "home-manager"):
            self.assertIn(name, rolling)

    def test_pinned_inputs_are_not_bumped(self):
        rolling = self.classification["rolling"]
        pinned = self.classification["pinned"]
        self.assertNotIn("nixpkgs-komai", rolling)
        self.assertNotIn("hermes-agent", rolling)
        self.assertIn("nixpkgs-komai", pinned)
        self.assertIn("hermes-agent", pinned)
        self.assertEqual(
            helper.select_rolling_inputs(self.flake_text),
            rolling,
        )

    def test_private_input_is_skipped(self):
        self.assertIn("private", self.classification["skipped"])
        self.assertNotIn("private", self.classification["rolling"])
        self.assertNotIn("private", self.classification["pinned"])

    def test_single_rolling_input_selector_includes_only_rolling(self):
        rolling = helper.select_rolling_inputs(self.flake_text)
        self.assertEqual(len(rolling), len(set(rolling)))
        self.assertNotIn("nixpkgs-komai", rolling)
        self.assertNotIn("hermes-agent", rolling)

    def test_commit_and_version_tag_urls_are_pinned(self):
        fixture = """
        {
          inputs = {
            nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
            nixpkgs-komai.url = "github:NixOS/nixpkgs/0bb8272318b4ca41bf0edc6224df3e3e3046b70d";
            hermes-agent = {
              url = "github:NousResearch/hermes-agent/v2026.9.24";
            };
            pinned-tag.url = "github:example/project/v1.2.3";
            private.url = "git+ssh://git@github.com/example/private";
          };
        }
        """
        result = helper.classify_flake_inputs(fixture)
        self.assertEqual(result["rolling"], ["nixpkgs"])
        self.assertIn("nixpkgs-komai", result["pinned"])
        self.assertIn("hermes-agent", result["pinned"])
        self.assertIn("private", result["skipped"])

    def test_cli_rolling_inputs(self):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "rolling-inputs", "--flake", str(ROOT / "flake.nix")],
            capture_output=True,
            text=True,
            check=True,
        )
        names = result.stdout.split()
        self.assertIn("nixpkgs", names)
        self.assertNotIn("nixpkgs-komai", names)
        self.assertNotIn("hermes-agent", names)


class FailureIssueBodyTest(unittest.TestCase):
    def sample_log(self):
        return "\n".join(
            [
                "these derivations will be built:",
                "error: builder for '/nix/store/abc.drv' failed",
                "ghp_abcdefghijklmnopqrstuvwxyz0123456789",
                "AGE-SECRET-KEY-1ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789",
                "https://user:supersecret@github.com/n3k0lai/dotfiles",
                "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig",
                "NIX_TOKEN=verysecretvalue",
                "fetching from 192.168.1.50",
                "nixpkgs-unstable: evaluation failed because foo is broken",
            ]
        )

    def test_body_contains_required_fields_and_scrubbed_log(self):
        body = helper.build_failure_issue_body(
            pr_branch="auto/flake-update",
            run_url="https://github.com/n3k0lai/dotfiles/actions/runs/123",
            pr_url="https://github.com/n3k0lai/dotfiles/pull/99",
            log_text=self.sample_log(),
        )
        self.assertIn("auto/flake-update", body)
        self.assertIn("https://github.com/n3k0lai/dotfiles/actions/runs/123", body)
        self.assertIn("https://github.com/n3k0lai/dotfiles/pull/99", body)
        self.assertIn("evaluation failed because foo is broken", body)
        self.assertIn("## Verification", body)
        self.assertIn("python3 -m unittest discover -s tests -v", body)
        self.assertIn("# TODO: remove when <upstream issue URL> is resolved", body)
        self.assertIn("hosts/ene.nix", body)
        self.assertIn("hosts/kiss.nix", body)
        self.assertIn("secret files", body)
        self.assertIn("never `master`", body)

        self.assertNotIn("ghp_abcdefghijklmnopqrstuvwxyz0123456789", body)
        self.assertNotIn("AGE-SECRET-KEY-", body)
        self.assertNotIn("supersecret", body)
        self.assertNotIn("eyJhbGciOiJIUzI1NiJ9.payload.sig", body)
        self.assertNotIn("verysecretvalue", body)
        self.assertNotIn("192.168.1.50", body)
        self.assertIn("[REDACTED", body)

    def test_log_tail_is_truncated(self):
        log = "\n".join(f"line {i}" for i in range(1, 201))
        body = helper.build_failure_issue_body(
            pr_branch="auto/flake-update",
            run_url="https://example.invalid/run/1",
            log_text=log,
            tail_lines=20,
        )
        self.assertIn("line 200", body)
        self.assertNotIn("line 1\n", body)
        self.assertIn("earlier lines omitted", body)

    def test_cli_build_issue_reads_log_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "check.log"
            log.write_text("error: something broke\nNIX_SECRET=abc123\n", encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPT),
                    "build-issue",
                    "--pr-branch",
                    "auto/flake-update",
                    "--run-url",
                    "https://example.invalid/runs/7",
                    "--log-file",
                    str(log),
                ],
                capture_output=True,
                text=True,
                check=True,
            )
        self.assertIn("something broke", result.stdout)
        self.assertNotIn("abc123", result.stdout)
        self.assertIn("## Verification", result.stdout)

    def test_issue_title_is_stable(self):
        self.assertEqual(
            helper.issue_title("auto/flake-update"),
            "Nightly flake update failed on auto/flake-update",
        )


class TodoScannerTest(unittest.TestCase):
    def test_lists_only_well_formed_workarounds(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            nix_file = root / "override.nix"
            nix_file.write_text(
                "\n".join(
                    [
                        "# normal comment",
                        "# TODO: remove when https://github.com/NixOS/nixpkgs/issues/123 is resolved",
                        "  #TODO: remove when https://github.com/example/upstream/issues/9 is resolved",
                        "# TODO: remove when upstream fixes it",
                    ]
                ),
                encoding="utf-8",
            )
            found = helper.scan_temporary_workarounds([root])
            self.assertEqual(len(found), 2)
            self.assertEqual(found[0]["line"], 2)
            self.assertEqual(
                found[0]["url"],
                "https://github.com/NixOS/nixpkgs/issues/123",
            )
            self.assertEqual(found[1]["line"], 3)
            malformed = helper.scan_malformed_todos([root])
            self.assertEqual(len(malformed), 1)
            self.assertEqual(malformed[0]["line"], 4)

    def test_cli_scan_todos_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "workaround.nix").write_text(
                "# TODO: remove when https://github.com/example/repo/issues/1 is resolved\n",
                encoding="utf-8",
            )
            result = subprocess.run(
                [sys.executable, str(SCRIPT), "scan-todos", "--json", str(root)],
                capture_output=True,
                text=True,
                check=True,
            )
        self.assertIn("https://github.com/example/repo/issues/1", result.stdout)
        self.assertIn('"malformed": []', result.stdout)


class WorkflowTest(unittest.TestCase):
    def load_workflow(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        try:
            import yaml
        except ImportError:
            return None, text
        return yaml.safe_load(text), text

    def test_workflow_yaml_parses(self):
        data, text = self.load_workflow()
        if data is None:
            # Basic structure fallback when PyYAML is unavailable.
            self.assertIn('"on":', text)
            self.assertIn("schedule:", text)
            self.assertIn("workflow_dispatch:", text)
            self.assertIn("jobs:", text)
            return
        self.assertIsInstance(data, dict)
        # PyYAML (YAML 1.1) can keep quoted "on" as a string.
        triggers = data.get("on") or data.get(True)
        self.assertIsInstance(triggers, dict)
        self.assertIn("schedule", triggers)
        self.assertIn("workflow_dispatch", triggers)
        self.assertIn("cron", triggers["schedule"][0])
        self.assertIn("input", triggers["workflow_dispatch"]["inputs"])
        self.assertIn("jobs", data)
        perms = data.get("permissions", {})
        self.assertEqual(perms.get("contents"), "write")
        self.assertEqual(perms.get("pull-requests"), "write")
        self.assertEqual(perms.get("issues"), "write")

    def test_workflow_shell_snippets_pass_bash_n(self):
        data, text = self.load_workflow()
        if data is None:
            self.skipTest("PyYAML not installed; shell snippets checked separately")
        runs = []

        def collect(node):
            if isinstance(node, dict):
                for key, value in node.items():
                    if key == "run" and isinstance(value, str):
                        runs.append(value)
                    else:
                        collect(value)
            elif isinstance(node, list):
                for item in node:
                    collect(item)

        collect(data)
        self.assertGreaterEqual(len(runs), 4)
        for index, snippet in enumerate(runs):
            result = subprocess.run(
                ["bash", "-n"],
                input=snippet,
                capture_output=True,
                text=True,
            )
            self.assertEqual(
                result.returncode,
                0,
                f"run block #{index} failed bash -n:\n{result.stderr}\n{snippet}",
            )

    def test_workflow_policy_constraints(self):
        _, text = self.load_workflow()
        self.assertIn("cachix/install-nix-action", text)
        self.assertIn("nix flake check --no-build", text)
        self.assertIn("gh issue create", text)
        self.assertIn("gh issue comment", text)
        self.assertIn("--label \"intern:ready\"", text)
        self.assertIn("v3.4.1", text)
        self.assertIn("workflow_dispatch", text)
        self.assertIn("rolling-inputs", text)
        self.assertNotIn("nixos-rebuild", text)
        self.assertNotIn("gh pr merge", text)
        self.assertNotIn("--auto", text)
        self.assertNotIn("refs/heads/master", text)
        # Only the auto branch is pushed.
        self.assertIn("HEAD:refs/heads/$BRANCH", text)

    def test_workflow_has_no_expressions_in_run_blocks(self):
        data, text = self.load_workflow()
        if data is None:
            self.skipTest("PyYAML not installed")
        runs = []

        def collect(node):
            if isinstance(node, dict):
                for key, value in node.items():
                    if key == "run" and isinstance(value, str):
                        runs.append(value)
                    else:
                        collect(value)
            elif isinstance(node, list):
                for item in node:
                    collect(item)

        collect(data)
        for snippet in runs:
            self.assertNotIn("${{", snippet)


if __name__ == "__main__":
    unittest.main()
