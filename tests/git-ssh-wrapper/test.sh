#!/bin/bash
# Unit tests for git-ssh-wrapper.
# Run: bash tests/git-ssh-wrapper/test.sh

set -u

WRAPPER_DIR="$(cd "$(dirname "$0")/../../share/ai-sandbox" && pwd)"
WRAPPER="$WRAPPER_DIR/git-ssh-wrapper"

STUB_DIR="$(mktemp -d)"
export STUB_DIR
trap 'rm -rf "$STUB_DIR"' EXIT

# Stub: records its argv and exits 0.
cat > "$STUB_DIR/ssh" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" > "$STUB_DIR/called"
exit 0
EOF
chmod +x "$STUB_DIR/ssh"

pass=0
fail=0

# Assert the wrapper rejects a push: exit 1, [SECURITY] in stderr, ssh not run.
assert_blocked() {
    local desc="$1"; shift
    rm -f "$STUB_DIR/called"
    local err code
    err="$(REAL_SSH="$STUB_DIR/ssh" "$WRAPPER" "$@" 2>&1 >/dev/null)" && code=0 || code=$?
    if [[ $code -ne 1 ]]; then
        echo "FAIL: $desc (exit $code, expected 1)"
        fail=$((fail+1)); return
    fi
    if [[ "$err" != *"[SECURITY]"* ]]; then
        echo "FAIL: $desc (no [SECURITY] in stderr: $err)"
        fail=$((fail+1)); return
    fi
    if [[ -f "$STUB_DIR/called" ]]; then
        echo "FAIL: $desc (ssh was called despite the block)"
        fail=$((fail+1)); return
    fi
    echo "PASS: $desc"
    pass=$((pass+1))
}

# Assert the wrapper passes a read through to ssh (argv forwarded unchanged).
assert_allowed() {
    local desc="$1"; shift
    rm -f "$STUB_DIR/called"
    REAL_SSH="$STUB_DIR/ssh" "$WRAPPER" "$@" >/dev/null 2>&1
    local code=$?
    if [[ $code -ne 0 ]]; then
        echo "FAIL: $desc (exit $code, expected 0)"
        fail=$((fail+1)); return
    fi
    if [[ ! -f "$STUB_DIR/called" ]]; then
        echo "FAIL: $desc (ssh was not called)"
        fail=$((fail+1)); return
    fi
    local expected actual
    expected="$(printf '%s\n' "$@")"
    actual="$(cat "$STUB_DIR/called")"
    if [[ "$actual" != "$expected" ]]; then
        echo "FAIL: $desc (argv not forwarded: got '$actual')"
        fail=$((fail+1)); return
    fi
    echo "PASS: $desc"
    pass=$((pass+1))
}

# --- Reads: git-upload-pack / git-upload-archive pass through ---
assert_allowed "clone/fetch (single quoted remote command)" \
    github.com "git-upload-pack 'owner/repo.git'"
assert_allowed "clone/fetch (separate remote command args)" \
    github.com git-upload-pack owner/repo.git
assert_allowed "archive --remote" \
    github.com "git-upload-archive 'owner/repo.git'"
assert_allowed "ordinary ssh command" ssh.example.com "true"

# A host whose name merely contains the push token is not a push.
assert_allowed "host named git-receive-pack.example.com" \
    git-receive-pack.example.com "git-upload-pack 'owner/repo.git'"

# --- Pushes: git-receive-pack is refused ---
assert_blocked "push (single quoted remote command)" \
    github.com "git-receive-pack 'owner/repo.git'"
assert_blocked "push (separate remote command args)" \
    github.com git-receive-pack owner/repo.git
assert_blocked "push with ssh options" \
    -o SendEnv=GIT_PROTOCOL github.com "git-receive-pack 'owner/repo.git'"

echo ""
echo "Results: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]] || exit 1