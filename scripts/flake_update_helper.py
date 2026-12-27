#!/usr/bin/env python3
"""Helpers for the nightly flake.lock update workflow.

Stdlib only. Never touches the network, git, or nix; the workflow invokes
this script around `nix flake lock` / `nix flake check`.

Subcommands:
  rolling-inputs    print rolling flake.nix input names, one per line
  pinned-inputs     print explicitly pinned input names
  skipped-inputs    print inputs that CI must not touch (e.g. private)
  classify-inputs   print JSON classification of all inputs
  build-issue       build a scrubbed intern fix-issue body from a log file
  issue-title       print the stable fix-issue title for a PR branch
  scan-todos        list `# TODO: remove when <url> is resolved` comments
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Dict, Iterable, List, Optional

# Inputs documented in flake.nix as deliberately pinned. They are preserved
# even if their URL heuristic below would otherwise treat them as rolling.
EXPLICIT_PINNED_INPUTS = frozenset({"nixpkgs-komai", "hermes-agent"})

# Inputs that CI cannot fetch or must never rewrite (private ssh inventory).
SKIPPED_INPUTS = frozenset({"private"})

TODO_RE = re.compile(
    r"#\s*TODO:\s*remove when\s+(https?://\S+)\s+is resolved\b"
)
TODO_PREFIX_RE = re.compile(r"#\s*TODO:\s*remove when")

COMMIT_RE = re.compile(r"^[0-9a-fA-F]{40}$")
VERSION_TAG_RE = re.compile(r"^v?\d+\.\d+(?:\.\d+)*(?:[-+][A-Za-z0-9._-]+)?$")

SKIP_DIRS = frozenset({".git", "__pycache__", "node_modules", ".direnv"})
SCAN_SUFFIXES = frozenset(
    {".nix", ".sh", ".py", ".fish", ".md", ".yml", ".yaml", ".txt"}
)

ISSUE_TITLE_PREFIX = "Nightly flake update failed on"


# ---------------------------------------------------------------------------
# Minimal Nix flake.nix input parser (braces + strings + comments aware)
# ---------------------------------------------------------------------------

def _scan_string(text: str, i: int) -> int:
    """Advance past a double-quoted string starting at text[i] == '"'."""
    i += 1
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == "\\":
            i += 2
            continue
        if ch == '"':
            return i + 1
        i += 1
    return i


def _skip_ws_comments(text: str, i: int, end: int) -> int:
    while i < end:
        ch = text[i]
        if ch in " \t\r\n":
            i += 1
        elif ch == "#":
            nl = text.find("\n", i)
            i = end if nl == -1 else nl + 1
        elif text.startswith("/*", i):
            close = text.find("*/", i + 2)
            i = end if close == -1 else close + 2
        else:
            break
    return i


def _find_matching_brace(text: str, open_idx: int) -> int:
    """Return index of the `}` matching text[open_idx] == '{', or -1."""
    depth = 0
    i = open_idx
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == '"':
            i = _scan_string(text, i)
            continue
        if ch == "#":
            nl = text.find("\n", i)
            i = n if nl == -1 else nl + 1
            continue
        if text.startswith("/*", i):
            close = text.find("*/", i + 2)
            i = n if close == -1 else close + 2
            continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def _scan_value_end(text: str, i: int, end: int) -> int:
    """Return index of the `;` ending an attr value starting at i."""
    depth = 0
    n = min(end, len(text))
    while i < n:
        ch = text[i]
        if ch == '"':
            i = _scan_string(text, i)
            continue
        if ch == "#":
            nl = text.find("\n", i)
            i = n if nl == -1 else nl + 1
            continue
        if text.startswith("/*", i):
            close = text.find("*/", i + 2)
            i = n if close == -1 else close + 2
            continue
        if ch in "{[(":
            depth += 1
        elif ch in "}])":
            if depth == 0:
                return i
            depth -= 1
        elif ch == ";" and depth == 0:
            return i
        i += 1
    return i


def _read_attr_name(text: str, i: int, end: int):
    """Read an attribute path (possibly dotted or quoted) at i."""
    n = min(end, len(text))
    parts: List[str] = []
    while i < n:
        while i < n and text[i] in " \t\r\n":
            i += 1
        if i < n and text[i] == '"':
            stop = _scan_string(text, i)
            parts.append(text[i + 1 : stop - 1])
            i = stop
        else:
            m = re.match(r"[A-Za-z_][A-Za-z0-9_'-]*", text[i:n])
            if not m:
                break
            parts.append(m.group(0))
            i += len(m.group(0))
        if i < n and text[i] == ".":
            i += 1
            continue
        break
    return ".".join(parts), i


def _extract_url(value: str) -> Optional[str]:
    m = re.search(r'\burl\s*=\s*"((?:[^"\\]|\\.)*)"', value)
    if m:
        return m.group(1)
    stripped = value.strip()
    if stripped.startswith('"') and stripped.endswith('"') and len(stripped) >= 2:
        return stripped[1:-1]
    return None


def parse_flake_inputs(flake_text: str) -> Dict[str, Dict[str, Optional[str]]]:
    """Parse top-level inputs from flake.nix text, preserving order."""
    m = re.search(r"\binputs\s*=\s*\{", flake_text)
    if not m:
        return {}
    open_idx = m.end() - 1
    close_idx = _find_matching_brace(flake_text, open_idx)
    if close_idx == -1:
        return {}

    inputs: Dict[str, Dict[str, Optional[str]]] = {}
    i = open_idx + 1
    end = close_idx
    while i < end:
        i = _skip_ws_comments(flake_text, i, end)
        if i >= end:
            break
        name, after_name = _read_attr_name(flake_text, i, end)
        if not name:
            i += 1
            continue
        j = _skip_ws_comments(flake_text, after_name, end)
        if j >= end or flake_text[j] != "=":
            # Not an attribute assignment; skip to the next entry boundary.
            i = j + 1
            continue
        val_start = _skip_ws_comments(flake_text, j + 1, end)
        semi = _scan_value_end(flake_text, val_start, end)
        value = flake_text[val_start:semi].strip()
        i = semi + 1 if semi < end else end

        # Support both `foo.url = "...";` and `foo = { url = "..."; ... };`
        if name.endswith(".url"):
            base = name[: -len(".url")]
            if base and "." not in base:
                inputs.setdefault(base, {"url": None, "raw": ""})
                url = _extract_url(value)
                if url:
                    inputs[base]["url"] = url
                inputs[base]["raw"] = (inputs[base]["raw"] or "") + value
        elif "." not in name:
            url = _extract_url(value) if name not in inputs else inputs[name].get("url")
            inputs.setdefault(name, {"url": None, "raw": ""})
            if url:
                inputs[name]["url"] = url
            inputs[name]["raw"] = value
        # Nested attrs like `foo.inputs...` are ignored for selection.
    return inputs


def _url_is_pinned(url: Optional[str]) -> bool:
    if not url:
        return True
    if url.startswith(("git+ssh:", "ssh:", "git+file:")):
        return True
    ref: Optional[str] = None
    for prefix in ("github:", "gitlab:", "sourcehut:"):
        if url.startswith(prefix):
            rest = url[len(prefix) :]
            parts = rest.split("/")
            if len(parts) >= 3:
                ref = "/".join(parts[2:])
            break
    if ref is None and "github.com/" in url:
        rest = url.split("github.com/", 1)[1]
        parts = rest.split("/")
        if len(parts) >= 3:
            ref = "/".join(parts[2:])
    if ref is None:
        return False
    ref = ref.split("?", 1)[0].split("#", 1)[0]
    if COMMIT_RE.match(ref):
        return True
    if VERSION_TAG_RE.match(ref):
        return True
    return False


def classify_flake_inputs(flake_text: str) -> Dict[str, List[str]]:
    """Split flake.nix inputs into rolling, pinned, and skipped lists."""
    inputs = parse_flake_inputs(flake_text)
    result: Dict[str, List[str]] = {"rolling": [], "pinned": [], "skipped": []}
    for name, meta in inputs.items():
        url = meta.get("url")
        if name in SKIPPED_INPUTS or (url and url.startswith(("git+ssh:", "ssh:"))):
            result["skipped"].append(name)
        elif name in EXPLICIT_PINNED_INPUTS or _url_is_pinned(url):
            result["pinned"].append(name)
        else:
            result["rolling"].append(name)
    return result


def select_rolling_inputs(flake_text: str) -> List[str]:
    """Return only rolling inputs; pinned and skipped inputs are excluded."""
    return classify_flake_inputs(flake_text)["rolling"]


def classify_flake_file(path: Path) -> Dict[str, List[str]]:
    return classify_flake_inputs(path.read_text(encoding="utf-8"))


# ---------------------------------------------------------------------------
# Log scrubbing and failure issue body
# ---------------------------------------------------------------------------

_REDACTIONS = [
    (
        re.compile(
            r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----",
            re.S,
        ),
        "[REDACTED_PRIVATE_KEY]",
    ),
    (re.compile(r"gh[pousr]_[A-Za-z0-9_]{10,}"), "[REDACTED_GITHUB_TOKEN]"),
    (re.compile(r"github_pat_[A-Za-z0-9_]{10,}"), "[REDACTED_GITHUB_TOKEN]"),
    (re.compile(r"AGE-SECRET-KEY-[A-Z0-9-]+"), "[REDACTED_AGE_KEY]"),
    (re.compile(r"sk-[A-Za-z0-9_-]{16,}"), "[REDACTED_API_KEY]"),
    (re.compile(r"xox[abepr]-[A-Za-z0-9-]{8,}"), "[REDACTED_SLACK_TOKEN]"),
    (re.compile(r"AKIA[0-9A-Z]{16}"), "[REDACTED_AWS_KEY]"),
    (
        re.compile(r"(?i)\b(Bearer)\s+[A-Za-z0-9._~+/=-]+"),
        r"\1 [REDACTED]",
    ),
    (
        re.compile(r"(https?://)([^/\s:@]+):([^/\s@]+)@"),
        r"\1[REDACTED]@",
    ),
    (
        re.compile(
            r"(?im)^([ \t]*(?:export[ \t]+)?[A-Za-z0-9_]*"
            r"(?:TOKEN|SECRET|PASSWORD|PASSWD|API_KEY|APIKEY|PRIVATE_KEY|AUTH)"
            r"[A-Za-z0-9_]*[ \t]*=[ \t]*).*$"
        ),
        r"\1[REDACTED]",
    ),
    (
        re.compile(
            r"(?i)\b(token|secret|password|passwd|api[_-]?key|auth(?:_token)?)"
            r"([ \t]*[=:][ \t]*)([^\s\"']+)"
        ),
        r"\1\2[REDACTED]",
    ),
    (re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b"), "[REDACTED_IP]"),
]


def scrub_log(text: str) -> str:
    """Remove secrets/tokens/credentials and IPs from a log string."""
    if not text:
        return ""
    out = text.replace("\r\n", "\n").replace("\r", "\n")
    for pattern, replacement in _REDACTIONS:
        out = pattern.sub(replacement, out)
    return out


def tail_text(text: str, tail_lines: int = 120, max_chars: int = 8000) -> str:
    """Return the last tail_lines lines, capped at max_chars characters."""
    lines = text.splitlines()
    if tail_lines > 0 and len(lines) > tail_lines:
        lines = lines[-tail_lines:]
        prefix = "... (earlier lines omitted) ...\n"
    else:
        prefix = ""
    joined = "\n".join(lines).rstrip()
    if max_chars > 0 and len(joined) > max_chars:
        joined = "... (truncated) ...\n" + joined[-max_chars:]
    return (prefix + joined).strip()


def issue_title(pr_branch: str) -> str:
    return f"{ISSUE_TITLE_PREFIX} {pr_branch}"


def build_failure_issue_body(
    pr_branch: str,
    run_url: str,
    log_text: str,
    pr_url: Optional[str] = None,
    tail_lines: int = 120,
    max_chars: int = 8000,
) -> str:
    """Build the markdown body for the intern:ready fix issue."""
    scrubbed_tail = tail_text(scrub_log(log_text), tail_lines, max_chars)
    if not scrubbed_tail:
        scrubbed_tail = "(log was empty)"
    pr_line = pr_url or "(not available)"
    return f"""<!-- dotfiles-flake-update-fix-hook -->
## Nightly flake update failed

The nightly `flake.lock` update check failed for the rolling flake-update PR.

- Failing PR branch: `{pr_branch}`
- Pull request: {pr_line}
- Workflow run: {run_url}

### Failing log tail (scrubbed)

~~~~text
{scrubbed_tail}
~~~~

## Instructions for the intern

1. Check out the failing flake-update PR branch and push fixes there (never `master`):
   ~~~~bash
   git fetch origin {pr_branch}
   git switch {pr_branch}
   ~~~~
2. Keep fixes minimal and re-verify until CI is green.
3. For any temporary workaround (such as a derivation override, patch, or temporary pin for a broken unstable package), add an inline comment in this exact format:
   `# TODO: remove when <upstream issue URL> is resolved`
4. Do not touch `hosts/ene.nix`, `hosts/kiss.nix`, or any secret files.

## Temporary workarounds

List every temporary workaround added for this PR using the exact comment format
`# TODO: remove when <upstream issue URL> is resolved`, with the real upstream
issue URL. Check them with:

~~~~bash
python3 scripts/flake_update_helper.py scan-todos
~~~~

## Verification

- `python3 -m unittest discover -s tests -v`
- `bash scripts/lint-scripts.sh`
- `nix flake check --no-build --no-write-lock-file --override-input private path:$PWD/modules/private`
"""


# ---------------------------------------------------------------------------
# TODO workaround scanner
# ---------------------------------------------------------------------------

def _iter_scan_files(paths: Iterable[Path]) -> Iterable[Path]:
    for raw in paths:
        path = Path(raw)
        if path.is_file():
            yield path
        elif path.is_dir():
            for child in sorted(path.rglob("*")):
                if not child.is_file():
                    continue
                if any(part in SKIP_DIRS for part in child.parts):
                    continue
                if child.suffix and child.suffix not in SCAN_SUFFIXES:
                    continue
                yield child


def scan_temporary_workarounds(
    paths: Iterable[Path],
) -> List[Dict[str, object]]:
    """Return valid `# TODO: remove when <url> is resolved` comments."""
    results: List[Dict[str, object]] = []
    seen = set()
    for path in _iter_scan_files(paths):
        try:
            resolved = path.resolve()
        except OSError:
            resolved = path
        if resolved in seen:
            continue
        seen.add(resolved)
        try:
            text = path.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        if "\x00" in text:
            continue
        for lineno, line in enumerate(text.splitlines(), start=1):
            m = TODO_RE.search(line)
            if not m:
                continue
            results.append(
                {
                    "file": str(path),
                    "line": lineno,
                    "url": m.group(1),
                    "comment": m.group(0),
                }
            )
    results.sort(key=lambda item: (str(item["file"]), int(item["line"])))
    return results


def scan_malformed_todos(paths: Iterable[Path]) -> List[Dict[str, object]]:
    """Return TODO-remove comments that do not match the required URL form."""
    results: List[Dict[str, object]] = []
    for path in _iter_scan_files(paths):
        try:
            text = path.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        if "\x00" in text:
            continue
        for lineno, line in enumerate(text.splitlines(), start=1):
            if TODO_PREFIX_RE.search(line) and not TODO_RE.search(line):
                results.append(
                    {"file": str(path), "line": lineno, "text": line.strip()}
                )
    return results


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def _load_classification(args: argparse.Namespace) -> Dict[str, List[str]]:
    return classify_flake_file(Path(args.flake))


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    for name, help_text in (
        ("rolling-inputs", "print rolling flake.nix inputs"),
        ("pinned-inputs", "print pinned flake.nix inputs"),
        ("skipped-inputs", "print skipped (non-CI) inputs"),
        ("classify-inputs", "print JSON input classification"),
    ):
        p = sub.add_parser(name, help=help_text)
        p.add_argument("--flake", default="flake.nix", help="path to flake.nix")
        p.set_defaults(command_name=name)

    p_issue = sub.add_parser("build-issue", help="build scrubbed issue body")
    p_issue.add_argument("--pr-branch", required=True)
    p_issue.add_argument("--run-url", required=True)
    p_issue.add_argument("--pr-url", default="")
    p_issue.add_argument("--log-file", default="-")
    p_issue.add_argument("--tail-lines", type=int, default=120)
    p_issue.add_argument("--max-chars", type=int, default=8000)

    p_title = sub.add_parser("issue-title", help="print stable fix-issue title")
    p_title.add_argument("--pr-branch", required=True)

    p_scan = sub.add_parser("scan-todos", help="list temporary workaround TODOs")
    p_scan.add_argument("paths", nargs="*", default=["."])
    p_scan.add_argument("--json", action="store_true", dest="as_json")
    p_scan.add_argument(
        "--strict",
        action="store_true",
        help="exit 1 if malformed `# TODO: remove when` comments exist",
    )

    args = parser.parse_args(argv)

    if args.command in (
        "rolling-inputs",
        "pinned-inputs",
        "skipped-inputs",
        "classify-inputs",
    ):
        classification = _load_classification(args)
        if args.command == "classify-inputs":
            print(json.dumps(classification, indent=2))
        elif args.command == "rolling-inputs":
            print("\n".join(classification["rolling"]))
        elif args.command == "pinned-inputs":
            print("\n".join(classification["pinned"]))
        else:
            print("\n".join(classification["skipped"]))
        return 0

    if args.command == "build-issue":
        if args.log_file == "-":
            log_text = sys.stdin.read()
        else:
            try:
                log_text = Path(args.log_file).read_text(
                    encoding="utf-8", errors="ignore"
                )
            except OSError:
                log_text = ""
        print(
            build_failure_issue_body(
                pr_branch=args.pr_branch,
                run_url=args.run_url,
                log_text=log_text,
                pr_url=args.pr_url or None,
                tail_lines=args.tail_lines,
                max_chars=args.max_chars,
            )
        )
        return 0

    if args.command == "issue-title":
        print(issue_title(args.pr_branch))
        return 0

    if args.command == "scan-todos":
        results = scan_temporary_workarounds([Path(p) for p in args.paths])
        malformed = scan_malformed_todos([Path(p) for p in args.paths])
        if args.as_json:
            print(
                json.dumps(
                    {"todos": results, "malformed": malformed}, indent=2
                )
            )
        else:
            for item in results:
                print(f"{item['file']}:{item['line']}: {item['comment']}")
            for item in malformed:
                print(
                    f"{item['file']}:{item['line']}: MALFORMED: {item['text']}",
                    file=sys.stderr,
                )
        if args.strict and malformed:
            return 1
        return 0

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
