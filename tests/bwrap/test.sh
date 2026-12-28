#!/bin/bash
# Integration tests for the bwrap runtime backend. Skipped when bwrap or
# unprivileged user namespaces are unavailable.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LAUNCHER="$SCRIPT_DIR/../../bin/ai-sandbox"
OC_LAUNCHER="$SCRIPT_DIR/../../bin/oc-sandbox"
pass=0; fail=0; skip=0
ok() { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }
skipmsg() { echo "SKIP: $1"; skip=$((skip+1)); }

if ! command -v bwrap >/dev/null 2>&1; then
    skipmsg "bwrap not installed"
    echo "$pass passed, $fail failed, $skip skipped"; exit 0
fi
if ! bwrap --ro-bind / / --proc /proc --dev /dev --unshare-all --share-net -- /bin/true >/dev/null 2>&1; then
    skipmsg "bwrap cannot create a sandbox here (userns restricted)"
    echo "$pass passed, $fail failed, $skip skipped"; exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
WS="$TMP/ws"; mkdir -p "$WS" "$TMP/bin" "$TMP/home"

# Reference confinement: with the launcher's flag shape, the workspace is
# writable, IS_SANDBOX is set, and a write outside the writable set fails.
bwrap --unshare-all --share-net --ro-bind / / --proc /proc --dev /dev --tmpfs /tmp \
    --bind "$WS" "$WS" --chdir "$WS" --setenv IS_SANDBOX 1 -- \
    /bin/sh -c 'printf "%s" "$IS_SANDBOX" > "$PWD/probe"; printf x > "$PWD/../escape" 2>/dev/null' \
    >/dev/null 2>&1
if [[ -f "$WS/probe" && "$(cat "$WS/probe")" == "1" ]]; then
    ok "bwrap integration: workspace writable and IS_SANDBOX set"
else
    bad "bwrap integration: workspace writable and IS_SANDBOX set"
fi
if [[ ! -e "$TMP/escape" ]]; then
    ok "bwrap integration: write outside the writable set is blocked"
else
    bad "bwrap integration: write outside blocked"
fi

# End-to-end: the launcher runs a stub host tool inside the real bwrap sandbox.
# The stub lives in a directory exposed via bwrap.passthrough so its absolute
# path is visible inside the namespace.
TOOLBIN="$TMP/toolbin"; mkdir -p "$TOOLBIN"
printf '#!/bin/sh\nprintf "IS_SANDBOX=%%s PWD=%%s\\n" "$IS_SANDBOX" "$PWD"\n' > "$TOOLBIN/claude"
chmod +x "$TOOLBIN/claude"
printf '#!/bin/sh\n: > "$DOCKER_CAPTURE"\n' > "$TMP/bin/docker"
chmod +x "$TMP/bin/docker"
out="$(HOME="$TMP/home" XDG_STATE_HOME="$TMP/home/.local/state" \
    DOCKER_CAPTURE="$TMP/docker.called" \
    SANDBOX_UID="$(id -u)" SANDBOX_GID="$(id -g)" SANDBOX_USERNAME="$(id -un)" \
    SANDBOX_CLEANUP=false SANDBOX_PROGRESS=false SANDBOX_PROXY_ENV_PASSTHROUGH=false \
    SANDBOX_BWRAP_PASSTHROUGH="$TOOLBIN" \
    AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" PATH="$TOOLBIN:$TMP/bin:$PATH" \
    bash "$LAUNCHER" --runtime bwrap --tool claude "$WS" -- 2>&1 || true)"
if echo "$out" | grep -q "IS_SANDBOX=1"; then
    ok "bwrap integration: launcher runs the host tool inside the sandbox"
else
    bad "bwrap integration: launcher sandbox run ($out)"
fi
if echo "$out" | grep -q "PWD=$WS"; then
    ok "bwrap integration: sandbox cwd is the workspace"
else
    bad "bwrap integration: sandbox cwd ($out)"
fi

# Regression: a symlinked ~/.local/bin must not abort a --read-home launch with
# "bwrap: Can't mount on symlink destination". The link is in the read-only
# lower layer, so the launcher binds its physical target instead.
RH_HOME="$TMP/rh-home"; RH_TOOL="$TMP/rh-toolchain"
mkdir -p "$RH_HOME/.local" "$RH_TOOL/bin"
ln -s "$RH_TOOL/bin" "$RH_HOME/.local/bin"
out="$(HOME="$RH_HOME" XDG_STATE_HOME="$RH_HOME/.local/state" \
    DOCKER_CAPTURE="$TMP/docker.rh" \
    SANDBOX_UID="$(id -u)" SANDBOX_GID="$(id -g)" SANDBOX_USERNAME="$(id -un)" \
    SANDBOX_CLEANUP=false SANDBOX_PROGRESS=false SANDBOX_PROXY_ENV_PASSTHROUGH=false \
    SANDBOX_BWRAP_PASSTHROUGH="$TOOLBIN" \
    AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" PATH="$TOOLBIN:$TMP/bin:$PATH" \
    bash "$LAUNCHER" --runtime bwrap --read-home --tool claude "$WS" -- 2>&1 || true)"
if echo "$out" | grep -q "IS_SANDBOX=1"; then
    ok "bwrap integration: symlinked .local/bin works under --read-home"
else
    bad "bwrap integration: symlinked .local/bin under --read-home ($out)"
fi
if [[ ! -e "$TMP/docker.called" ]]; then
    ok "bwrap integration: launcher does not call docker"
else
    bad "bwrap integration: launcher called docker"
fi

# --- read-home: per-session writable overlay -----------------------------
# The real home must be readable, writes must stay out of it, two concurrent
# sessions for one workspace must both start (the shared persistent layer is a
# read-only lower, never an overlay upper), and the writable layer is kept under
# the workspace state dir for inspection.
RO_HOME="$TMP/rohome"; RO_WS="$TMP/rows"; ROTOOL="$TMP/rotoolbin"
mkdir -p "$RO_HOME" "$RO_WS" "$ROTOOL"
printf 'real-home-value\n' > "$RO_HOME/real-home.txt"
cat > "$ROTOOL/claude" <<'EOF'
#!/bin/sh
# The launcher also runs the host tool with --version for version detection;
# only act for the real (sandboxed) invocation.
if [ "${1:-}" = "--version" ]; then
    echo "1.0.0"
    exit 0
fi
printf 'READ=%s\n' "$(cat "$HOME/real-home.txt" 2>/dev/null || echo missing)"
printf 'INFO=%s\n' "$(head -1 /run/ai-sandbox/environment.md 2>/dev/null || echo missing)"
printf 'session write\n' > "$HOME/session-write.txt" || true
sleep "${STUB_SLEEP:-0}"
EOF
chmod +x "$ROTOOL/claude"
ro_run() {  # [ENV=VALUE...]
    env HOME="$RO_HOME" XDG_STATE_HOME="$RO_HOME/.local/state" \
        SANDBOX_UID="$(id -u)" SANDBOX_GID="$(id -g)" SANDBOX_USERNAME="$(id -un)" \
        SANDBOX_CLEANUP=false SANDBOX_PROGRESS=false SANDBOX_PROXY_ENV_PASSTHROUGH=false \
        SANDBOX_BWRAP_PASSTHROUGH="$ROTOOL" SANDBOX_BWRAP_READ_HOME=true \
        AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" PATH="$ROTOOL:$TMP/bin:$PATH" \
        "$@" bash "$LAUNCHER" --runtime bwrap --tool claude "$RO_WS" -- 2>&1
}
out="$(ro_run)"
if echo "$out" | grep -qx "READ=real-home-value"; then
    ok "bwrap read-home: the real home is readable inside the sandbox"
else
    bad "bwrap read-home: real home not readable ($out)"
fi
if echo "$out" | grep -qx "INFO=# ai-sandbox environment"; then
    ok "bwrap read-home: the sandbox note is readable inside the sandbox"
else
    bad "bwrap read-home: sandbox environment note not readable ($out)"
fi
if [[ ! -e "$RO_HOME/session-write.txt" ]]; then
    ok "bwrap read-home: session writes never reach the real home"
else
    bad "bwrap read-home: write leaked into the real home"
fi
RO_BWRAP_STATE="$RO_HOME/.local/state/ai-sandbox/runtime/bwrap"
RO_SESSION_HOME="$(compgen -G "$RO_BWRAP_STATE/*/sessions/session.*/home" | head -1)"
if [[ -n "$RO_SESSION_HOME" && "$RO_SESSION_HOME" == "$RO_HOME"/* && -f "$RO_SESSION_HOME/session-write.txt" ]]; then
    ok "bwrap read-home: writes land in a session layer under the workspace state dir"
else
    bad "bwrap read-home: session layer missing/misplaced ($RO_SESSION_HOME)"
fi
if [[ -z "$(compgen -G "$RO_BWRAP_STATE/*/home")" ]]; then
    ok "bwrap read-home: the persistent workspace layer is not created"
else
    bad "bwrap read-home: persistent workspace layer created"
fi
if [[ -n "$RO_SESSION_HOME" && -d "$RO_SESSION_HOME" ]] &&
    echo "$out" | grep -q "read-home writes kept at .*/session\."; then
    ok "bwrap read-home: the session layer is kept and reported for inspection"
else
    bad "bwrap read-home: session layer not kept/reported ($out)"
fi

# A read-home session that writes nothing leaves no layer behind: the empty
# upper captures no information worth inspecting, so the exit path removes it
# instead of printing a kept-path line.
ZW_HOME="$TMP/zw-home"; ZW_WS="$TMP/zw-ws"; ZWTOOL="$TMP/zwtoolbin"
mkdir -p "$ZW_HOME" "$ZW_WS" "$ZWTOOL"
cat > "$ZWTOOL/claude" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--version" ]; then
    echo "1.0.0"
    exit 0
fi
printf 'no writes\n'
EOF
chmod +x "$ZWTOOL/claude"
out="$(env HOME="$ZW_HOME" XDG_STATE_HOME="$ZW_HOME/.local/state" \
    SANDBOX_UID="$(id -u)" SANDBOX_GID="$(id -g)" SANDBOX_USERNAME="$(id -un)" \
    SANDBOX_CLEANUP=false SANDBOX_PROGRESS=false SANDBOX_PROXY_ENV_PASSTHROUGH=false \
    SANDBOX_BWRAP_PASSTHROUGH="$ZWTOOL" SANDBOX_BWRAP_READ_HOME=true \
    AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" PATH="$ZWTOOL:$TMP/bin:$PATH" \
    bash "$LAUNCHER" --runtime bwrap --tool claude "$ZW_WS" -- 2>&1)"
ZW_STATE="$ZW_HOME/.local/state/ai-sandbox/runtime/bwrap"
if [[ -z "$(compgen -G "$ZW_STATE/*/sessions/session.*" 2>/dev/null)" ]]; then
    ok "bwrap read-home: a zero-write session leaves no layer"
else
    bad "bwrap read-home: zero-write session layer was kept ($(compgen -G "$ZW_STATE/*/sessions/session.*" 2>/dev/null))"
fi
if ! echo "$out" | grep -q "read-home writes kept at"; then
    ok "bwrap read-home: a zero-write session is not reported as kept"
else
    bad "bwrap read-home: zero-write session reported a kept layer ($out)"
fi

STUB_SLEEP=5 ro_run > "$TMP/ro-first.out" 2>&1 &
RO_FIRST=$!
sleep 1
out2="$(ro_run)"
wait "$RO_FIRST" || true
if grep -qx "READ=real-home-value" "$TMP/ro-first.out" 2>/dev/null &&
    echo "$out2" | grep -qx "READ=real-home-value"; then
    ok "bwrap read-home: concurrent sessions for one workspace both start"
else
    bad "bwrap read-home: concurrent sessions failed (first: $(cat "$TMP/ro-first.out" 2>/dev/null); second: $out2)"
fi
if [[ "$(find "$RO_BWRAP_STATE" -path '*/sessions/*/home/session-write.txt' 2>/dev/null | wc -l)" -ge 2 ]]; then
    ok "bwrap read-home: each concurrent session has its own kept layer"
else
    bad "bwrap read-home: concurrent session layers missing"
fi

# The explicitly shared OpenCode state directory is the one read-home path that
# persists: the tool mount is applied after the per-session home overlay, so it
# wins both ways. This is the documented exception to "read-home writes are
# scratch".
cat > "$ROTOOL/opencode" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--version" ]; then
    echo "2.0.0"
    exit 0
fi
printf 'READ=%s\n' "$(cat "$HOME/.local/state/opencode/host-state.txt" 2>/dev/null || echo missing)"
printf 'state write\n' > "$HOME/.local/state/opencode/session-state.txt" || true
EOF
chmod +x "$ROTOOL/opencode"
mkdir -p "$RO_HOME/.local/state/opencode"
printf 'host-state-value\n' > "$RO_HOME/.local/state/opencode/host-state.txt"
out="$(env HOME="$RO_HOME" XDG_STATE_HOME="$RO_HOME/.local/state" \
    SANDBOX_UID="$(id -u)" SANDBOX_GID="$(id -g)" SANDBOX_USERNAME="$(id -un)" \
    SANDBOX_CLEANUP=false SANDBOX_PROGRESS=false SANDBOX_PROXY_ENV_PASSTHROUGH=false \
    SANDBOX_BWRAP_PASSTHROUGH="$ROTOOL" SANDBOX_BWRAP_READ_HOME=true \
    AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" PATH="$ROTOOL:$TMP/bin:$PATH" \
    bash "$LAUNCHER" --runtime bwrap --tool opencode "$RO_WS" -- 2>&1)"
if echo "$out" | grep -qx "READ=host-state-value"; then
    ok "bwrap read-home: the shared OpenCode state is readable"
else
    bad "bwrap read-home: shared OpenCode state not readable ($out)"
fi
if [[ -f "$RO_HOME/.local/state/opencode/session-state.txt" ]]; then
    ok "bwrap read-home: writes to the shared OpenCode state persist"
else
    bad "bwrap read-home: shared OpenCode state write did not persist"
fi
if [[ -z "$(find "$RO_BWRAP_STATE" -path '*/sessions/*/home/.local/state/opencode/session-state.txt' 2>/dev/null)" ]]; then
    ok "bwrap read-home: the shared state is not captured in the session layer"
else
    bad "bwrap read-home: shared state leaked into the session layer"
fi

# Regression: a workspace symlink whose target is itself a symlink under a
# system root the backend binds wholesale (e.g. a venv's
# .venv/bin/python3 -> /usr/bin/python3 on Arch). The target already resolves
# inside the namespace, so auto-detection must skip it. Re-binding it aborts
# the launch with "Can't mount on symlink destination /usr/bin/python3".
SYSLINK="$(find /usr/bin -maxdepth 1 -type l -print -quit 2>/dev/null)"
syslink_run() {  # TOOLBIN
    HOME="$TMP/home" XDG_STATE_HOME="$TMP/home/.local/state" \
        SANDBOX_UID="$(id -u)" SANDBOX_GID="$(id -g)" SANDBOX_USERNAME="$(id -un)" \
        SANDBOX_CLEANUP=false SANDBOX_PROGRESS=false SANDBOX_PROXY_ENV_PASSTHROUGH=false \
        SANDBOX_BWRAP_PASSTHROUGH="$1" \
        AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" PATH="$1:$TMP/bin:$PATH" \
        bash "$LAUNCHER" --runtime bwrap --tool claude "$WS" -- 2>&1 || true
}
if [[ -n "$SYSLINK" ]]; then
    mkdir -p "$WS/.venv/bin"
    ln -sf "$SYSLINK" "$WS/.venv/bin/python3"
    out="$(syslink_run "$TOOLBIN")"
    if echo "$out" | grep -q "IS_SANDBOX=1"; then
        ok "bwrap auto-mount skips system-root symlink targets (workspace scan)"
    else
        bad "bwrap auto-mount did not skip $SYSLINK (workspace scan: $out)"
    fi
    rm -f "$WS/.venv/bin/python3"
    rmdir "$WS/.venv/bin" "$WS/.venv" 2>/dev/null || true
else
    skipmsg "no symlink under /usr/bin to exercise the system-root skip"
fi

# --- bwrap argv assembly: interactive vs detached, generated-file location ---
mkdir -p "$TMP/stub"
cat > "$TMP/stub/bwrap" <<'EOF'
#!/usr/bin/env bash
printf '%s\0' "$@" > "$BWRAP_ARGS_OUT"
# The launcher's exit trap deletes its generated gitconfig, so preserve the
# copy the argv points at for the content assertions below.
prev=""
for a in "$@"; do
    if [[ "$a" == /run/ai-sandbox/gitconfig && -n "$prev" ]]; then
        cp -- "$prev" "$BWRAP_ARGS_OUT.gitconfig" 2>/dev/null || true
    fi
    prev="$a"
done
exit 0
EOF
cat > "$TMP/stub/opencode" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$TMP/stub/bwrap" "$TMP/stub/opencode"

bwrap_argv_run() {  # ARGS_OUT [extra env...]
    local args_out="$1"; shift
    env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" \
        PATH="$TMP/stub:$PATH" BWRAP_ARGS_OUT="$args_out" "$@" \
        SANDBOX_PROGRESS=false SANDBOX_CLEANUP=false SANDBOX_UID=1234 SANDBOX_GID=1234 \
        SANDBOX_USERNAME=tester SANDBOX_HOME=/home/tester SANDBOX_PROXY_ENV_PASSTHROUGH=false \
        SANDBOX_BWRAP_READ_HOME=false AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" \
        bash "$LAUNCHER" --runtime bwrap --tool opencode "$WS" >/dev/null 2>&1
}

# Interactive runs keep --die-with-parent (regression lock).
ARGS="$TMP/bwrap-args-interactive"
bwrap_argv_run "$ARGS"
if tr '\0' ' ' < "$ARGS" | grep -q -- '--die-with-parent'; then
    ok "bwrap interactive argv keeps --die-with-parent"
else
    bad "bwrap interactive argv lost --die-with-parent: $(tr '\0' ' ' < "$ARGS")"
fi
BWRAP_ARGV_JOINED="$(tr '\0' ' ' < "$ARGS")"
[[ "$BWRAP_ARGV_JOINED" == *"--ro-bind"*"/run/ai-sandbox/environment.md"*"--ro-bind"*"/run/ai-sandbox/environment-brief.md"* ]] &&
    ok "bwrap argv binds the sandbox note and brief" ||
    bad "bwrap argv environment note/brief: $BWRAP_ARGV_JOINED"
[[ "$BWRAP_ARGV_JOINED" == *"--setenv OPENCODE_CONFIG_CONTENT"*"/run/ai-sandbox/environment-brief.md"* ]] &&
    ok "bwrap argv adds the brief (not the full note) to OpenCode's instructions" ||
    bad "bwrap argv OpenCode environment instructions: $BWRAP_ARGV_JOINED"

# Config-dir scan: the same skip applies to a skill symlink pointing into a
# system root that is already visible in the namespace.
if [[ -n "$SYSLINK" ]]; then
    OC_CFG="$TMP/home/.config/opencode"
    mkdir -p "$OC_CFG/skills"
    ln -sf "$SYSLINK" "$OC_CFG/skills/syslink"
    ARGS_CFG="$TMP/bwrap-args-syslink-config"
    bwrap_argv_run "$ARGS_CFG"
    if tr '\0' '\n' < "$ARGS_CFG" | grep -Fxq -- "$SYSLINK"; then
        bad "bwrap auto-mount did not skip $SYSLINK (config scan)"
    else
        ok "bwrap auto-mount skips system-root symlink targets (config scan)"
    fi
    rm -f "$OC_CFG/skills/syslink"
fi

# BWRAP_DETACHED omits --die-with-parent (the detached-server mode).
ARGS2="$TMP/bwrap-args-detached"
bwrap_argv_run "$ARGS2" BWRAP_DETACHED=true
if tr '\0' ' ' < "$ARGS2" | grep -q -- '--die-with-parent'; then
    bad "bwrap detached argv still has --die-with-parent"
else
    ok "bwrap detached argv omits --die-with-parent"
fi

# BWRAP_GENERATED_DIR relocates the generated gitconfig into that directory.
GEN="$TMP/generated"; mkdir -p "$GEN"
ARGS3="$TMP/bwrap-args-generated"
bwrap_argv_run "$ARGS3" BWRAP_GENERATED_DIR="$GEN"
if tr '\0' ' ' < "$ARGS3" | grep -q -- "$GEN/gitconfig"; then
    ok "bwrap generated gitconfig honors BWRAP_GENERATED_DIR"
else
    bad "bwrap generated gitconfig ignored BWRAP_GENERATED_DIR: $(tr '\0' ' ' < "$ARGS3")"
fi

# The generated system config must block pushes only: pushInsteadOf (not
# insteadOf, which would break clone/fetch) plus the push-rejecting ssh wrapper.
GITCONFIG_PATH="$ARGS3.gitconfig"
if [[ -f "$GITCONFIG_PATH" ]]; then
    ok "bwrap generated gitconfig file exists"
else
    bad "bwrap generated gitconfig file is missing (path: $GITCONFIG_PATH)"
    GITCONFIG_PATH=""
fi
if [[ -n "$GITCONFIG_PATH" ]] && grep -q "pushInsteadOf = https://github.com/" "$GITCONFIG_PATH"; then
    ok "bwrap generated gitconfig rewrites GitHub push URLs"
else
    bad "bwrap generated gitconfig push rewrite"
fi
if [[ -n "$GITCONFIG_PATH" ]] && grep -q "^[[:space:]]*insteadOf" "$GITCONFIG_PATH"; then
    bad "bwrap generated gitconfig rewrites fetch URLs too (insteadOf is push-breaking)"
else
    ok "bwrap generated gitconfig leaves fetch URLs alone"
fi
if tr '\0' ' ' < "$ARGS3" | grep -q -- 'ai-sandbox-ssh'; then
    ok "bwrap binds the ssh wrapper"
else
    bad "bwrap ssh wrapper bind: $(tr '\0' ' ' < "$ARGS3")"
fi

# --- detached bwrap serve lifecycle with a fake opencode (real bwrap) ---
if command -v node >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
    FAKE="$TMP/fakebin"; mkdir -p "$FAKE"
    cat > "$FAKE/opencode" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "opencode v2.0.26"; exit 0; fi
if [[ "${1:-}" == "serve" ]]; then
  mkdir -p "$HOME/.cache/opencode" && printf 'serve write\n' > "$HOME/.cache/opencode/serve-write.txt"
  host=127.0.0.1; port=0
  while (($#)); do case "$1" in --hostname) host="$2"; shift 2 ;; --port) port="$2"; shift 2 ;; *) shift ;; esac; done
  exec node -e '
    const http=require("http"),port=+process.argv[1],host=process.argv[2];
    const user=process.env.OPENCODE_SERVER_USERNAME||"opencode";
    const pass=process.env.OPENCODE_SERVER_PASSWORD||process.env.OPENCODE_PASSWORD||"";
    http.createServer((req,res)=>{
      const want="Basic "+Buffer.from(user+":"+pass).toString("base64");
      res.writeHead((req.headers.authorization||"")===want?200:401); res.end("ok");
    }).listen(port,host);
  ' "$port" "$host"
fi
exit 1
EOF
    chmod +x "$FAKE/opencode"

    SWS="$TMP/serve-ws"; mkdir -p "$SWS"
    env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" \
        PATH="$FAKE:$PATH" SANDBOX_PROGRESS=false SANDBOX_CLEANUP=false \
        SANDBOX_PROXY_ENV_PASSTHROUGH=false \
        SANDBOX_UID=1234 SANDBOX_GID=1234 SANDBOX_USERNAME=tester SANDBOX_HOME=/home/tester \
        SANDBOX_BWRAP_PASSTHROUGH="$FAKE" \
        SANDBOX_BWRAP_READ_HOME=true \
        OPENCODE_SERVER_PASSWORD= OPENCODE_PASSWORD="test password" \
        AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" \
        bash "$OC_LAUNCHER" serve start --runtime bwrap --tool opencode --hostname 0.0.0.0 --port 4613 "$SWS" \
        >/dev/null 2>"$TMP/serve.err"

    if curl -sf -u "opencode:test password" "http://127.0.0.1:4613/api/info" >/dev/null 2>&1; then
        ok "bwrap serve start: detached server reachable on host loopback"
    else
        bad "bwrap serve start: server not reachable ($(cat "$TMP/serve.err"))"
    fi

    # The detached server's read-home layer is under its workspace state dir,
    # reported at start, and kept after stop for inspection.
    SERVE_STATE_FILE="$(find "$TMP/home/.local/state/ai-sandbox/serve" -name serve.state -print -quit 2>/dev/null)"
    SERVE_HOME_SESSION="$(sed -n 's/^home_session=//p' "$SERVE_STATE_FILE" 2>/dev/null)"
    if [[ -n "$SERVE_HOME_SESSION" && -d "$SERVE_HOME_SESSION" &&
          "$SERVE_HOME_SESSION" == "$TMP/home/.local/state/ai-sandbox/runtime/bwrap/"*/sessions/session.* ]] &&
        grep -q "read-home session layer at .*/session\." "$TMP/serve.err"; then
        ok "bwrap serve start: the detached server records and reports its session layer"
    else
        bad "bwrap serve start: session layer not recorded/reported ($(cat "$SERVE_STATE_FILE" 2>/dev/null); $(cat "$TMP/serve.err"))"
    fi

    env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" \
        SANDBOX_UID=1234 SANDBOX_GID=1234 SANDBOX_USERNAME=tester SANDBOX_HOME=/home/tester \
        AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" \
        bash "$OC_LAUNCHER" serve stop --tool opencode "$SWS" >/dev/null 2>"$TMP/serve-stop.err"
    sleep 0.5
    if curl -sf --max-time 2 "http://127.0.0.1:4613/api/info" >/dev/null 2>&1; then
        bad "bwrap serve stop: server still answering"
    else
        ok "bwrap serve stop: detached server torn down"
    fi
    if [[ -n "$SERVE_HOME_SESSION" && -d "$SERVE_HOME_SESSION" ]] &&
        grep -q "read-home writes kept at .*/session\." "$TMP/serve-stop.err"; then
        ok "bwrap serve stop: the session layer is kept and reported"
    else
        bad "bwrap serve stop: session layer not kept/reported ($SERVE_HOME_SESSION; $(cat "$TMP/serve-stop.err"))"
    fi
else
    skipmsg "node or curl unavailable for the fake server"
fi

echo "$pass passed, $fail failed, $skip skipped"
[[ $fail -eq 0 ]]
