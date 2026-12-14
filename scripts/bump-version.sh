#!/usr/bin/env bash
# Bump the ai-sandbox version. The version lives in exactly two
# placeholders -- share/ai-sandbox/lib/common.sh (VERSION=) and
# packaging/PKGBUILD (pkgver=) -- so this rewrites both, then commits and
# tags the result. packaging/.SRCINFO is regenerated with makepkg so the AUR
# metadata cannot drift from PKGBUILD.
# Dev-only helper; not installed by install.sh / packaging.
# See "Version bumps" in docs/development.md.
set -euo pipefail

LIB_REL="share/ai-sandbox/lib/common.sh"
PKG_REL="packaging/PKGBUILD"

usage() {
  cat <<'EOF'
Usage: scripts/bump-version.sh <patch|minor|major|X.Y.Z> [options]

Bump the ai-sandbox version. By default it rewrites both version
placeholders (VERSION= in share/ai-sandbox/lib/common.sh, pkgver=/pkgrel= in
packaging/PKGBUILD), regenerates packaging/.SRCINFO when makepkg is
available, commits "chore: bump version to vX.Y.Z", and creates the
lightweight tag vX.Y.Z. The AUR checksum is refreshed later with
updpkgsums, once the new tag exists upstream (see "Publishing to the AUR"
in docs/development.md).

Options:
  --no-commit   Only rewrite the version files (implies --no-tag).
  --no-tag      Rewrite the files and commit, but do not create the tag.
  --dry-run     Print what would happen without changing anything.
  -h, --help    Show this help.
EOF
}

die() { echo "bump-version: $*" >&2; exit 1; }

selector=""
do_commit=true
do_tag=true
dry_run=false

for arg in "$@"; do
  case "$arg" in
    --no-commit) do_commit=false; do_tag=false ;;
    --no-tag)    do_tag=false ;;
    --dry-run)   dry_run=true ;;
    -h|--help)   usage; exit 0 ;;
    --*)         die "unknown option: $arg" ;;
    *)           [[ -z "$selector" ]] || die "unexpected argument: $arg"
                 selector="$arg" ;;
  esac
done

[[ -n "$selector" ]] || { usage >&2; die "a bump selector is required"; }

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$ROOT"
LIB_FILE="$ROOT/$LIB_REL"
PKG_FILE="$ROOT/$PKG_REL"
SRCINFO_FILE="$ROOT/packaging/.SRCINFO"

[[ -f "$LIB_FILE" ]] || die "missing $LIB_REL"
[[ -f "$PKG_FILE" ]] || die "missing $PKG_REL"

# Keep the AUR metadata in step with PKGBUILD. Trees without a committed
# .SRCINFO (the unit tests, old checkouts) are left alone, and a host without
# makepkg gets a warning instead of a hard failure.
regen_srcinfo() {
  [[ -f "$SRCINFO_FILE" ]] || return 0
  if ! command -v makepkg >/dev/null 2>&1; then
    echo "bump-version: warning: makepkg not found; regenerate packaging/.SRCINFO before pushing to the AUR" >&2
    return 0
  fi
  local tmp
  tmp="$(mktemp)"
  if ! ( cd "$ROOT/packaging" && makepkg --printsrcinfo > "$tmp" ); then
    rm -f "$tmp"
    die "makepkg --printsrcinfo failed; packaging/.SRCINFO was left unchanged"
  fi
  cat "$tmp" > "$SRCINFO_FILE"
  rm -f "$tmp"
}

current="$(sed -n 's/^VERSION="\([0-9][0-9.]*\)"$/\1/p' "$LIB_FILE" | head -n1)"
[[ -n "$current" ]] || die "could not read VERSION from $LIB_REL"
[[ "$current" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "current version '$current' is not X.Y.Z"

IFS=. read -r cur_major cur_minor cur_patch _ <<<"$current"

case "$selector" in
  patch) new="$cur_major.$cur_minor.$(( 10#$cur_patch + 1 ))" ;;
  minor) new="$cur_major.$(( 10#$cur_minor + 1 )).0" ;;
  major) new="$(( 10#$cur_major + 1 )).0.0" ;;
  [0-9]*.[0-9]*.[0-9]*) new="$selector" ;;
  *) die "invalid selector '$selector' (expected patch|minor|major|X.Y.Z)" ;;
esac
[[ "$new" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "invalid resulting version '$new'"
[[ "$new" != "$current" ]] || die "already at $current"

if git rev-parse -q --verify "refs/tags/v$new" >/dev/null 2>&1; then
  die "tag v$new already exists"
fi

clean=true
[[ -z "$(git status --porcelain)" ]] || clean=false

if [[ "$dry_run" == false && "$do_commit" == true && "$clean" == false ]]; then
  die "working tree is not clean; commit or stash your changes first"
fi

if [[ "$dry_run" == true ]]; then
  echo "bump-version: would set $current -> $new"
  echo "  - $LIB_REL"
  echo "  - $PKG_REL"
  if [[ -f "$SRCINFO_FILE" ]]; then
    echo "  - packaging/.SRCINFO (regenerated; skipped without makepkg)"
  fi
  if [[ "$do_commit" == true ]]; then
    echo "  - commit: chore: bump version to v$new"
    if [[ "$do_tag" == true ]]; then
      echo "  - tag: v$new"
    fi
    [[ "$clean" == true ]] || echo "  (note: working tree is not clean; a real run would refuse to commit)"
  fi
  exit 0
fi

grep -q '^VERSION="' "$LIB_FILE" || die "no VERSION= line in $LIB_REL"
grep -q '^pkgver=' "$PKG_FILE" || die "no pkgver= line in $PKG_REL"

# Rewrite via a temp file + cat back (portable; preserves the file's mode).
subst() {  # FILE SED_ARGS...
  local f="$1"; shift
  local tmp; tmp="$(mktemp)"
  if ! sed "$@" "$f" > "$tmp"; then rm -f "$tmp"; return 1; fi
  cat "$tmp" > "$f"
  rm -f "$tmp"
}

subst "$LIB_FILE" "s#^VERSION=.*#VERSION=\"$new\"#"
subst "$PKG_FILE" -e "s#^pkgver=.*#pkgver=$new#" -e "s#^pkgrel=.*#pkgrel=1#"
regen_srcinfo

if [[ "$do_commit" == true ]]; then
  git add -- "$LIB_FILE" "$PKG_FILE"
  if [[ -f "$SRCINFO_FILE" ]]; then
    git add -- "$SRCINFO_FILE"
  fi
  git commit -q -m "chore: bump version to v$new"
  echo "bump-version: committed v$new"
  if [[ "$do_tag" == true ]]; then
    git tag "v$new"
    echo "bump-version: tagged v$new"
  fi
else
  echo "bump-version: updated version files to $new (not committed)"
fi