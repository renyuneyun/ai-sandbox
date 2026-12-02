#!/usr/bin/env bash
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LAUNCHER="$ROOT/bin/oc-sandbox"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/home" "$TMP/project"

cat > "$TMP/bin/docker" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "info" ]; then exit 0; fi
printf '%s\0' "$@" >> "$DOCKER_CALLS"
printf '\n' >> "$DOCKER_CALLS"
case " $* " in
  *" container inspect "*) [[ "${DOCKER_EXISTS:-0}" == 1 ]]; exit $? ;;
esac
if [[ "$1" == inspect ]]; then
  if [[ " $* " == *State.Running* ]]; then
    echo "${DOCKER_RUNNING:-true}"
    exit 0
  fi
  [[ "${DOCKER_EXISTS:-0}" == 1 ]] || exit 1
  case " $* " in
    *ai-sandbox.serve.port*) echo 4096 ;;
    *ai-sandbox.serve.hostname*) echo "${DOCKER_STUB_HOSTNAME:-10.44.55.66}" ;;
    *ai-sandbox.serve.package*) echo "${DOCKER_STUB_PACKAGE:-opencode-ai@1.18.31}" ;;
  esac
fi
if [[ "$1" == exec && "${DOCKER_HEALTH_FAIL:-0}" == 1 ]]; then
  exit 1
fi
if [[ " $* " == *" run "* ]]; then
  echo "COMPOSE_NOISE_MARKER" >&2
fi
if [[ "$1" == rm && "${DOCKER_RM_FAIL:-0}" == 1 ]]; then
  echo "RM_ERROR_MARKER" >&2
  exit 1
fi
if [[ " $* " == *" run --remove-orphans -d "* && "${DOCKER_START_FAIL:-0}" == 1 ]]; then
  exit 1
fi
EOF
chmod +x "$TMP/bin/docker"

run_launcher() {
  : > "$TMP/calls"
  env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" \
    PATH="$TMP/bin:$PATH" DOCKER_CALLS="$TMP/calls" \
    SANDBOX_PROGRESS=false SANDBOX_CLEANUP=false \
    SANDBOX_RUNTIME=${TEST_SANDBOX_RUNTIME:-docker} \
    SANDBOX_UID=1234 SANDBOX_GID=1234 SANDBOX_USERNAME=tester SANDBOX_HOME=/home/tester \
    OPENCODE_VERSION=1.18.31 OPENCODE_SERVER_PASSWORD="${TEST_SERVER_PASSWORD-test password}" \
    OPENCODE_PASSWORD="${TEST_OPENCODE_PASSWORD-}" \
    DOCKER_EXISTS="${TEST_DOCKER_EXISTS:-0}" \
    DOCKER_START_FAIL="${TEST_DOCKER_START_FAIL:-0}" \
    DOCKER_HEALTH_FAIL="${TEST_DOCKER_HEALTH_FAIL:-0}" \
    DOCKER_RUNNING="${TEST_DOCKER_RUNNING:-true}" \
    DOCKER_STUB_HOSTNAME="${TEST_DOCKER_STUB_HOSTNAME:-10.44.55.66}" \
    DOCKER_STUB_PACKAGE="${DOCKER_STUB_PACKAGE-}" \
    DOCKER_RM_FAIL="${TEST_DOCKER_RM_FAIL:-0}" \
    SANDBOX_PROGRESS="${TEST_SANDBOX_PROGRESS:-false}" \
    AI_SANDBOX_DIR="$ROOT/share/ai-sandbox" \
    bash "$LAUNCHER" "$@" >"$TMP/out" 2>"$TMP/err"
}

fail=0

# --- bwrap serve stubs and helpers ---
cat > "$TMP/bin/bwrap" <<'EOF'
#!/usr/bin/env bash
printf '%s\0' "$@" >> "$BWRAP_CALLS"; printf '\n' >> "$BWRAP_CALLS"
case " $* " in
  *"/bin/true"*) exit 0 ;;
  *" serve "*|*" web "*) exec sleep 60 ;;
esac
exit 0
EOF
cat > "$TMP/bin/opencode" <<'EOF'
#!/usr/bin/env bash
echo "opencode v${OPENCODE_STUB_VERSION:-2.0.26}"
EOF
cat > "$TMP/bin/node" <<'EOF'
#!/usr/bin/env bash
if [[ "${NODE_STUB_RC:-0}" != 0 ]]; then
  pg="$(cat "$HOME"/.local/state/ai-sandbox/serve/*/server.pgid 2>/dev/null | head -1)"
  [[ -n "$pg" ]] && kill -KILL -- "-$pg" 2>/dev/null
  exit "$NODE_STUB_RC"
fi
exit 0
EOF
chmod +x "$TMP/bin/bwrap" "$TMP/bin/opencode" "$TMP/bin/node"

run_bwrap() {  # ARGS...
  : > "$TMP/bwcalls"
  env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" \
    PATH="$TMP/bin:$PATH" BWRAP_CALLS="$TMP/bwcalls" \
    SANDBOX_PROGRESS=false SANDBOX_CLEANUP=false \
    SANDBOX_RUNTIME=${TEST_SANDBOX_RUNTIME:-docker} \
    SANDBOX_UID=1234 SANDBOX_GID=1234 SANDBOX_USERNAME=tester SANDBOX_HOME=/home/tester \
    OPENCODE_STUB_VERSION="${OPENCODE_STUB_VERSION:-2.0.26}" \
    NODE_STUB_RC="${NODE_STUB_RC:-0}" \
    OPENCODE_SERVER_PASSWORD="${TEST_SERVER_PASSWORD-test password}" \
    OPENCODE_PASSWORD="${TEST_PASSWORD-}" \
    AI_SANDBOX_DIR="$ROOT/share/ai-sandbox" \
    bash "$LAUNCHER" "$@" >"$TMP/out" 2>"$TMP/err"
}

serve_state_path() {
  local h
  h="$(printf '%s' "$TMP/project" | git hash-object --stdin)"
  printf '%s/ai-sandbox/serve/ai-sandbox-serve-1234-%s/serve.state' \
    "$TMP/home/.local/state" "${h:0:12}"
}

cleanup_bwrap() {
  local sf pgid
  sf="$(serve_state_path)"
  pgid="$(sed -n 's/^pgid=//p' "$sf" 2>/dev/null)"
  [[ -n "$pgid" ]] && kill -KILL -- "-$pgid" 2>/dev/null || true
  rm -rf "$TMP/home/.local/state"
}

# --- seatbelt serve stubs ---
# shellcheck source=/dev/null
source "$LAUNCHER"

cat > "$TMP/bin/sandbox-exec" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
  case "$a" in
    *"(deny default)"*) exit 1 ;;
    *"(allow default)"*) exit 0 ;;
  esac
done
printf '%s\0' "$@" >> "$SEATBELT_CALLS"; printf '\n' >> "$SEATBELT_CALLS"
case " $* " in
  *" serve "*) exec sleep 60 ;;
esac
exit 0
EOF
chmod +x "$TMP/bin/sandbox-exec"

run_seatbelt() {  # ARGS...
  : > "$TMP/sbcalls"
  env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" \
    PATH="$TMP/bin:$PATH" SEATBELT_CALLS="$TMP/sbcalls" \
    SANDBOX_PROGRESS=false SANDBOX_CLEANUP=false SANDBOX_UID=1234 SANDBOX_GID=20 \
    SANDBOX_USERNAME=tester SANDBOX_HOME=/Users/tester \
    OPENCODE_STUB_VERSION="${OPENCODE_STUB_VERSION:-2.0.26}" \
    NODE_STUB_RC="${NODE_STUB_RC:-0}" \
    OPENCODE_SERVER_PASSWORD="${TEST_SERVER_PASSWORD-test password}" \
    OPENCODE_PASSWORD="${TEST_PASSWORD-}" \
    SANDBOX_RUNTIME=seatbelt AI_SANDBOX_PLATFORM=macos \
    SEATBELT_EXEC="$TMP/bin/sandbox-exec" \
    AI_SANDBOX_DIR="$ROOT/share/ai-sandbox" \
    bash "$LAUNCHER" "$@" >"$TMP/out" 2>"$TMP/err"
}

cleanup_seatbelt() {
  local sf pgid
  sf="$(serve_state_path)"
  pgid="$(sed -n 's/^pgid=//p' "$sf" 2>/dev/null)"
  [[ -n "$pgid" ]] && kill -KILL -- "-$pgid" 2>/dev/null || true
  rm -rf "$TMP/home/.local/state"
}

# --- seatbelt serve start: detached, state records runtime=seatbelt ---
if run_seatbelt serve start --runtime seatbelt --tool opencode --hostname lo --port 4096 "$TMP/project"; then
  sf="$(serve_state_path)"; ok=1
  grep -qx 'runtime=seatbelt' "$sf" 2>/dev/null || ok=0
  grep -q '^pgid=' "$sf" 2>/dev/null || ok=0
  tr '\0' ' ' < "$TMP/sbcalls" | grep -q -- '-f ' || ok=0
  tr '\0' ' ' < "$TMP/sbcalls" | grep -q -- 'serve --hostname 127.0.0.1 --port 4096' || ok=0
  if [[ "$ok" == 1 ]]; then echo 'PASS: seatbelt serve start is detached with state'
  else echo "FAIL: seatbelt serve argv/state: $(tr '\0' ' ' < "$TMP/sbcalls") | $(cat "$sf" 2>/dev/null)"; fail=1; fi
else
  echo "FAIL: seatbelt serve start failed: $(cat "$TMP/err")"; fail=1
fi

if tr '\0' '\n' < "$TMP/sbcalls" | grep -q 'test password'; then
  echo 'FAIL: seatbelt server password leaked into argv'; fail=1
else
  echo 'PASS: seatbelt serve password is absent from argv'
fi
cleanup_seatbelt

# seatbelt attach uses the recorded backend without --runtime.
if run_seatbelt serve start --runtime seatbelt --tool opencode "$TMP/project"; then
  : > "$TMP/sbcalls"
  if run_seatbelt serve attach --tool opencode "$TMP/project"; then
    tr '\0' ' ' < "$TMP/sbcalls" | grep -q -- '--server http://127.0.0.1:4096' &&
      echo 'PASS: seatbelt attach builds an interactive sandbox' ||
      { echo "FAIL: seatbelt attach argv: $(tr '\0' ' ' < "$TMP/sbcalls")"; fail=1; }
  else
    echo "FAIL: seatbelt attach failed: $(cat "$TMP/err")"; fail=1
  fi
else
  echo "FAIL: seatbelt attach setup failed: $(cat "$TMP/err")"; fail=1
fi
cleanup_seatbelt

# stop after the recorded process is already gone is a successful no-op.
if run_seatbelt serve start --runtime seatbelt --tool opencode "$TMP/project"; then
  state_dir="$(dirname "$(serve_state_path)")"
  cleanup_seatbelt
  mkdir -p "$state_dir"
  printf 'runtime=seatbelt\npgid=999999\n' > "$state_dir/serve.state"
  run_seatbelt serve stop --tool opencode "$TMP/project" ||
    { echo "FAIL: seatbelt stop of a dead server failed: $(cat "$TMP/err")"; fail=1; }
fi

# A second stop on a macOS host without Docker at all is still a no-op.
mkdir -p "$TMP/nodocker"
for _cmd in bash sh git uname id grep head sed cat tr cut dirname basename mkdir rm chmod mktemp sleep; do
  _p="$(command -v "$_cmd" 2>/dev/null)" && ln -sf "$_p" "$TMP/nodocker/$_cmd"
done
ln -sf "$TMP/bin/opencode" "$TMP/nodocker/opencode"
: > "$TMP/out"; : > "$TMP/err"
env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" PATH="$TMP/nodocker" \
  SANDBOX_PROGRESS=false SANDBOX_UID=1234 SANDBOX_GID=20 SANDBOX_USERNAME=tester \
  SANDBOX_HOME=/Users/tester SANDBOX_RUNTIME=seatbelt AI_SANDBOX_PLATFORM=macos \
  SEATBELT_EXEC="$TMP/bin/sandbox-exec" OPENCODE_VERSION=2.0.26 \
  AI_SANDBOX_DIR="$ROOT/share/ai-sandbox" \
  bash "$LAUNCHER" serve stop --tool opencode "$TMP/project" >"$TMP/out" 2>"$TMP/err"
nodocker_rc=$?
if [[ "$nodocker_rc" == 0 && "$(cat "$TMP/out")$(cat "$TMP/err")" == *"already stopped"* ]]; then
  echo 'PASS: seatbelt stop without Docker is a successful no-op'
else
  echo "FAIL: seatbelt stop without Docker: rc=$nodocker_rc out=$(cat "$TMP/out") err=$(cat "$TMP/err")"; fail=1
fi

# --- host_detach fallback (macOS has no setsid) ---
mkdir -p "$TMP/nosetsid"
ln -sf "$(command -v bash)" "$TMP/nosetsid/bash"
ln -sf /bin/sh "$TMP/nosetsid/sh"
pgfile="$TMP/hd.pgid"; logfile="$TMP/hd.log"
PATH="$TMP/nosetsid" host_detach "$pgfile" "$logfile" /bin/sleep 30
for i in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$pgfile" ]] && break; sleep 0.1; done
hd_pg="$(cat "$pgfile" 2>/dev/null)"
if [[ -n "$hd_pg" ]] && kill -0 -- "-$hd_pg" 2>/dev/null; then
  echo 'PASS: host_detach fallback records a live process group'
  kill -TERM -- "-$hd_pg" 2>/dev/null || true
else
  echo 'FAIL: host_detach fallback did not record a live process group'; fail=1
fi

# --- serve start --runtime bwrap: detached, no --die-with-parent, state written ---
if run_bwrap serve start --runtime bwrap --tool opencode --hostname 0.0.0.0 --port 4096 "$TMP/project"; then
  sf="$(serve_state_path)"; ok=1
  tr '\0' ' ' < "$TMP/bwcalls" | grep -q -- '--unshare-all' || ok=0
  ! tr '\0' ' ' < "$TMP/bwcalls" | grep -q -- '--die-with-parent' || ok=0
  tr '\0' ' ' < "$TMP/bwcalls" | grep -q -- 'serve --hostname 0.0.0.0 --port 4096' || ok=0
  tr '\0' ' ' < "$TMP/bwcalls" | grep -q -- '--ro-bind .* /run/ai-sandbox/environment.md' || ok=0
  tr '\0' ' ' < "$TMP/bwcalls" | grep -q -- '--ro-bind .* /run/ai-sandbox/environment-brief.md' || ok=0
  tr '\0' ' ' < "$TMP/bwcalls" | grep -q -- '--setenv OPENCODE_CONFIG_CONTENT' || ok=0
  tr '\0' ' ' < "$TMP/bwcalls" | grep -q -- '/run/ai-sandbox/environment-brief.md' || ok=0
  grep -qx 'runtime=bwrap' "$sf" 2>/dev/null || ok=0
  grep -q '^pgid=' "$sf" 2>/dev/null || ok=0
  grep -qF "workspace=$TMP/project" "$sf" 2>/dev/null || ok=0
  if [[ "$ok" == 1 ]]; then echo 'PASS: bwrap serve start is detached with state'
  else echo "FAIL: bwrap serve argv/state: $(tr '\0' ' ' < "$TMP/bwcalls") | $(cat "$sf" 2>/dev/null) | err=$(cat "$TMP/err")"; fail=1; fi
else
  echo "FAIL: bwrap serve start failed: $(cat "$TMP/err")"; fail=1
fi
cleanup_bwrap

# --- the password value never appears in any argv ---
run_bwrap serve start --runtime bwrap --tool opencode "$TMP/project" || true
if tr '\0' '\n' < "$TMP/bwcalls" | grep -q 'test password'; then
  echo 'FAIL: server password leaked into bwrap argv'; fail=1
else
  echo 'PASS: server password is absent from bwrap argv'
fi
cleanup_bwrap

# --- v1 host version selects web + /global/health ---
OPENCODE_STUB_VERSION=1.18.31
if run_bwrap serve start --runtime bwrap --tool opencode "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/bwcalls" | grep -q ' web --hostname'; then
    echo 'PASS: bwrap v1 uses the web command'
  else echo "FAIL: bwrap v1 command: $(tr '\0' ' ' < "$TMP/bwcalls")"; fail=1; fi
else
  echo "FAIL: bwrap v1 start failed: $(cat "$TMP/err")"; fail=1
fi
unset OPENCODE_STUB_VERSION
cleanup_bwrap

# --- a server that never becomes ready is recorded and stoppable ---
NODE_STUB_RC=1
run_bwrap serve start --runtime bwrap --tool opencode "$TMP/project" && start_rc=0 || start_rc=$?
sf="$(serve_state_path)"
if [[ "$start_rc" != 0 && -f "$sf" ]]; then
  if run_bwrap serve stop --tool opencode "$TMP/project"; then
    if grep -qF 'oc-sandbox: OpenCode server is already stopped' "$TMP/out" && \
       grep -qF "  Workspace: $TMP/project" "$TMP/out"; then
      echo 'PASS: a dead bwrap server record is cleaned up as already stopped'
    else
      echo "FAIL: bwrap stop output: $(cat "$TMP/out")"; fail=1
    fi
  else echo "FAIL: stop of never-ready server: $(cat "$TMP/err")"; fail=1; fi
  if run_bwrap serve stop --tool opencode "$TMP/project"; then
    if grep -qF 'oc-sandbox: OpenCode server is already stopped' "$TMP/out"; then
      echo 'PASS: bwrap stop is idempotent after the state is removed'
    else
      echo "FAIL: second bwrap stop output: $(cat "$TMP/out")"; fail=1
    fi
  else echo 'FAIL: second bwrap stop exited non-zero'; fail=1; fi
else
  echo "FAIL: never-ready start left no state (rc=$start_rc): $(cat "$TMP/err")"; fail=1
fi
unset NODE_STUB_RC
cleanup_bwrap

# --- a version pin is warned as ignored and the connect message follows the host version ---
if run_bwrap serve start --runtime bwrap --tool opencode@1.18.31 "$TMP/project"; then
  ok=1
  grep -q 'version pins are ignored' "$TMP/err" || ok=0
  grep -qF '  Attach:   oc-sandbox serve attach' "$TMP/out" || ok=0
  grep -qF '  Login:    opencode / $OPENCODE_SERVER_PASSWORD' "$TMP/out" || ok=0
  if [[ "$ok" == 1 ]]; then echo 'PASS: bwrap serve warns on a version pin and follows the host version'
  else echo "FAIL: pin warning/connect message: err=[$(cat "$TMP/err")] out=[$(cat "$TMP/out")]"; fail=1; fi
else
  echo "FAIL: pinned bwrap start failed: $(cat "$TMP/err")"; fail=1
fi
cleanup_bwrap

if run_launcher serve start --tool opencode --hostname 10.44.55.66 --port 4096 "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'run --remove-orphans -d .*opencode-ai@1.18.31 web --hostname 10.44.55.66 --port 4096'; then
    echo 'PASS: detached web server starts in the sandbox'
  else
    echo 'FAIL: detached web server command'; fail=1
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -q -- '-e OPENCODE_SERVER_PASSWORD'; then
    echo 'PASS: server password is forwarded by name'
  else
    echo 'FAIL: server password forwarding'; fail=1
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -qF -- ':/etc/ai-sandbox/environment.md:ro' &&
      tr '\0' ' ' < "$TMP/calls" | grep -qF -- ':/etc/ai-sandbox/environment-brief.md:ro' &&
      tr '\0' ' ' < "$TMP/calls" | grep -qF 'OPENCODE_CONFIG_CONTENT={"instructions":["/etc/ai-sandbox/environment-brief.md"]}'; then
    echo 'PASS: Docker server receives the sandbox environment note'
  else
    echo 'FAIL: Docker server environment note'; fail=1
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -q -- '--label ai-sandbox.serve.hostname=10.44.55.66'; then
    echo 'PASS: server bind address is recorded for attach'
  else
    echo 'FAIL: server bind address metadata'; fail=1
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -qF -- "--label ai-sandbox.serve.workspace=$TMP/project"; then
    echo 'PASS: server workspace is recorded (docker)'
  else
    echo 'FAIL: docker workspace label'; fail=1
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -q -- '--auto web'; then
    echo 'FAIL: TUI-only flag reached web server'; fail=1
  else
    echo 'PASS: web server omits TUI-only flag'
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -q '/global/health'; then
    echo 'PASS: v1 server health-checks /global/health'
  else
    echo 'FAIL: v1 health path'; fail=1
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -q -- 'run --remove-orphans'; then
    echo 'PASS: serve run reclaims stopped server orphan containers'
  else
    echo 'FAIL: serve run omits --remove-orphans'; fail=1
  fi
  if grep -q 'test password' "$TMP/calls"; then
    echo 'FAIL: password appeared in Docker arguments'; fail=1
  fi
  if grep -q 'COMPOSE_NOISE_MARKER' "$TMP/err"; then
    echo 'FAIL: Compose success output leaked to the terminal'; fail=1
  else
    echo 'PASS: serve start suppresses Compose success output'
  fi
else
  echo "FAIL: start rejected: $(cat "$TMP/err")"; fail=1
fi

# --opt=value (single-token "=") form is accepted for serve the same as "--opt value".
if run_launcher serve start --tool=opencode --hostname=10.44.55.66 --port=5080 "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'run --remove-orphans -d .*opencode-ai@1.18.31 web --hostname 10.44.55.66 --port 5080'; then
    echo 'PASS: detached server starts with --opt=value equals form'
  else
    echo 'FAIL: equals form server command'; fail=1
  fi
else
  echo "FAIL: equals form start rejected: $(cat "$TMP/err")"; fail=1
fi

if run_launcher serve start "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'opencode-ai@1.18.31 web --hostname 0.0.0.0 --port 4096'; then
    echo 'PASS: default bind accepts host, LAN, and ZeroTier interfaces'
  else
    echo 'FAIL: default bind address or port'; fail=1
  fi
  if grep -qF '  URL:      http://127.0.0.1:4096 (all interfaces)' "$TMP/out"; then
    echo 'PASS: all-interface server prints the loopback URL with an access note'
  else
    echo "FAIL: all-interface ready URL: $(cat "$TMP/out")"; fail=1
  fi
else
  echo 'FAIL: default server start rejected'; fail=1
fi

TEST_DOCKER_EXISTS=1
TEST_DOCKER_STUB_HOSTNAME=0.0.0.0
if run_launcher serve attach "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'attach http://127.0.0.1:4096'; then
    echo 'PASS: attach reaches an all-interface server over loopback'
  else
    echo 'FAIL: all-interface attach address'; fail=1
  fi
else
  echo 'FAIL: all-interface attach rejected'; fail=1
fi
unset TEST_DOCKER_EXISTS TEST_DOCKER_STUB_HOSTNAME

if run_launcher serve start --hostname lo "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'web --hostname 127.0.0.1 --port 4096'; then
    echo 'PASS: lo shorthand binds loopback only'
  else
    echo 'FAIL: lo shorthand'; fail=1
  fi
  ok=1
  grep -qF 'oc-sandbox: OpenCode server ready' "$TMP/out" || ok=0
  grep -qF '  URL:      http://127.0.0.1:4096 (loopback only)' "$TMP/out" || ok=0
  grep -qF '  Login:    opencode / $OPENCODE_SERVER_PASSWORD' "$TMP/out" || ok=0
  grep -qF "  Attach:   oc-sandbox serve attach $TMP/project" "$TMP/out" || ok=0
  grep -qF "  Stop:     oc-sandbox serve stop $TMP/project" "$TMP/out" || ok=0
  if [[ "$ok" == 1 ]]; then
    echo 'PASS: serve start prints a compact ready block'
  else
    echo "FAIL: serve ready block: $(cat "$TMP/out")"; fail=1
  fi
else
  echo 'FAIL: lo shorthand rejected'; fail=1
fi

if run_launcher serve start --hostname local "$TMP/project"; then
  echo 'FAIL: obsolete local shorthand accepted'; fail=1
elif ! grep -q 'use lo' "$TMP/err"; then
  echo 'FAIL: obsolete local shorthand gives no replacement'; fail=1
else
  echo 'PASS: obsolete local shorthand points to lo'
fi

if run_launcher serve start --hostname all "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'web --hostname 0.0.0.0 --port 4096'; then
    echo 'PASS: all shorthand binds every IPv4 interface'
  else
    echo 'FAIL: all shorthand'; fail=1
  fi
else
  echo 'FAIL: all shorthand rejected'; fail=1
fi

if run_launcher serve start --tool opencode --headless --hostname 10.44.55.66 "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'opencode-ai@1.18.31 serve --hostname 10.44.55.66'; then
    echo 'PASS: headless mode starts the API server'
  else
    echo 'FAIL: headless mode command'; fail=1
  fi
else
  echo 'FAIL: headless start rejected'; fail=1
fi

# --- OpenCode v2 serve ---

if run_launcher serve start --tool opencode@2.0.0 --hostname 10.44.55.66 --port 4096 "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'run --remove-orphans -d .*@opencode/cli@2.0.0 serve --hostname 10.44.55.66 --port 4096'; then
    echo 'PASS: v2 detached server starts (serve)'
  else
    echo 'FAIL: v2 detached server command'; fail=1
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -q -- '-e OPENCODE_SERVER_PASSWORD'; then
    echo 'PASS: v2 forwards password by name'
  else
    echo 'FAIL: v2 password forwarding'; fail=1
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -q '/api/info'; then
    echo 'PASS: v2 server health-checks /api/info'
  else
    echo 'FAIL: v2 health path'; fail=1
  fi
  if tr '\0' ' ' < "$TMP/calls" | grep -q -- '--auto\|--standalone'; then
    echo 'FAIL: v2 serve leaked a TUI-only flag'; fail=1
  else
    echo 'PASS: v2 serve omits TUI-only flags'
  fi
  if grep -q 'test password' "$TMP/calls"; then
    echo 'FAIL: v2 password appeared in Docker arguments'; fail=1
  fi
else
  echo "FAIL: v2 start rejected: $(cat "$TMP/err")"; fail=1
fi

# --headless is a no-op for v2
if run_launcher serve start --tool opencode@2.0.0 --headless --hostname 10.44.55.66 "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q '@opencode/cli@2.0.0 serve ' && \
     ! tr '\0' ' ' < "$TMP/calls" | grep -q 'web'; then
    echo 'PASS: v2 --headless is a no-op (still runs serve)'
  else
    echo 'FAIL: v2 --headless handling'; fail=1
  fi
else
  echo 'FAIL: v2 headless start rejected'; fail=1
fi

# OPENCODE_PASSWORD alone is accepted and forwarded by name
TEST_SERVER_PASSWORD=''
TEST_OPENCODE_PASSWORD='v2secret'
if run_launcher serve start --tool opencode@2.0.0 --hostname 10.44.55.66 "$TMP/project"; then
  ok=1
  tr '\0' ' ' < "$TMP/calls" | grep -q -- '-e OPENCODE_PASSWORD' || ok=0
  tr '\0' ' ' < "$TMP/calls" | grep -q -- '-e OPENCODE_SERVER_PASSWORD' && ok=0
  grep -qF '  Login:    opencode / $OPENCODE_PASSWORD' "$TMP/out" || ok=0
  grep -qF '  Pair:     opencode pair --server http://10.44.55.66:4096' "$TMP/out" || ok=0
  if [[ "$ok" == 1 ]]; then
    echo 'PASS: v2 accepts OPENCODE_PASSWORD by name'
  else
    echo "FAIL: v2 OPENCODE_PASSWORD forwarding/ready block: $(cat "$TMP/out")"; fail=1
  fi
else
  echo "FAIL: v2 OPENCODE_PASSWORD start rejected: $(cat "$TMP/err")"; fail=1
fi
unset TEST_OPENCODE_PASSWORD TEST_SERVER_PASSWORD

# Neither password var set → rejected before Docker
TEST_SERVER_PASSWORD=''
TEST_OPENCODE_PASSWORD=''
if run_launcher serve start --tool opencode@2.0.0 --hostname 10.44.55.66 "$TMP/project"; then
  echo 'FAIL: v2 with no password env accepted'; fail=1
else
  if grep -q 'OPENCODE_PASSWORD or OPENCODE_SERVER_PASSWORD is required' "$TMP/err" && [[ ! -s "$TMP/calls" ]]; then
    echo 'PASS: v2 rejects missing password before Docker'
  else
    echo 'FAIL: v2 missing-password handling'; fail=1
  fi
fi
unset TEST_OPENCODE_PASSWORD TEST_SERVER_PASSWORD

# v2 attach connects via --server
TEST_DOCKER_EXISTS=1
DOCKER_STUB_PACKAGE='@opencode/cli@2.0.0'
if run_launcher serve attach --tool opencode@2.0.0 "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'exec -u 1234:1234 .*@opencode/cli@2.0.0 --server http://10.44.55.66:4096'; then
    echo 'PASS: v2 TUI attaches via --server'
  else
    echo 'FAIL: v2 attach command'; fail=1
  fi
else
  echo 'FAIL: v2 attach rejected'; fail=1
fi
unset TEST_DOCKER_EXISTS DOCKER_STUB_PACKAGE

TEST_DOCKER_EXISTS=1
TEST_SERVER_PASSWORD=''
if run_launcher serve attach --tool opencode "$TMP/project"; then
  if tr '\0' ' ' < "$TMP/calls" | grep -q 'exec -u 1234:1234 .*opencode-ai@1.18.31 attach http://10.44.55.66:4096'; then
    echo 'PASS: TUI attaches inside the running container'
  else
    echo 'FAIL: TUI attach command'; fail=1
  fi
else
  echo 'FAIL: TUI attach rejected'; fail=1
fi

TEST_DOCKER_EXISTS=1
TEST_SANDBOX_PROGRESS=true
if run_launcher serve stop --tool opencode "$TMP/project"; then
  ok=1
  tr '\0' ' ' < "$TMP/calls" | grep -q 'stop ai-sandbox-serve-1234-' || ok=0
  tr '\0' ' ' < "$TMP/calls" | grep -q 'rm ai-sandbox-serve-1234-' || ok=0
  grep -qF 'oc-sandbox: OpenCode server stopped' "$TMP/out" || ok=0
  grep -qF "  Workspace: $TMP/project" "$TMP/out" || ok=0
  grep -qF 'oc-sandbox: Stopping OpenCode server...' "$TMP/err" || ok=0
  grep -qF 'Checking tool and version' "$TMP/err" && ok=0
  if [[ "$ok" == 1 ]]; then
    echo 'PASS: stop uses a dedicated status line and prints a compact summary'
  else
    echo "FAIL: stop output: out=[$(cat "$TMP/out")] err=[$(cat "$TMP/err")]"; fail=1
  fi
else
  echo 'FAIL: stop rejected'; fail=1
fi

# Stopping an already-stopped server is a successful no-op.
TEST_DOCKER_EXISTS=0
if run_launcher serve stop --tool opencode "$TMP/project"; then
  if grep -qF 'oc-sandbox: OpenCode server is already stopped' "$TMP/out" && \
     grep -qF "  Workspace: $TMP/project" "$TMP/out"; then
    echo 'PASS: stop is idempotent when the server is already gone'
  else
    echo "FAIL: already-stopped output: $(cat "$TMP/out")"; fail=1
  fi
else
  echo 'FAIL: already-stopped stop exited non-zero'; fail=1
fi

# A real removal failure surfaces the Docker detail.
TEST_DOCKER_EXISTS=1
TEST_DOCKER_RM_FAIL=1
if run_launcher serve stop --tool opencode "$TMP/project"; then
  echo 'FAIL: failed stop reported success'; fail=1
else
  if grep -q 'could not remove the OpenCode server container' "$TMP/err" && \
     grep -q 'RM_ERROR_MARKER' "$TMP/err"; then
    echo 'PASS: failed stop shows the captured Docker detail'
  else
    echo "FAIL: failed-stop diagnostics: $(cat "$TMP/err")"; fail=1
  fi
fi
unset TEST_DOCKER_EXISTS TEST_DOCKER_RM_FAIL TEST_SANDBOX_PROGRESS
unset TEST_SERVER_PASSWORD

TEST_DOCKER_EXISTS=1
if run_launcher serve start --tool opencode --hostname 10.44.55.66 "$TMP/project"; then
  echo 'FAIL: duplicate start accepted'; fail=1
else
  if grep -q 'already exists' "$TMP/err"; then
    echo 'PASS: duplicate start rejected'
  else
    echo 'FAIL: duplicate start error'; fail=1
  fi
fi
unset TEST_DOCKER_EXISTS

TEST_SERVER_PASSWORD=''
if run_launcher serve start --hostname 10.44.55.66 "$TMP/project"; then
  echo 'FAIL: empty password accepted'; fail=1
else
  if grep -q 'OPENCODE_SERVER_PASSWORD is required' "$TMP/err" && [[ ! -s "$TMP/calls" ]]; then
    echo 'PASS: empty password rejected before Docker'
  else
    echo 'FAIL: empty password handling'; fail=1
  fi
fi
unset TEST_SERVER_PASSWORD

if run_launcher serve start --hostname 10.44.55.66 --port 0 "$TMP/project"; then
  echo 'FAIL: invalid port accepted'; fail=1
else
  if [[ ! -s "$TMP/calls" ]]; then
    echo 'PASS: invalid port rejected before Docker'
  else
    echo 'FAIL: invalid port reached Docker'; fail=1
  fi
fi

SANDBOX_GIT_POLICY_BLOCK='^stash pop' run_launcher serve start --hostname 10.44.55.66 "$TMP/project"
if find "$TMP/home/.local/state/ai-sandbox/serve" -name 'policy.*' | grep -q .; then
  echo 'PASS: detached server retains its mounted git policy'
else
  echo 'FAIL: git policy mount vanished after start'; fail=1
fi

TEST_DOCKER_EXISTS=1
run_launcher serve stop "$TMP/project"
if [[ ! -d "$TMP/home/.local/state/ai-sandbox/serve" ]] || \
   [[ -z "$(find "$TMP/home/.local/state/ai-sandbox/serve" -name 'policy.*')" ]]; then
  echo 'PASS: stop removes persisted policy files'
else
  echo 'FAIL: stop left policy files'; fail=1
fi
unset TEST_DOCKER_EXISTS

TEST_DOCKER_START_FAIL=1
if SANDBOX_GIT_POLICY_BLOCK='^stash pop' run_launcher serve start --hostname 10.44.55.66 "$TMP/project"; then
  echo 'FAIL: Docker startup failure was ignored'; fail=1
else
  if [[ ! -d "$TMP/home/.local/state/ai-sandbox/serve" ]] || \
     [[ -z "$(find "$TMP/home/.local/state/ai-sandbox/serve" -name 'policy.*')" ]]; then
    echo 'PASS: failed start cleans generated policy files'
  else
    echo 'FAIL: failed start left policy files'; fail=1
  fi
  if grep -q 'COMPOSE_NOISE_MARKER' "$TMP/err"; then
    echo 'PASS: failed start shows captured Docker output'
  else
    echo "FAIL: failed start hid Docker output: $(cat "$TMP/err")"; fail=1
  fi
fi

unset TEST_DOCKER_START_FAIL
TEST_DOCKER_HEALTH_FAIL=1
TEST_DOCKER_RUNNING=false
if run_launcher serve start --hostname 10.44.55.66 "$TMP/project"; then
  echo 'FAIL: exited server reported as ready'; fail=1
else
  if grep -q 'did not become ready' "$TMP/err"; then
    echo 'PASS: exited server reports startup failure'
  else
    echo 'FAIL: startup failure diagnostic'; fail=1
  fi
fi

TEST_DOCKER_HEALTH_FAIL=0
if run_launcher serve start --hostname 10.44.55.66 "$TMP/project"; then
  echo 'FAIL: stopped container accepted a port response from another process'; fail=1
else
  if grep -q 'did not become ready' "$TMP/err"; then
    echo 'PASS: startup requires the server container to remain running'
  else
    echo 'FAIL: stopped-container diagnostic'; fail=1
  fi
fi

# --- stop signals the recorded process group of a bwrap server ---
sf="$(serve_state_path)"; rm -rf "$(dirname "$sf")"; mkdir -p "$(dirname "$sf")"
setsid sh -c 'echo $$ > "$1"; exec sleep 300' _ "$TMP/live.pgid" &
sleep 0.3
livepgid="$(cat "$TMP/live.pgid")"
{
  echo "runtime=bwrap"; echo "package=@opencode/cli@2.0.26"
  echo "port=4096"; echo "hostname=0.0.0.0"
  echo "pgid=$livepgid"; echo "pw_var=OPENCODE_PASSWORD"
} > "$sf"
if run_launcher serve stop --tool opencode "$TMP/project"; then
  sleep 0.3
  if kill -0 -- "-$livepgid" 2>/dev/null; then
    echo 'FAIL: stopped bwrap server is still alive'; fail=1
    kill -KILL -- "-$livepgid" 2>/dev/null || true
  elif [[ ! -e "$(dirname "$sf")" ]]; then
    if grep -qF 'oc-sandbox: OpenCode server stopped' "$TMP/out"; then
      echo 'PASS: serve stop signals the recorded bwrap process group and cleans state'
    else
      echo "FAIL: live bwrap stop output: $(cat "$TMP/out")"; fail=1
    fi
  else
    echo 'FAIL: serve stop left the state dir'; fail=1
  fi
else
  echo "FAIL: bwrap stop failed: $(cat "$TMP/err")"; fail=1
  kill -KILL -- "-$livepgid" 2>/dev/null || true
fi

# --- attach builds the interactive sandbox with the recorded URL ---
sf="$(serve_state_path)"; rm -rf "$(dirname "$sf")"; mkdir -p "$(dirname "$sf")"
setsid sh -c 'echo $$ > "$1"; exec sleep 300' _ "$TMP/att.pgid" &
sleep 0.3
attpgid="$(cat "$TMP/att.pgid")"
{
  echo "runtime=bwrap"; echo "package=@opencode/cli@2.0.26"
  echo "port=4096"; echo "hostname=0.0.0.0"
  echo "pgid=$attpgid"; echo "pw_var=OPENCODE_PASSWORD"
} > "$sf"
if run_bwrap serve attach --tool opencode "$TMP/project"; then
  bw="$(tr '\0' ' ' < "$TMP/bwcalls")"
  if [[ "$bw" == *"--die-with-parent"* && "$bw" == *"--server http://127.0.0.1:4096"* ]]; then
    echo 'PASS: bwrap attach uses the interactive sandbox and recorded URL'
  else
    echo "FAIL: bwrap attach argv: $bw"; fail=1
  fi
else
  echo "FAIL: bwrap attach failed: $(cat "$TMP/err")"; fail=1
fi
kill -KILL -- "-$attpgid" 2>/dev/null || true
rm -rf "$TMP/home/.local/state"

exit "$fail"
