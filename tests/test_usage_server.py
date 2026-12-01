"""Offline HTTP tests for the SuperGrok weekly usage server.

``server.py`` is a script rather than a package module, so it is loaded by path
with importlib. Every test drives the real ``Handler`` through a short-lived
``ThreadingHTTPServer`` bound to 127.0.0.1 on an ephemeral port. Environment
variables point at a throwaway sqlite state db with made-up rows, so no real
Hermes home or usage data is read.
"""
from __future__ import annotations

import importlib.util
import json
import os
import sqlite3
import tempfile
import threading
import unittest
from datetime import datetime, timedelta
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import urlopen
from zoneinfo import ZoneInfo

_REPO_ROOT = Path(__file__).resolve().parents[1]
_SERVER_PATH = _REPO_ROOT / "modules" / "servers" / "supergrok-usage-api" / "server.py"

ET = ZoneInfo("America/New_York")
# Made-up reset moment; the sqlite rows below sit inside its W0 window.
_RESET_NEXT = datetime(2026, 8, 10, 12, 7, tzinfo=ET)
_MADE_UP_HOST = "usage-test-host.invalid"

_SCHEMA = """
CREATE TABLE sessions (
    id TEXT PRIMARY KEY,
    source TEXT
);
CREATE TABLE session_model_usage (
    session_id TEXT,
    first_seen REAL,
    last_seen REAL,
    api_call_count INTEGER,
    input_tokens INTEGER,
    output_tokens INTEGER,
    cache_read_tokens INTEGER,
    reasoning_tokens INTEGER
);
"""


def _load_server():
    spec = importlib.util.spec_from_file_location("supergrok_usage_server", _SERVER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load {_SERVER_PATH}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


server = _load_server()


def _create_state_db(path: Path) -> None:
    """Build a temp-file state db with two made-up sessions in W0."""
    w0_start = _RESET_NEXT - timedelta(days=7)
    rows = [
        # (session_id, source, first_seen, duration, calls, in, out, cache, reason)
        ("s-fake-one", "cli", w0_start + timedelta(hours=1), timedelta(minutes=5), 3, 40, 8, 2, 1),
        ("s-fake-two", "api", w0_start + timedelta(days=2), timedelta(minutes=10), 1, 5, 2, 0, 0),
    ]
    conn = sqlite3.connect(path)
    try:
        conn.executescript(_SCHEMA)
        for session_id, source, first_seen, duration, calls, inp, out, cache, reason in rows:
            conn.execute(
                "INSERT INTO sessions (id, source) VALUES (?, ?)", (session_id, source)
            )
            conn.execute(
                """
                INSERT INTO session_model_usage (
                    session_id, first_seen, last_seen, api_call_count,
                    input_tokens, output_tokens, cache_read_tokens, reasoning_tokens
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    session_id,
                    first_seen.timestamp(),
                    (first_seen + duration).timestamp(),
                    calls,
                    inp,
                    out,
                    cache,
                    reason,
                ),
            )
        conn.commit()
    finally:
        conn.close()


class _ServerTest(unittest.TestCase):
    """Runs the handler on a localhost ephemeral port with temp env values."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory(prefix="usage-server-test-")
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

        self.db = self.tmp / "state.db"
        _create_state_db(self.db)

        env = {
            "HERMES_HOME": str(self.tmp / "hermes"),
            "HERMES_STATE_DB": str(self.db),
            "SUPERGROK_STATE_DB": str(self.tmp / "unused-state.db"),
            "SUPERGROK_USAGE_HOST": _MADE_UP_HOST,
        }
        patcher = mock.patch.dict(os.environ, env)
        patcher.start()
        self.addCleanup(patcher.stop)

        # Keep the per-request access log out of the test output.
        log_patcher = mock.patch.object(server.Handler, "log_message")
        log_patcher.start()
        self.addCleanup(log_patcher.stop)

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        self.addCleanup(self.httpd.server_close)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self._stop_server)
        self.port = self.httpd.server_address[1]

    def _stop_server(self) -> None:
        self.httpd.shutdown()
        self.thread.join(timeout=5)
        self.assertTrue(not self.thread.is_alive(), "server thread did not stop")

    def _get(self, path: str) -> tuple[int, dict]:
        url = f"http://127.0.0.1:{self.port}{path}"
        try:
            with urlopen(url, timeout=5) as response:
                return response.status, json.loads(response.read())
        except HTTPError as exc:
            try:
                return exc.code, json.loads(exc.read())
            finally:
                exc.close()


class HealthTests(_ServerTest):
    def test_health_endpoints(self) -> None:
        for path in ("/health", "/v1/health"):
            with self.subTest(path=path):
                status, body = self._get(path)
                self.assertEqual(status, 200)
                self.assertEqual(
                    body, {"ok": True, "service": "supergrok-usage-api"}
                )


class RoutingTests(_ServerTest):
    def test_unknown_path_returns_not_found(self) -> None:
        status, body = self._get("/v1/usage/daily")
        self.assertEqual(status, 404)
        self.assertEqual(body["error"], "not_found")
        self.assertEqual(body["path"], "/v1/usage/daily")

    def test_invalid_weeks_is_rejected(self) -> None:
        status, body = self._get("/v1/usage/weekly?weeks=many")
        self.assertEqual(status, 400)
        self.assertEqual(body["error"], "invalid_weeks")

    def test_invalid_reset_next_is_rejected(self) -> None:
        status, body = self._get("/v1/usage/weekly?reset_next=yesterday")
        self.assertEqual(status, 400)
        self.assertEqual(body["error"], "invalid_reset_next")
        self.assertIn("detail", body)

    def test_missing_state_db_returns_503(self) -> None:
        env = {
            "HERMES_STATE_DB": str(self.tmp / "absent.db"),
            "SUPERGROK_STATE_DB": str(self.tmp / "also-absent.db"),
        }
        with mock.patch.dict(os.environ, env):
            status, body = self._get("/v1/usage/weekly")
        self.assertEqual(status, 503)
        self.assertEqual(body["error"], "state_db_missing")
        self.assertIn("detail", body)


class WeeklyUsageTests(_ServerTest):
    def _weekly(self, **params) -> tuple[int, dict]:
        query = urlencode({"reset_next": _RESET_NEXT.isoformat(), **params})
        return self._get(f"/v1/usage/weekly?{query}")

    def test_payload_shape_and_made_up_sums(self) -> None:
        status, payload = self._weekly(weeks="2")
        self.assertEqual(status, 200)
        self.assertEqual(payload["schema_version"], 1)
        self.assertEqual(payload["host"], _MADE_UP_HOST)
        self.assertEqual([w["bucket"] for w in payload["weeks"]], ["W-1", "W0"])

        w0 = payload["weeks"][-1]
        self.assertEqual(w0["start"], (_RESET_NEXT - timedelta(days=7)).isoformat())
        self.assertEqual(w0["end"], _RESET_NEXT.isoformat())
        self.assertEqual(w0["api_calls"], 4)
        self.assertEqual(w0["rows"], 2)
        self.assertEqual(w0["sessions"], 2)
        self.assertEqual(sorted(w0["by_source"]), ["api", "cli"])

        empty = payload["weeks"][0]
        self.assertEqual(empty["api_calls"], 0)
        self.assertEqual(empty["by_source"], {})

    def test_default_week_count(self) -> None:
        status, payload = self._weekly()
        self.assertEqual(status, 200)
        self.assertEqual(len(payload["weeks"]), 4)
        self.assertEqual(payload["weeks"][-1]["bucket"], "W0")


if __name__ == "__main__":
    unittest.main()
