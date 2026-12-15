#!/usr/bin/env bash
# Publish the AUR package in packaging/: refresh the release-tarball checksum
# and .SRCINFO, commit the "upgpkg" change, and push with `git subtree push`.
#
# The version bump and the tag push stay manual, because the release archive
# only exists upstream once the tag is pushed:
#
#   scripts/bump-version.sh minor
#   git push origin main --tags
#   scripts/aur-publish.sh
#
# Run it on the host: the sandbox's git policy blocks pushes.
# Dev-only helper; not installed by install.sh / packaging.
# See "Publishing to the AUR" in docs/development.md.
set -euo pipefail

pkg_dir=packaging
remote=aur

die() { echo "aur-publish: $*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: scripts/aur-publish.sh

Refresh the release checksum and .SRCINFO, commit the "upgpkg" change, and
push packaging/ to the AUR. Needs a clean tree, the local tag v<pkgver>, that
tag on origin, and the "aur" remote. Bump the version first with
scripts/bump-version.sh.
EOF
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    "") ;;
    *) usage >&2; die "unexpected argument: $1" ;;
esac

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$ROOT"
[[ -f "$pkg_dir/PKGBUILD" ]] || die "missing $pkg_dir/PKGBUILD"
[[ -z "$(git status --porcelain --untracked-files=no)" ]] \
    || die "working tree has uncommitted changes; commit or stash them first"

pkgname="$(sed -n 's/^pkgname=//p' "$pkg_dir/PKGBUILD" | head -n1)"
pkgver="$(sed -n 's/^pkgver=//p' "$pkg_dir/PKGBUILD" | head -n1)"
pkgrel="$(sed -n 's/^pkgrel=//p' "$pkg_dir/PKGBUILD" | head -n1)"
[[ -n "$pkgname" && -n "$pkgver" && -n "$pkgrel" ]] \
    || die "cannot read pkgname/pkgver/pkgrel from $pkg_dir/PKGBUILD"

git rev-parse -q --verify "refs/tags/v$pkgver" >/dev/null \
    || die "missing tag v$pkgver; run scripts/bump-version.sh first"
git ls-remote --exit-code --tags origin "refs/tags/v$pkgver" >/dev/null 2>&1 \
    || die "tag v$pkgver is not on origin; push it first: git push origin main --tags"
git remote get-url "$remote" >/dev/null 2>&1 \
    || die "no '$remote' remote; add it: git remote add $remote ssh://aur@aur.archlinux.org/$pkgname.git"
command -v updpkgsums >/dev/null || die "updpkgsums not found; install pacman-contrib"

( cd "$pkg_dir" && updpkgsums && makepkg --printsrcinfo > .SRCINFO.new && mv .SRCINFO.new .SRCINFO )

if [[ -n "$(git status --porcelain -- "$pkg_dir")" ]]; then
    git add -- "$pkg_dir"
    git commit -q -m "upgpkg: $pkgname $pkgver-$pkgrel"
    echo "aur-publish: committed upgpkg: $pkgname $pkgver-$pkgrel"
fi

git subtree push --prefix="$pkg_dir" "$remote" master
echo "aur-publish: published https://aur.archlinux.org/packages/$pkgname"
