"""Offline unit tests for the SuperGrok weekly bucket math.

``usage_lib.py`` is shared by the Hermes usage client and the Rook API, so it is
imported here by path. Every test stays on the standard library and inside a
temporary directory: ``HERMES_HOME`` is redirected before any test runs, and the
sqlite fixtures are built in memory from the columns the SQL in
``usage_lib.py`` reads.
"""
from __future__ import annotations

import json
import os
import shutil
import sqlite3
import sys
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock
from zoneinfo import ZoneInfo

_REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(_REPO_ROOT / "modules" / "servers" / "supergrok-usage-api"))

import usage_lib  # noqa: E402  (imported after the sys.path tweak above)

ET = ZoneInfo("America/New_York")

# Redirect the home lookup at import time too, so an accidental default
# argument can never reach a real ~/.hermes.
_HERMES_HOME = Path(tempfile.mkdtemp(prefix="usage-lib-hermes-"))
os.environ["HERMES_HOME"] = str(_HERMES_HOME)

# Made-up rows: sessions(id, source) and the usage columns sum_week() SELECTs.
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


def tearDownModule() -> None:
    shutil.rmtree(_HERMES_HOME, ignore_errors=True)


def _create_schema(conn: sqlite3.Connection) -> None:
    conn.executescript(_SCHEMA)


def _insert_rows(conn: sqlite3.Connection, rows) -> None:
    """rows: (session_id, source, first_seen, duration, calls, in, out, cache, reason)."""
    seen: dict[str, str | None] = {}
    for session_id, source, first_seen, duration, calls, inp, out, cache, reason in rows:
        if session_id not in seen:
            seen[session_id] = source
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


def _fixture_rows():
    """A handful of made-up sessions around the default reset moment."""
    reset = usage_lib.DEFAULT_RESET_NEXT
    w0_start = reset - timedelta(days=7)
    w1_start = reset - timedelta(days=14)
    rows = [
        # Two short sessions inside W0, one of them sharing its session id.
        ("s-alpha", "cli", w0_start + timedelta(hours=3), timedelta(minutes=10), 5, 1000, 200, 50, 10),
        ("s-alpha", "cli", w0_start + timedelta(days=1, hours=5), timedelta(minutes=2), 2, 300, 40, 0, 0),
        # One session in the previous window.
        ("s-beta", "api", w1_start + timedelta(hours=2), timedelta(minutes=1), 1, 111, 22, 7, 3),
        # No matching sessions row -> source coalesces to "(unknown)".
        ("s-gamma", None, w0_start + timedelta(days=2), timedelta(seconds=30), 3, 60, 9, 1, 2),
        # Long-lived: first_seen is inside W0 but the duration excludes it.
        ("s-delta", "cli", w0_start + timedelta(hours=1), timedelta(days=4), 9, 900, 90, 9, 9),
        # Starts after the reset, so it belongs to no window.
        ("s-epsilon", "api", reset + timedelta(days=2), timedelta(seconds=10), 4, 400, 40, 4, 4),
        # Starts well before every window.
        ("s-zeta", "api", reset - timedelta(days=120), timedelta(seconds=10), 6, 600, 60, 6, 6),
    ]
    return rows


class _KeepOpenConnection:
    """Delegates to an in-memory connection but ignores close().

    build_weekly_payload() opens (and finally closes) its own read-only
    connection, so the shared in-memory connection must survive that call.
    """

    def __init__(self, conn: sqlite3.Connection) -> None:
        self._conn = conn

    def execute(self, *args, **kwargs):
        return self._conn.execute(*args, **kwargs)

    def close(self) -> None:
        pass


class _TempHomeTest(unittest.TestCase):
    """Gives each test a throwaway HERMES_HOME below a temporary directory."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory(prefix="usage-lib-test-")
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.hermes = self.tmp / "hermes"
        self.hermes.mkdir()
        patcher = mock.patch.dict(os.environ, {"HERMES_HOME": str(self.hermes)})
        patcher.start()
        self.addCleanup(patcher.stop)


class _DbTest(_TempHomeTest):
    """Holds one in-memory database with the schema and fixture rows loaded."""

    def setUp(self) -> None:
        super().setUp()
        self.conn = sqlite3.connect(":memory:")
        self.addCleanup(self.conn.close)
        _create_schema(self.conn)
        _insert_rows(self.conn, _fixture_rows())


class HomeTests(_TempHomeTest):
    def test_hermes_home_follows_environment(self) -> None:
        self.assertEqual(usage_lib.hermes_home(), self.hermes)
        self.assertEqual(usage_lib.default_state_db(), self.hermes / "state.db")

    def test_default_meta_dir_is_below_hermes_home(self) -> None:
        meta_dir = self.hermes / "workspace" / "vault" / "Meta" / "supergrok"
        meta_dir.mkdir(parents=True)
        (meta_dir / "coefficient-history.jsonl").write_text(
            json.dumps({"reset_next": "2026-09-01T12:00:00-04:00"}) + "\n"
        )
        self.assertEqual(
            usage_lib.load_reset_next(),
            datetime(2026, 9, 1, 12, 0, tzinfo=ET),
        )


class LoadResetNextTests(_TempHomeTest):
    def _history(self, lines) -> Path:
        meta_dir = self.tmp / "meta"
        meta_dir.mkdir(exist_ok=True)
        (meta_dir / "coefficient-history.jsonl").write_text(
            "".join(json.dumps(line) + "\n" for line in lines)
        )
        return meta_dir

    def test_returns_reset_next_from_last_line(self) -> None:
        meta_dir = self._history(
            [
                {"reset_next": "2026-07-01T12:00:00-04:00", "coefficient": 1.0},
                {"reset_next": "2026-08-01T12:00:00-04:00", "coefficient": 1.5},
                {"reset_next": "2026-09-15T09:30:00-04:00", "coefficient": 2.0},
            ]
        )
        self.assertEqual(
            usage_lib.load_reset_next(meta_dir),
            datetime(2026, 9, 15, 9, 30, tzinfo=ET),
        )

    def test_last_line_wins_and_blank_lines_are_skipped(self) -> None:
        meta_dir = self.tmp / "meta"
        meta_dir.mkdir()
        (meta_dir / "coefficient-history.jsonl").write_text(
            json.dumps({"reset_next": "2026-07-01T12:00:00-04:00"})
            + "\n\n   \n"
            + json.dumps({"reset_next": "2026-09-15T09:30:00-04:00"})
            + "\n\n"
        )
        self.assertEqual(
            usage_lib.load_reset_next(meta_dir),
            datetime(2026, 9, 15, 9, 30, tzinfo=ET),
        )

    def test_naive_timestamp_is_read_as_new_york_time(self) -> None:
        meta_dir = self._history([{"reset_next": "2026-09-15T09:30:00"}])
        reset = usage_lib.load_reset_next(meta_dir)
        self.assertIsNotNone(reset.tzinfo)
        self.assertEqual(reset, datetime(2026, 9, 15, 9, 30, tzinfo=ET))
        self.assertEqual(reset.utcoffset(), timedelta(hours=-4))
        self.assertEqual(reset.astimezone(ZoneInfo("UTC")).hour, 13)

    def test_missing_file_falls_back_to_default(self) -> None:
        meta_dir = self.tmp / "no-such-dir"
        self.assertEqual(usage_lib.load_reset_next(meta_dir), usage_lib.DEFAULT_RESET_NEXT)

    def test_line_without_reset_next_falls_back_to_default(self) -> None:
        meta_dir = self._history([{"coefficient": 1.0}])
        self.assertEqual(usage_lib.load_reset_next(meta_dir), usage_lib.DEFAULT_RESET_NEXT)


class WeekBoundsTests(unittest.TestCase):
    def test_four_weeks_are_contiguous_and_labelled(self) -> None:
        reset = datetime(2026, 8, 10, 12, 7, tzinfo=ET)
        bounds = usage_lib.week_bounds(reset, 4)

        self.assertEqual([label for label, _, _ in bounds], ["W-3", "W-2", "W-1", "W0"])
        self.assertEqual(bounds[-1][2], reset)
        self.assertEqual(bounds[0][1], reset - timedelta(days=28))
        for _label, start, end in bounds:
            self.assertEqual(end - start, timedelta(days=7))
        for earlier, later in zip(bounds, bounds[1:]):
            self.assertEqual(earlier[2], later[1])

    def test_single_week_ends_at_reset_next(self) -> None:
        reset = datetime(2026, 8, 10, 12, 7, tzinfo=ET)
        bounds = usage_lib.week_bounds(reset, 1)
        self.assertEqual(
            bounds,
            [("W0", reset - timedelta(days=7), reset)],
        )

    def test_default_is_four_weeks(self) -> None:
        reset = usage_lib.DEFAULT_RESET_NEXT
        self.assertEqual(len(usage_lib.week_bounds(reset)), 4)


class SumWeekTests(_DbTest):
    def test_w0_sums_skip_long_lived_and_out_of_window_rows(self) -> None:
        _label, start, end = usage_lib.week_bounds(usage_lib.DEFAULT_RESET_NEXT, 1)[0]
        totals = usage_lib.sum_week(self.conn, start.timestamp(), end.timestamp())

        self.assertEqual(
            totals,
            {
                "api_calls": 10,
                "input_tokens": 1360,
                "output_tokens": 249,
                "input_plus_output_tokens": 1609,
                "cache_read_tokens": 51,
                "reasoning_tokens": 12,
                "rows": 3,
                "sessions": 2,
                "by_source": {
                    "cli": {
                        "api_calls": 7,
                        "input_tokens": 1300,
                        "output_tokens": 240,
                        "input_plus_output_tokens": 1540,
                        "sessions": 1,
                    },
                    "(unknown)": {
                        "api_calls": 3,
                        "input_tokens": 60,
                        "output_tokens": 9,
                        "input_plus_output_tokens": 69,
                        "sessions": 1,
                    },
                },
            },
        )

    def test_previous_week_only_sees_its_own_row(self) -> None:
        _label, start, end = usage_lib.week_bounds(usage_lib.DEFAULT_RESET_NEXT, 2)[0]
        totals = usage_lib.sum_week(self.conn, start.timestamp(), end.timestamp())

        self.assertEqual(totals["api_calls"], 1)
        self.assertEqual(totals["input_tokens"], 111)
        self.assertEqual(totals["output_tokens"], 22)
        self.assertEqual(totals["cache_read_tokens"], 7)
        self.assertEqual(totals["reasoning_tokens"], 3)
        self.assertEqual(totals["rows"], 1)
        self.assertEqual(totals["sessions"], 1)
        self.assertEqual(
            totals["by_source"],
            {
                "api": {
                    "api_calls": 1,
                    "input_tokens": 111,
                    "output_tokens": 22,
                    "input_plus_output_tokens": 133,
                    "sessions": 1,
                }
            },
        )

    def test_empty_window_returns_zeros(self) -> None:
        start = usage_lib.DEFAULT_RESET_NEXT - timedelta(days=365)
        totals = usage_lib.sum_week(self.conn, start.timestamp(), (start + timedelta(days=7)).timestamp())
        self.assertEqual(totals["api_calls"], 0)
        self.assertEqual(totals["input_plus_output_tokens"], 0)
        self.assertEqual(totals["rows"], 0)
        self.assertEqual(totals["sessions"], 0)
        self.assertEqual(totals["by_source"], {})

    def test_window_is_half_open(self) -> None:
        reset = datetime(2026, 8, 10, 12, 7, tzinfo=ET)
        start, end = reset - timedelta(days=7), reset
        conn = sqlite3.connect(":memory:")
        self.addCleanup(conn.close)
        _create_schema(conn)
        _insert_rows(
            conn,
            [
                ("s-start", "cli", start, timedelta(seconds=5), 1, 10, 1, 0, 0),
                ("s-end", "cli", end, timedelta(seconds=5), 2, 20, 2, 0, 0),
            ],
        )
        totals = usage_lib.sum_week(conn, start.timestamp(), end.timestamp())
        self.assertEqual(totals["api_calls"], 1)
        self.assertEqual(totals["rows"], 1)
        self.assertEqual(sorted(totals["by_source"]), ["cli"])


class BuildWeeklyPayloadTests(_DbTest):
    def _payload(self, **kwargs):
        # build_weekly_payload() connects read-only to a file path, so the test
        # hands it a placeholder path and serves the in-memory database instead.
        placeholder = self.tmp / "state.db"
        placeholder.touch()
        with mock.patch.object(
            usage_lib.sqlite3, "connect", return_value=_KeepOpenConnection(self.conn)
        ):
            return usage_lib.build_weekly_payload(
                host="test-host", db_path=placeholder, **kwargs
            )

    def test_payload_shape_and_scalar_fields(self) -> None:
        reset = usage_lib.DEFAULT_RESET_NEXT
        payload = self._payload(reset_next=reset, weeks=4)

        self.assertEqual(
            set(payload),
            {
                "schema_version",
                "host",
                "generated_at",
                "reset_last",
                "reset_next",
                "method",
                "weeks",
            },
        )
        self.assertEqual(payload["schema_version"], usage_lib.SCHEMA_VERSION)
        self.assertEqual(payload["schema_version"], 1)
        self.assertEqual(payload["host"], "test-host")
        self.assertEqual(payload["reset_next"], reset.isoformat())
        self.assertEqual(payload["reset_last"], (reset - timedelta(days=7)).isoformat())
        generated_at = datetime.fromisoformat(payload["generated_at"])
        # America/New_York is UTC-4 in summer and UTC-5 in winter.
        self.assertIn(generated_at.utcoffset(), {timedelta(hours=-4), timedelta(hours=-5)})
        self.assertIn("first_seen", payload["method"])

    def test_weeks_carry_bounds_and_sums(self) -> None:
        reset = usage_lib.DEFAULT_RESET_NEXT
        payload = self._payload(reset_next=reset, weeks=4)
        weeks = payload["weeks"]

        self.assertEqual([w["bucket"] for w in weeks], ["W-3", "W-2", "W-1", "W0"])
        self.assertEqual(weeks[-1]["end"], reset.isoformat())
        self.assertEqual(weeks[-1]["start"], payload["reset_last"])
        self.assertEqual(
            set(weeks[0]),
            {
                "bucket",
                "start",
                "end",
                "kind",
                "api_calls",
                "input_tokens",
                "output_tokens",
                "input_plus_output_tokens",
                "cache_read_tokens",
                "reasoning_tokens",
                "rows",
                "sessions",
                "by_source",
            },
        )

        w0, w1 = weeks[-1], weeks[-2]
        self.assertEqual(w0["api_calls"], 10)
        self.assertEqual(w0["input_tokens"], 1360)
        self.assertEqual(w0["output_tokens"], 249)
        self.assertEqual(w0["input_plus_output_tokens"], 1609)
        self.assertEqual(w0["cache_read_tokens"], 51)
        self.assertEqual(w0["reasoning_tokens"], 12)
        self.assertEqual(w0["rows"], 3)
        self.assertEqual(w0["sessions"], 2)
        self.assertEqual(sorted(w0["by_source"]), ["(unknown)", "cli"])

        self.assertEqual(w1["api_calls"], 1)
        self.assertEqual(w1["input_tokens"], 111)
        self.assertEqual(sorted(w1["by_source"]), ["api"])

        for empty in weeks[:2]:
            self.assertEqual(empty["api_calls"], 0)
            self.assertEqual(empty["by_source"], {})

    def test_finished_week_is_full_and_running_week_is_partial(self) -> None:
        payload = self._payload(
            reset_next=usage_lib.DEFAULT_RESET_NEXT,
            weeks=2,
        )
        self.assertEqual([w["kind"] for w in payload["weeks"]], ["full", "full"])

        # A reset_next in the future means W0 is still being collected.
        payload = self._payload(
            reset_next=datetime.now(ET) + timedelta(days=1),
            weeks=2,
        )
        self.assertEqual([w["kind"] for w in payload["weeks"]], ["full", "partial"])

    def test_week_count_is_clamped(self) -> None:
        self.assertEqual(len(self._payload(weeks=0)["weeks"]), 1)
        self.assertEqual(len(self._payload(weeks=99)["weeks"]), 8)

    def test_missing_state_db_raises(self) -> None:
        with self.assertRaises(FileNotFoundError):
            usage_lib.build_weekly_payload(host="test-host", db_path=self.tmp / "absent.db")


if __name__ == "__main__":
    unittest.main()
