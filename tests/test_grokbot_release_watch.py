"""Offline unit tests for the Grok Bot release watch wrapper script."""
from __future__ import annotations

import hashlib
import hmac
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCRIPT = (
    Path(__file__).resolve().parent.parent
    / "modules"
    / "services"
    / "grokbot-release-watch"
    / "grokbot-release-watch.py"
)


class _Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):  # keep test output quiet
        return

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length)
        self.server.requests.append(  # type: ignore[attr-defined]
            {
                "path": self.path,
                "headers": {k.lower(): v for k, v in self.headers.items()},
                "body": body,
            }
        )
        self.send_response(self.server.response_status)  # type: ignore[attr-defined]
        self.end_headers()
        self.wfile.write(b"ok")


class GrokbotReleaseWatchTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.state_dir = self.root / "state"

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        self.server.requests = []  # type: ignore[attr-defined]
        self.server.response_status = 204  # type: ignore[attr-defined]
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(self.server.shutdown)
        self.addCleanup(self.server.server_close)
        self.webhook_url = (
            f"http://127.0.0.1:{self.server.server_address[1]}/webhook"
        )

    def write_fixture(self, name: str, content: str) -> Path:
        path = self.root / name
        path.write_text(content, encoding="utf-8")
        return path

    def run_watch(self, fixture: Path, *, extra_args=None, secret=None):
        env = {
            "PATH": os.environ.get("PATH", ""),
            "STATE_DIR": str(self.state_dir),
            "GROKBOT_RELEASE_WEBHOOK_URL": self.webhook_url,
        }
        if secret is not None:
            env["GROKBOT_RELEASE_WEBHOOK_SECRET"] = secret
        args = [
            sys.executable,
            str(SCRIPT),
            "--state-dir",
            str(self.state_dir),
            "--from-file",
            str(fixture),
        ] + list(extra_args or [])
        return subprocess.run(args, env=env, capture_output=True, text=True)

    def state_text(self) -> str:
        return (self.state_dir / "last-version").read_text(encoding="utf-8").strip()

    def test_first_run_seeds_without_post(self):
        fixture = self.write_fixture("v1.txt", "1.0.0\n")
        result = self.run_watch(fixture)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.state_text(), "1.0.0")
        self.assertEqual(self.server.requests, [])

    def test_unchanged_version_triggers_no_post(self):
        fixture = self.write_fixture("v1.txt", "1.0.0\n")
        self.assertEqual(self.run_watch(fixture).returncode, 0)
        result = self.run_watch(fixture)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.server.requests, [])
        self.assertEqual(self.state_text(), "1.0.0")

    def test_changed_version_posts_once_and_updates_state(self):
        self.write_fixture("v1.txt", "1.0.0\n")
        self.assertEqual(self.run_watch(self.root / "v1.txt").returncode, 0)

        fixture = self.write_fixture(
            "v2.html",
            "<html><body><h1>Grok Bot 1.1.0</h1><p>older 1.0.0</p></body></html>",
        )
        result = self.run_watch(fixture, secret="top-secret")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.server.requests), 1)
        request = self.server.requests[0]
        payload = json.loads(request["body"].decode("utf-8"))
        self.assertEqual(payload["event"], "grokbot.release")
        self.assertEqual(payload["previous_version"], "1.0.0")
        self.assertEqual(payload["new_version"], "1.1.0")
        self.assertTrue(payload["detected_at"].endswith("Z"))
        self.assertEqual(
            request["headers"]["authorization"], "Bearer top-secret"
        )
        expected_sig = hmac.new(
            b"top-secret", request["body"], hashlib.sha256
        ).hexdigest()
        self.assertEqual(
            request["headers"]["x-grokbot-signature"],
            f"sha256={expected_sig}",
        )
        self.assertEqual(request["headers"]["content-type"], "application/json")
        self.assertEqual(self.state_text(), "1.1.0")

    def test_failed_post_leaves_state_unchanged(self):
        self.write_fixture("v1.txt", "1.0.0\n")
        self.assertEqual(self.run_watch(self.root / "v1.txt").returncode, 0)

        self.server.response_status = 500  # type: ignore[attr-defined]
        fixture = self.write_fixture("v2.txt", "1.2.0\n")
        result = self.run_watch(fixture)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.server.requests), 1)
        self.assertEqual(self.state_text(), "1.0.0")

    def test_dry_run_prints_payload_without_post_or_state_change(self):
        self.write_fixture("v1.txt", "1.0.0\n")
        self.assertEqual(self.run_watch(self.root / "v1.txt").returncode, 0)

        fixture = self.write_fixture("v2.txt", "1.3.0\n")
        result = self.run_watch(fixture, extra_args=["--dry-run"])
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["event"], "grokbot.release")
        self.assertEqual(payload["previous_version"], "1.0.0")
        self.assertEqual(payload["new_version"], "1.3.0")
        self.assertEqual(self.server.requests, [])
        self.assertEqual(self.state_text(), "1.0.0")

    def test_json_version_field_is_preferred(self):
        fixture = self.write_fixture(
            "release.json",
            json.dumps({"release": {"version": "2.4.1"}, "other": "9.9.9"}),
        )
        result = self.run_watch(fixture)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.state_text(), "2.4.1")


if __name__ == "__main__":
    unittest.main()
