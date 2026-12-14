#!/bin/bash
# Checks that packaging/ stays AUR-ready.
# Run: bash tests/aur/test.sh
#
# The AUR pre-receive hook (aurweb git/update.py) rejects a push unless the
# package directory is flat, has PKGBUILD + .SRCINFO in the tip, and only
# references fetches or files that exist in the repo. This suite locks the
# PKGBUILD-side of those rules plus the version/metadata invariants, so a
# regression is caught by `bash tests/run-all.sh` instead of by a rejected
# `git push`.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PKG_DIR="$ROOT/packaging"
PKGBUILD="$PKG_DIR/PKGBUILD"
SRCINFO="$PKG_DIR/.SRCINFO"
LICENSE="$PKG_DIR/LICENSE"
LIB_REL="share/ai-sandbox/lib/common.sh"

pass=0
fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

for f in "$PKGBUILD" "$SRCINFO" "$LICENSE"; do
    if [[ -f "$f" ]]; then
        ok "packaging/$(basename "$f") exists"
    else
        bad "packaging/$(basename "$f") is missing (the AUR needs it)"
    fi
done

# The hook allows no subdirectories at the package root.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    nested="$(git -C "$ROOT" ls-files -- packaging | sed 's|^packaging/||' | grep '/' || true)"
    if [[ -z "$nested" ]]; then
        ok "packaging/ is flat (no subdirectories)"
    else
        bad "packaging/ has subdirectories: $nested"
    fi
fi

# Read the PKGBUILD metadata the way makepkg does, without makepkg.
if [[ -f "$PKGBUILD" ]]; then
    metadata="$(bash -c '
        cd "$(dirname "$1")" || exit 1
        . "$(basename "$1")" || exit 1
        printf "%s\n" "$pkgver" "${source[*]}" "${license[*]}" "${arch[*]}"
    ' _ "$PKGBUILD")"

    pkgver="$(printf '%s\n' "$metadata" | sed -n 1p)"
    sources="$(printf '%s\n' "$metadata" | sed -n 2p)"
    licenses="$(printf '%s\n' "$metadata" | sed -n 3p)"
    arches="$(printf '%s\n' "$metadata" | sed -n 4p)"

    if [[ "$pkgver" == "0.0.0" || -z "$pkgver" ]]; then
        bad "PKGBUILD has no usable pkgver"
    else
        ok "PKGBUILD pkgver is $pkgver"
    fi

    # Building from a local checkout cannot work on the AUR: the source tree
    # is not published. Every source must be a remote fetch.
    if [[ -z "$sources" ]]; then
        bad "PKGBUILD source=() is empty (must fetch the released tarball)"
    elif ! printf '%s\n' "$sources" | tr ' ' '\n' | grep -v '://' | grep -q .; then
        ok "every source= entry is a remote fetch"
    else
        bad "PKGBUILD source=() has a local entry: $sources"
    fi

    if [[ "$licenses" == "Apache-2.0" ]]; then
        ok "license is the SPDX id Apache-2.0"
    else
        bad "license '$licenses' is not the SPDX id Apache-2.0"
    fi

    if [[ "$arches" == "any" ]]; then
        ok "arch=('any')"
    else
        bad "arch '$arches' should be 'any' (pure shell + data)"
    fi

    version="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/$LIB_REL" | head -n1)"
    if [[ "$version" == "$pkgver" ]]; then
        ok "pkgver matches $LIB_REL VERSION"
    else
        bad "pkgver $pkgver != $LIB_REL VERSION $version (run scripts/bump-version.sh)"
    fi
fi

# .SRCINFO must be the output of makepkg, never hand-edited.
if [[ -f "$SRCINFO" ]]; then
    if command -v makepkg >/dev/null 2>&1; then
        tmp="$(mktemp -d)"
        cp "$PKGBUILD" "$tmp/PKGBUILD"
        if ( cd "$tmp" && makepkg --printsrcinfo > generated ) 2>/dev/null; then
            if diff -q "$tmp/generated" "$SRCINFO" >/dev/null 2>&1; then
                ok ".SRCINFO matches makepkg --printsrcinfo"
            else
                bad ".SRCINFO is stale (run: cd packaging && makepkg --printsrcinfo > .SRCINFO)"
            fi
        else
            bad "makepkg could not parse PKGBUILD"
        fi
        rm -rf "$tmp"
    else
        echo "SKIP: makepkg not installed; cannot check .SRCINFO freshness"
    fi
fi

echo ""
if [[ $fail -ne 0 ]]; then
    echo "FAILED: $fail of $((pass+fail)) checks failed."
    exit 1
fi
echo "All $pass checks passed."
