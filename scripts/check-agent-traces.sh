#!/usr/bin/env bash
# Report words in the public tree that would name a specific agent program.
#
# The word list and the allowed leftovers live in the private input
# (dotfiles-private: agents/trace-patterns.txt, agents/trace-allow.txt), so
# this script names nothing itself. docs/agents.md explains the phases.
#
# Usage: scripts/check-agent-traces.sh [path-to-dotfiles-private]
#        (or set DOTFILES_PRIVATE). Exit 0 when every hit is allowed,
#        1 when something is unexplained, 2 when the lists are missing.
set -euo pipefail

priv="${1:-${DOTFILES_PRIVATE:-../dotfiles-private}}"
patterns="$priv/agents/trace-patterns.txt"
allow="$priv/agents/trace-allow.txt"
[[ -r $patterns && -r $allow ]] || { echo "missing $patterns or $allow" >&2; exit 2; }

cd "$(git rev-parse --show-toplevel)"

# allow file: <glob><TAB><phase><TAB><reason>; '#' starts a comment
globs=(); phases=()
while IFS=$'\t' read -r glob phase _reason; do
  [[ -z $glob || $glob == \#* ]] && continue
  globs+=("$glob"); phases+=("$phase")
done < "$allow"

phase_of() {
  local f=$1 i
  for i in "${!globs[@]}"; do
    # shellcheck disable=SC2053
    [[ $f == ${globs[$i]} ]] && { echo "${phases[$i]}"; return; }
  done
  echo ""
}

declare -A lines_by_phase=() files_by_phase=()
total_files=0 total_lines=0 bad=0

# content hits
while IFS=: read -r f n; do
  total_files=$((total_files + 1)); total_lines=$((total_lines + n))
  p=$(phase_of "$f")
  if [[ -z $p ]]; then
    echo "UNEXPLAINED content: $f ($n lines)"; bad=$((bad + 1)); p=unexplained
  fi
  lines_by_phase[$p]=$(( ${lines_by_phase[$p]:-0} + n ))
  files_by_phase[$p]=$(( ${files_by_phase[$p]:-0} + 1 ))
done < <(git ls-files -z | xargs -0 rg -i -c -f "$patterns" -- 2>/dev/null || true)

# path names
name_hits=0
while read -r f; do
  [[ -z $f ]] && continue
  name_hits=$((name_hits + 1))
  if [[ -z $(phase_of "$f") ]]; then echo "UNEXPLAINED path: $f"; bad=$((bad + 1)); fi
done < <(git ls-files | rg -i -f "$patterns" || true)

echo "content hits: $total_files files, $total_lines lines; path-name hits: $name_hits"
for p in $(printf '%s\n' "${!lines_by_phase[@]}" | sort); do
  echo "  $p: ${files_by_phase[$p]} files, ${lines_by_phase[$p]} lines"
done
if (( bad > 0 )); then echo "FAIL: $bad unexplained"; exit 1; fi
echo "OK: every hit is on the allow list"
