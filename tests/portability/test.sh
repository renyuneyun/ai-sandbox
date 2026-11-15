#!/bin/bash
# Fails when a shipped script uses a bash-4-only construct; macOS ships bash 3.2.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
fail=0
files=(
  "$ROOT/install.sh"
  "$ROOT"/bin/*
  "$ROOT"/share/ai-sandbox/lib/*.sh
  "$ROOT/share/ai-sandbox/git-wrapper"
  "$ROOT/share/ai-sandbox/playwright-mcp"
)
pattern='mapfile|readarray|declare[[:space:]]+-A|local[[:space:]]+-A|[&]>>?[[:space:]]|\$\{[A-Za-z_][A-Za-z0-9_]*(\^\^|,,)\}|wait[[:space:]]+-n'
for f in "${files[@]}"; do
  [[ -f "$f" ]] || continue
  hits="$(grep -nE "$pattern" "$f" | grep -vE '^[0-9]+:[[:space:]]*#')"
  if [[ -n "$hits" ]]; then
    echo "FAIL: bash-4-only construct in ${f#$ROOT/}:"
    printf '%s\n' "$hits"
    fail=1
  fi
done
if (( fail == 0 )); then
  echo "PASS: shipped scripts avoid bash-4-only constructs"
fi
exit "$fail"