#!/bin/bash
# Tests for scripts/aur-publish.sh.
# Run: bash tests/aur-publish/test.sh
#
# Each case builds a throwaway repo with a minimal packaging/PKGBUILD, a
# matching tag pushed to a bare "origin", and a bare "aur" remote. makepkg and
# updpkgsums are stubbed on PATH, so the publish path runs end to end (a real
# `git subtree push` into the bare repo) without a network or a package build.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PUBLISH="$SCRIPT_DIR/../../scripts/aur-publish.sh"

[[ -f "$PUBLISH" ]] || { echo "FAIL: $PUBLISH not found"; exit 1; }

export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=false
export GIT_CONFIG_KEY_1=tag.gpgsign    GIT_CONFIG_VALUE_1=false

TMPROOT="$(mktemp -d)"
trap 'rm -rf "$TMPROOT"' EXIT

pass=0
fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

mkdir -p "$TMPROOT/bin"
cat > "$TMPROOT/bin/updpkgsums" <<'EOF'
#!/bin/bash
sed -i "s/^sha256sums=.*/sha256sums=('deadbeef')/" PKGBUILD
EOF
cat > "$TMPROOT/bin/makepkg" <<'EOF'
#!/bin/bash
case "$1" in
    --printsrcinfo) printf 'pkgbase = fake\n\tpkgver = 1.0.0\n\tpkgrel = 1\n' ;;
    *) echo "fake build" ;;
esac
EOF
chmod +x "$TMPROOT/bin/updpkgsums" "$TMPROOT/bin/makepkg"
export PATH="$TMPROOT/bin:$PATH"

new_repo() {  # DIR -> repo with packaging/, tag, origin and aur remotes
    local dir="$1" origin="$1.origin.git" aur="$1.aur.git"
    mkdir -p "$dir/packaging"
    cat > "$dir/packaging/PKGBUILD" <<'EOF'
pkgname=fake
pkgver=1.0.0
pkgrel=1
arch=('any')
sha256sums=('0000')
EOF
    git -c init.defaultBranch=master -C "$dir" init -q
    git -C "$dir" add -A
    git -C "$dir" commit -q -m initial
    git -C "$dir" tag v1.0.0
    git clone -q --bare "$dir" "$origin"   # a bare clone carries master + the tag
    git -C "$dir" remote add origin "$origin"
    git init -q --bare "$aur"
    git -C "$dir" remote add aur "$aur"
}

run() {  # DIR ARGS... -> OUT, RC
    OUT="$( cd "$1" && shift && "$PUBLISH" "$@" 2>&1 )"
    RC=$?
}

run "$TMPROOT" --help
if [[ $RC -eq 0 ]] && printf '%s' "$OUT" | grep -qi "usage"; then
    ok "help exits zero"
else
    bad "help exits zero"
fi

mkdir -p "$TMPROOT/notrepo"
run "$TMPROOT/notrepo"
if [[ $RC -ne 0 ]] && printf '%s' "$OUT" | grep -q "git repository"; then
    ok "refuses outside a git repository"
else
    bad "refuses outside a git repository"
fi

mkdir -p "$TMPROOT/nopkg"
git -c init.defaultBranch=master -C "$TMPROOT/nopkg" init -q
run "$TMPROOT/nopkg"
if [[ $RC -ne 0 ]] && printf '%s' "$OUT" | grep -q "PKGBUILD"; then
    ok "refuses without packaging/PKGBUILD"
else
    bad "refuses without packaging/PKGBUILD"
fi

new_repo "$TMPROOT/repo"

run "$TMPROOT/repo" --bogus
if [[ $RC -ne 0 ]]; then
    ok "rejects an unknown argument"
else
    bad "rejects an unknown argument"
fi

echo "dirty" >> "$TMPROOT/repo/packaging/PKGBUILD"
run "$TMPROOT/repo"
if [[ $RC -ne 0 ]] && printf '%s' "$OUT" | grep -q "uncommitted changes"; then
    ok "refuses a dirty tree"
else
    bad "refuses a dirty tree"
fi
git -C "$TMPROOT/repo" checkout -q -- packaging/PKGBUILD

run "$TMPROOT/repo"
if [[ $RC -eq 0 ]]; then
    ok "publishes"
else
    bad "publishes: $OUT"
fi
if git -C "$TMPROOT/repo" log -1 --format=%s | grep -q "^upgpkg: fake 1.0.0-1$"; then
    ok "commits an upgpkg message"
else
    bad "commits an upgpkg message"
fi
if grep -q "sha256sums=('deadbeef')" "$TMPROOT/repo/packaging/PKGBUILD"; then
    ok "refreshes the checksum"
else
    bad "refreshes the checksum"
fi
aur_tree="$(git -C "$TMPROOT/repo.aur.git" ls-tree --name-only master)"
if [[ "$(printf '%s\n' "$aur_tree" | wc -l)" -eq 2 ]] \
    && printf '%s\n' "$aur_tree" | grep -qx 'PKGBUILD' \
    && printf '%s\n' "$aur_tree" | grep -qx '.SRCINFO'; then
    ok "pushed a flat AUR tree"
else
    bad "pushed a flat AUR tree: $(printf '%s' "$aur_tree" | tr '\n' ' ')"
fi
if git -C "$TMPROOT/repo.aur.git" show master:.SRCINFO | grep -q "pkgver = 1.0.0"; then
    ok "pushed the refreshed .SRCINFO"
else
    bad "pushed the refreshed .SRCINFO"
fi
if [[ -z "$(git -C "$TMPROOT/repo" status --porcelain)" ]]; then
    ok "leaves a clean tree"
else
    bad "leaves a clean tree"
fi

run "$TMPROOT/repo"
if [[ $RC -eq 0 ]] && [[ "$(git -C "$TMPROOT/repo" log --format=%s | grep -c '^upgpkg:')" == "1" ]]; then
    ok "second run is idempotent"
else
    bad "second run is idempotent: $OUT"
fi

new_repo "$TMPROOT/notag"
git -C "$TMPROOT/notag" tag -d v1.0.0 >/dev/null
run "$TMPROOT/notag"
if [[ $RC -ne 0 ]] && printf '%s' "$OUT" | grep -q "missing tag v1.0.0"; then
    ok "refuses without the local tag"
else
    bad "refuses without the local tag"
fi

new_repo "$TMPROOT/untagged"
git -C "$TMPROOT/untagged.origin.git" tag -d v1.0.0 >/dev/null
run "$TMPROOT/untagged"
if [[ $RC -ne 0 ]] && printf '%s' "$OUT" | grep -q "not on origin"; then
    ok "refuses while the tag is not on origin"
else
    bad "refuses while the tag is not on origin"
fi

new_repo "$TMPROOT/noremote"
git -C "$TMPROOT/noremote" remote remove aur
run "$TMPROOT/noremote"
if [[ $RC -ne 0 ]] && printf '%s' "$OUT" | grep -q "no 'aur' remote"; then
    ok "refuses without the aur remote"
else
    bad "refuses without the aur remote"
fi

echo ""
echo "Results: $pass passed, $fail failed"
[[ $fail -eq 0 ]] || exit 1
