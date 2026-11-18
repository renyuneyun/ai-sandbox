#!/bin/bash
# Tests for the website content pipeline (website/scripts/sync-docs.mjs).
# Verifies that the user-facing docs are copied into the site with frontmatter,
# a stripped H1, and rewritten links, and that unpublished generated pages are
# cleaned up.
# Run: bash tests/site/test.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SYNC="$ROOT/website/scripts/sync-docs.mjs"
SITE_CONFIG="$ROOT/website/site.config.mjs"

if ! command -v node >/dev/null 2>&1; then
    echo "SKIP: node not installed; skipping website sync tests"
    exit 0
fi

TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

pass=0
fail=0

ok() { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

read -r REPO_URL <<< "$(SITE_CONFIG="$SITE_CONFIG" node --input-type=module -e \
    'const m = await import(process.env.SITE_CONFIG); console.log(m.REPO_URL)')"
if [[ -z "$REPO_URL" ]]; then
    echo "FAIL: could not read site.config.mjs"
    exit 1
fi

# Previously generated pages (README overview, contributor internals) and an
# unrelated hand-written page: the sync must remove the former two and leave
# the hand-written page alone.
printf '<!-- Generated from README.md by website/scripts/sync-docs.mjs. Do not edit. -->\n' > "$TMPDIR/overview.md"
printf '<!-- Generated from docs/development.md by website/scripts/sync-docs.mjs. Do not edit. -->\n' > "$TMPDIR/development.md"
printf '# Hand-written\n' > "$TMPDIR/keep.md"

if ! SITE_CONTENT_DIR="$TMPDIR" node "$SYNC" >"$TMPDIR/sync.log" 2>&1; then
    echo "FAIL: sync-docs.mjs failed"
    cat "$TMPDIR/sync.log"
    exit 1
fi
ok "sync-docs runs"

for page in faq configuration architecture tradeoffs; do
    if [[ -f "$TMPDIR/$page.md" ]]; then
        ok "generated $page.md"
    else
        bad "missing $page.md"
    fi
done

for page in overview development; do
    if [[ -f "$TMPDIR/$page.md" ]]; then
        bad "$page.md should not be published"
    else
        ok "$page.md is not published"
    fi
done

if [[ -f "$TMPDIR/keep.md" ]]; then
    ok "hand-written page is left alone"
else
    bad "sync removed a non-generated page"
fi

if [[ "$(head -n 1 "$TMPDIR/configuration.md")" == "---" ]] &&
   grep -q '^title: "Configuration"$' "$TMPDIR/configuration.md"; then
    ok "configuration.md has Starlight frontmatter"
else
    bad "configuration.md frontmatter"
fi

if grep -q '^title: "FAQ"$' "$TMPDIR/faq.md" &&
   grep -q '^title: "Architecture"$' "$TMPDIR/architecture.md" &&
   grep -q '^title: "Tradeoffs"$' "$TMPDIR/tradeoffs.md"; then
    ok "page titles match their URLs"
else
    bad "page title/URL mismatch"
fi

if grep -q '^# Configuration$' "$TMPDIR/configuration.md"; then
    bad "configuration.md still contains the docs H1"
else
    ok "docs H1 stripped"
fi

if grep -Fq "](${REPO_URL}/blob/main/README.md)" "$TMPDIR/configuration.md"; then
    ok "links to the README point at GitHub"
else
    bad "README link rewrite"
fi

if grep -Eq '\]\([./][^)]*\.md' "$TMPDIR"/*.md; then
    bad "a local .md link remained in generated content"
else
    ok "no local .md links remain"
fi

if grep -q '^  order: 2$' "$TMPDIR/faq.md" &&
   grep -q '^  order: 3$' "$TMPDIR/configuration.md" &&
   grep -q '^  order: 4$' "$TMPDIR/architecture.md" &&
   grep -q '^  order: 5$' "$TMPDIR/tradeoffs.md"; then
    ok "sidebar order set"
else
    bad "sidebar order"
fi

if grep -q '^editUrl: "https://github.com/renyuneyun/ai-sandbox/edit/main/docs/configuration.md"$' "$TMPDIR/configuration.md"; then
    ok "editUrl points at the canonical file"
else
    bad "editUrl points at the canonical file"
fi

echo ""
if [[ $fail -ne 0 ]]; then
    echo "FAILED: $fail check(s) failed, $pass passed."
    exit 1
fi
echo "All $pass checks passed."