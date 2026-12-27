#!/usr/bin/env python3
"""Watch Grok Bot Desktop changelog and fire a webhook on a new version.

Runs the changelog version check (optionally via an external
changelog-version.py), compares the newest version with
$STATE_DIR/last-version, and POSTs a JSON event only when the version
changes. State is updated only after a 2xx response.

Usage:
  grokbot-release-watch.py
  grokbot-release-watch.py --dry-run --from-file /path/to/changelog.html
"""
from __future__ import annotations

import argparse
import hashlib
import hmac
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

DEFAULT_STATE_DIR = "/var/lib/grokbot-release-watch"
DEFAULT_URLS = [
    "https://grok.com/product/bot/changelog",
    "https://grok.com/bot/changelog",
    "https://grok.com/changelog",
    "https://grok.com/product/bot/changelog.rss",
    "https://grok.com/product/bot/changelog.xml",
]
TIMEOUT_SECONDS = 20

# Version like 1.12.1 or 2026.10.25.0; avoid matching CSS/JS decimals.
VERSION_RE = re.compile(r"(?<![\w.])[vV]?(\d+(?:\.\d+){2,3})(?![\w.])")
BARE_VERSION_RE = re.compile(r"^[vV]?(\d+(?:\.\d+)+)$")


def log(message: str) -> None:
    sys.stderr.write(f"grokbot-release-watch: {message}\n")


def normalize_version(version: str) -> str:
    return version.strip().lstrip("vV")


def _version_key(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def extract_version(text: str) -> str | None:
    """Return the newest version found in changelog text, if any."""
    stripped = text.strip()
    m = BARE_VERSION_RE.match(stripped)
    if m:
        return normalize_version(m.group(1))

    # Prefer an explicit JSON "version" field when present.
    try:
        data = json.loads(stripped)
    except (ValueError, TypeError):
        data = None
    explicit = _json_version(data)
    if explicit:
        return explicit

    candidates: set[str] = set()
    for m in VERSION_RE.finditer(text):
        candidates.add(normalize_version(m.group(1)))
    if not candidates:
        return None
    return max(candidates, key=_version_key)


def _json_version(data: object) -> str | None:
    if isinstance(data, dict):
        for key, value in data.items():
            if key.lower() == "version" and isinstance(value, (str, int, float)):
                value_str = str(value)
                if BARE_VERSION_RE.match(value_str.strip()):
                    return normalize_version(value_str)
        for value in data.values():
            found = _json_version(value)
            if found:
                return found
    elif isinstance(data, list):
        for value in data:
            found = _json_version(value)
            if found:
                return found
    return None


def run_changelog_script(script_path: str) -> str | None:
    path = Path(script_path)
    if not path.is_file():
        log(f"changelog script not found: {script_path}")
        return None
    try:
        proc = subprocess.run(
            [sys.executable, str(path)],
            check=False,
            capture_output=True,
            text=True,
            timeout=TIMEOUT_SECONDS,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        log(f"changelog script failed: {exc}")
        return None
    if proc.returncode != 0:
        log(f"changelog script exited {proc.returncode}")
        return None
    version = extract_version(proc.stdout)
    if not version:
        log("changelog script produced no version")
    return version


def fetch_text(url: str) -> str:
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "grokbot-release-watch/1"},
    )
    with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
        return resp.read().decode("utf-8", errors="replace")


def fetch_version(script_path: str | None) -> str | None:
    script = script_path or os.environ.get("GROKBOT_CHANGELOG_VERSION_SCRIPT", "")
    if script:
        version = run_changelog_script(script)
        if version:
            return version

    urls_env = os.environ.get("GROKBOT_CHANGELOG_URLS", "")
    urls = [u for u in re.split(r"[\s,]+", urls_env) if u] or DEFAULT_URLS
    for url in urls:
        try:
            version = extract_version(fetch_text(url))
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            log(f"fetch failed for {url}: {exc}")
            continue
        if version:
            return version
        log(f"no version found at {url}")
    return None


def read_last_version(state_file: Path) -> str | None:
    try:
        value = state_file.read_text(encoding="utf-8").strip()
    except FileNotFoundError:
        return None
    except OSError as exc:
        log(f"cannot read {state_file}: {exc}")
        return None
    value = normalize_version(value)
    return value or None


def write_last_version(state_file: Path, version: str) -> None:
    state_file.parent.mkdir(parents=True, exist_ok=True)
    tmp = state_file.with_name(f".{state_file.name}.{os.getpid()}.tmp")
    tmp.write_text(f"{version}\n", encoding="utf-8")
    os.chmod(tmp, 0o644)
    os.replace(tmp, state_file)


def build_payload(previous: str, current: str) -> dict[str, str]:
    detected_at = (
        datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
    )
    return {
        "event": "grokbot.release",
        "previous_version": previous,
        "new_version": current,
        "detected_at": detected_at,
    }


def post_webhook(url: str, secret: str, payload: dict[str, str]) -> bool:
    body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    headers = {
        "Content-Type": "application/json",
        "User-Agent": "grokbot-release-watch/1",
        "X-Grokbot-Event": payload["event"],
    }
    if secret:
        headers["Authorization"] = f"Bearer {secret}"
        signature = hmac.new(secret.encode("utf-8"), body, hashlib.sha256).hexdigest()
        headers["X-Grokbot-Signature"] = f"sha256={signature}"

    req = urllib.request.Request(url, data=body, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
            status = resp.status
            if 200 <= status < 300:
                return True
            log(f"webhook returned HTTP {status}; state not updated")
            return False
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")[:300]
        log(f"webhook returned HTTP {exc.code}: {detail}")
        return False
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        log(f"webhook request failed: {exc}")
        return False


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--state-dir",
        default=os.environ.get("STATE_DIR", DEFAULT_STATE_DIR),
        help="Directory containing last-version",
    )
    parser.add_argument(
        "--from-file",
        help="Read changelog content from a local file instead of the network",
    )
    parser.add_argument(
        "--changelog-script",
        default=os.environ.get("GROKBOT_CHANGELOG_VERSION_SCRIPT"),
        help="Optional changelog-version.py to run before network fallback",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print the payload and do not POST or update state",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    state_dir = Path(args.state_dir)
    state_file = state_dir / "last-version"

    if args.from_file:
        try:
            content = Path(args.from_file).read_text(encoding="utf-8", errors="replace")
        except OSError as exc:
            log(f"cannot read --from-file {args.from_file}: {exc}")
            return 1
        version = extract_version(content)
    else:
        version = fetch_version(args.changelog_script)

    if not version:
        log("could not determine newest Grok Bot Desktop version")
        return 1

    previous = read_last_version(state_file)
    if previous is None:
        if args.dry_run:
            log(f"dry-run: first run would seed last-version={version}")
            return 0
        write_last_version(state_file, version)
        log(f"seeded last-version={version}")
        return 0

    if previous == version:
        log(f"version unchanged: {version}")
        return 0

    payload = build_payload(previous, version)
    if args.dry_run:
        sys.stdout.write(json.dumps(payload, separators=(",", ":")) + "\n")
        log(f"dry-run: would notify {previous} -> {version}")
        return 0

    url = os.environ.get("GROKBOT_RELEASE_WEBHOOK_URL", "").strip()
    if not url:
        log("GROKBOT_RELEASE_WEBHOOK_URL is not set; cannot notify")
        return 1

    secret = os.environ.get("GROKBOT_RELEASE_WEBHOOK_SECRET", "").strip()
    if not post_webhook(url, secret, payload):
        return 1

    write_last_version(state_file, version)
    log(f"notified {previous} -> {version}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
