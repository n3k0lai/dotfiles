#!/usr/bin/env bash
# Dependency-free syntax check for tracked shell and Python files.
# Skips paths that are not present as regular files (sparse checkouts).
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PYTHONPYCACHEPREFIX="$tmp/pycache"

checked=0
failed=0

fail() { # $1 = path, $2 = command output
  local line
  line=$(printf '%s\n' "$2" | grep -m1 -v '^[[:space:]]*$' || true)
  printf 'FAIL %s: %s\n' "$1" "$line"
  failed=$((failed + 1))
}

while IFS= read -r f; do
  [ -f "$f" ] || continue
  checked=$((checked + 1))
  if ! out=$(bash -n "$f" 2>&1); then
    fail "$f" "$out"
  fi
done < <(git ls-files '*.sh')

while IFS= read -r f; do
  [ -f "$f" ] || continue
  checked=$((checked + 1))
  if ! out=$(python3 -m py_compile "$f" 2>&1); then
    fail "$f" "$out"
  fi
done < <(git ls-files '*.py')

printf 'checked %d files, %d failed\n' "$checked" "$failed"
[ "$failed" -eq 0 ]
