#!/usr/bin/env bash
set -u

# `asb openchamber start|stop` starts a sandboxed OpenCode server (Docker) and
# a host-side OpenChamber UI attached to it, with one command. These tests use
# stub `docker` and `openchamber` binaries to assert the wiring: server first,
# then the UI launched with the external-server environment, the resolved UI
# port captured for `stop`, and the security/validation guardrails.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LAUNCHER="$ROOT/bin/oc-sandbox"
TMP="$(mktemp -d)"
trap 'pkill -f "$TMP/fake-openchamber-app" 2>/dev/null || true; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/dockerbin" "$TMP/ocbin" "$TMP/home" "$TMP/project"

# --- stub OpenChamber.app executable (the macOS desktop fallback) ---
cat > "$TMP/fake-openchamber-app" <<'EOF'
#!/usr/bin/env bash
{
  printf 'OPENCODE_HOST=%s\n' "${OPENCODE_HOST-}"
  printf 'OPENCODE_SKIP_START=%s\n' "${OPENCODE_SKIP_START-}"
  printf 'OPENCODE_PASSWORD=%s\n' "${OPENCODE_PASSWORD-}"
  printf 'OPENCHAMBER_UI_PASSWORD=%s\n' "${OPENCHAMBER_UI_PASSWORD-}"
  printf 'OPENCHAMBER_DATA_DIR=%s\n' "${OPENCHAMBER_DATA_DIR-}"
} >> "$OPENCHAMBER_APP_ENV"
mkdir -p "$HOME/Library/Logs/OpenChamber"
printf '[info]  Web interface: http://127.0.0.1:%s\n' "${OPENCHAMBER_APP_PORT:-7123}" \
  >> "$HOME/Library/Logs/OpenChamber/main.log"
exec sleep 120
EOF
chmod +x "$TMP/fake-openchamber-app"

# --- stub docker (mirrors tests/serve/test.sh) ---
cat > "$TMP/dockerbin/docker" <<'EOF'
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
    *'.Config.Env'*) printf 'OPENCODE_PASSWORD=%s\nPATH=/usr/bin\n' "${DOCKER_STUB_PASSWORD:-opencode}" ;;
    *ai-sandbox.serve.port*) echo "${DOCKER_STUB_PORT:-4096}" ;;
    *ai-sandbox.serve.hostname*) echo "${DOCKER_STUB_HOSTNAME:-0.0.0.0}" ;;
    *ai-sandbox.serve.package*) echo "${DOCKER_STUB_PACKAGE:-@opencode/cli@2.0.0}" ;;
  esac
fi
EOF
chmod +x "$TMP/dockerbin/docker"

# --- stub openchamber ---
cat > "$TMP/ocbin/openchamber" <<'EOF'
#!/usr/bin/env bash
{
  printf '%s\0' "$@"
  printf '\n'
} >> "$OPENCHAMBER_ARGV"
{
  printf 'OPENCODE_HOST=%s\n' "${OPENCODE_HOST-}"
  printf 'OPENCODE_SKIP_START=%s\n' "${OPENCODE_SKIP_START-}"
  printf 'OPENCODE_PASSWORD=%s\n' "${OPENCODE_PASSWORD-}"
  printf 'OPENCHAMBER_DATA_DIR=%s\n' "${OPENCHAMBER_DATA_DIR-}"
  printf 'OPENCHAMBER_UI_PASSWORD=%s\n' "${OPENCHAMBER_UI_PASSWORD-}"
} >> "$OPENCHAMBER_ENV"

if [[ "${1:-}" == stop ]]; then
  exit 0
fi

port=""; prev=""
for a in "$@"; do
  [[ "$prev" == "--port" ]] && port="$a"
  prev="$a"
done
if [[ -n "$port" && "${STUB_PORT_BUSY:-0}" == 1 ]]; then
  echo "Port $port is already in use by another process." >&2
  exit 1
fi
if [[ -n "$port" ]]; then echo "$port"; else echo "${STUB_FREE_PORT:-3000}"; fi
EOF
chmod +x "$TMP/ocbin/openchamber"

run_launcher() {
  : > "$TMP/dcalls"; : > "$TMP/oargv"; : > "$TMP/oenv"
  env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" \
    PATH="${TEST_PATH_PREFIX:-$TMP/dockerbin:$TMP/ocbin}:$PATH" \
    DOCKER_CALLS="$TMP/dcalls" OPENCHAMBER_ARGV="$TMP/oargv" OPENCHAMBER_ENV="$TMP/oenv" \
    SANDBOX_PROGRESS="${TEST_SANDBOX_PROGRESS:-false}" SANDBOX_CLEANUP=false \
    SANDBOX_RUNTIME=${TEST_SANDBOX_RUNTIME:-docker} \
    SANDBOX_UID=1234 SANDBOX_GID=1234 SANDBOX_USERNAME=tester SANDBOX_HOME=/home/tester \
    OPENCODE_VERSION=1.18.31 \
    OPENCHAMBER_APP_ENV="$TMP/aenv" OPENCHAMBER_APP_PORT="${TEST_APP_PORT:-7123}" \
    OPENCODE_SERVER_PASSWORD="${TEST_SERVER_PASSWORD-test password}" \
    OPENCODE_PASSWORD="${TEST_OPENCODE_PASSWORD-}" \
    OPENCHAMBER_UI_PASSWORD="${TEST_UI_PASSWORD-ui pass}" \
    STUB_FREE_PORT="${TEST_STUB_FREE_PORT:-3000}" \
    STUB_PORT_BUSY="${TEST_STUB_PORT_BUSY:-0}" \
    DOCKER_EXISTS="${TEST_DOCKER_EXISTS:-0}" \
    DOCKER_RUNNING="${TEST_DOCKER_RUNNING:-true}" \
    DOCKER_STUB_PORT="${TEST_DOCKER_STUB_PORT:-4096}" \
    DOCKER_STUB_PACKAGE="${TEST_DOCKER_STUB_PACKAGE-}" \
    DOCKER_STUB_PASSWORD="${TEST_DOCKER_STUB_PASSWORD:-opencode}" \
    DOCKER_STUB_HOSTNAME="${TEST_DOCKER_STUB_HOSTNAME:-0.0.0.0}" \
    AI_SANDBOX_DIR="$ROOT/share/ai-sandbox" \
    bash "$LAUNCHER" "$@" >"$TMP/out" 2>"$TMP/err"
}

dcalls() { tr '\0' ' ' < "$TMP/dcalls"; }
oargv()  { tr '\0' ' ' < "$TMP/oargv"; }
oenv()   { grep "^$1=" "$TMP/oenv" 2>/dev/null | head -1 | cut -d= -f2-; }
state_port() { cat "$(find "$TMP/home/.local/state/ai-sandbox/serve" -name openchamber.port 2>/dev/null | head -1)" 2>/dev/null; }
state_field() {  # KEY
  local f
  f="$(find "$TMP/home/.local/state/ai-sandbox/serve" -name openchamber.state 2>/dev/null | head -1)"
  [[ -n "$f" ]] && sed -n "s/^$1=//p" "$f" | head -1
}

# --- bwrap harness (for --runtime bwrap) ---
mkdir -p "$TMP/bwrapbin"
cat > "$TMP/bwrapbin/bwrap" <<'EOF'
#!/usr/bin/env bash
printf '%s\0' "$@" >> "$BWRAP_CALLS"; printf '\n' >> "$BWRAP_CALLS"
case " $* " in
  *"/bin/true"*) exit 0 ;;
  *" serve "*|*" web "*) exec sleep 60 ;;
esac
exit 0
EOF
cat > "$TMP/bwrapbin/opencode" <<'EOF'
#!/usr/bin/env bash
echo "opencode v${OPENCODE_STUB_VERSION:-2.0.26}"
EOF
cat > "$TMP/bwrapbin/node" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$TMP/bwrapbin/"*

run_bwrap() {  # ARGS...
  : > "$TMP/dcalls"; : > "$TMP/oargv"; : > "$TMP/oenv"; : > "$TMP/bwcalls"
  env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" \
    PATH="$TMP/bwrapbin:$TMP/dockerbin:$TMP/ocbin:$PATH" BWRAP_CALLS="$TMP/bwcalls" \
    DOCKER_CALLS="$TMP/dcalls" OPENCHAMBER_ARGV="$TMP/oargv" OPENCHAMBER_ENV="$TMP/oenv" \
    SANDBOX_PROGRESS="${TEST_SANDBOX_PROGRESS:-false}" SANDBOX_CLEANUP=false \
    SANDBOX_RUNTIME=${TEST_SANDBOX_RUNTIME:-docker} \
    SANDBOX_UID=1234 SANDBOX_GID=1234 SANDBOX_USERNAME=tester SANDBOX_HOME=/home/tester \
    OPENCODE_STUB_VERSION="${OPENCODE_STUB_VERSION:-2.0.26}" \
    OPENCODE_SERVER_PASSWORD="${TEST_SERVER_PASSWORD-test password}" \
    OPENCODE_PASSWORD="${TEST_PASSWORD-}" \
    OPENCHAMBER_UI_PASSWORD="${TEST_UI_PASSWORD-ui pass}" \
    STUB_FREE_PORT="${TEST_STUB_FREE_PORT:-3000}" \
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

fail=0

# --- start: server first, then the host UI attached to it ---
if run_launcher openchamber start --tool opencode@2.0.0 --hostname 10.44.55.66 --port 4096 "$TMP/project"; then
  if dcalls | grep -q 'run --remove-orphans -d .*@opencode/cli@2.0.0 serve --hostname 10.44.55.66 --port 4096'; then
    echo 'PASS: openchamber start launches the sandboxed server'
  else
    echo 'FAIL: sandboxed server command'; fail=1
  fi
  if oargv | grep -q -- '--host 0.0.0.0' && ! oargv | grep -q -- '--port'; then
    echo 'PASS: default UI port is not pinned (OpenChamber may reassign it)'
  else
    echo "FAIL: UI argv: $(oargv)"; fail=1
  fi
  if [[ "$(oenv OPENCODE_HOST)" == "http://127.0.0.1:4096" && "$(oenv OPENCODE_SKIP_START)" == "true" ]]; then
    echo 'PASS: UI attaches to the external sandboxed server'
  else
    echo "FAIL: external-server env: $(cat "$TMP/oenv")"; fail=1
  fi
  if [[ "$(oenv OPENCODE_PASSWORD)" == "test password" ]]; then
    echo 'PASS: server password is forwarded to the UI'
  else
    echo 'FAIL: UI password forwarding'; fail=1
  fi
  if grep -q 'http://127.0.0.1:3000' "$TMP/out"; then
    echo 'PASS: start prints the UI URL'
  else
    echo "FAIL: UI URL not printed: $(cat "$TMP/out")"; fail=1
  fi
  ok=1
  grep -qF 'oc-sandbox: OpenChamber ready' "$TMP/out" || ok=0
  grep -qF '  UI:      http://127.0.0.1:3000 (all interfaces)' "$TMP/out" || ok=0
  grep -qF '  Server:  http://10.44.55.66:4096' "$TMP/out" || ok=0
  grep -qF "  Stop:    oc-sandbox openchamber stop $TMP/project" "$TMP/out" || ok=0
  if [[ "$ok" == 1 ]]; then
    echo 'PASS: start prints one compact ready block for UI and server'
  else
    echo "FAIL: OpenChamber ready block: $(cat "$TMP/out")"; fail=1
  fi
  if [[ "$(state_port)" == "3000" ]]; then
    echo 'PASS: resolved UI port is recorded for stop'
  else
    echo "FAIL: recorded UI port: $(state_port)"; fail=1
  fi
  oc_state="$(find "$TMP/home/.local/state/ai-sandbox/serve" -name openchamber.state 2>/dev/null | head -1)"
  if grep -qF "workspace=$TMP/project" "$oc_state" 2>/dev/null && grep -q '^server=' "$oc_state" 2>/dev/null; then
    echo 'PASS: OpenChamber record stores its workspace and server'
  else
    echo "FAIL: OpenChamber record: $(cat "$oc_state" 2>/dev/null)"; fail=1
  fi
else
  echo "FAIL: openchamber start rejected: $(cat "$TMP/err")"; fail=1
fi

# --- explicit --ui-port is pinned ---
if run_launcher openchamber start --tool opencode@2.0.0 --ui-port 3001 "$TMP/project"; then
  if oargv | grep -q -- '--port 3001'; then
    echo 'PASS: explicit --ui-port is passed to OpenChamber'
  else
    echo "FAIL: explicit UI port argv: $(oargv)"; fail=1
  fi
  if [[ "$(state_port)" == "3001" ]]; then
    echo 'PASS: explicit UI port is recorded'
  else
    echo "FAIL: explicit UI port recorded: $(state_port)"; fail=1
  fi
else
  echo "FAIL: explicit --ui-port start rejected: $(cat "$TMP/err")"; fail=1
fi

# --- an occupied explicit UI port fails loudly ---
TEST_STUB_PORT_BUSY=1
if run_launcher openchamber start --tool opencode@2.0.0 --ui-port 3001 "$TMP/project"; then
  echo 'FAIL: occupied explicit UI port accepted'; fail=1
else
  if grep -q '3001' "$TMP/err" && grep -qi 'in use' "$TMP/err"; then
    echo 'PASS: occupied explicit UI port is surfaced'
  else
    echo "FAIL: occupied-port diagnostic: $(cat "$TMP/err")"; fail=1
  fi
fi
unset TEST_STUB_PORT_BUSY

# --- the reassigned default port is reported and recorded ---
TEST_STUB_FREE_PORT=3007
if run_launcher openchamber start --tool opencode@2.0.0 "$TMP/project"; then
  if grep -q 'http://127.0.0.1:3007' "$TMP/out" && [[ "$(state_port)" == "3007" ]]; then
    echo 'PASS: a reassigned default port is reported and recorded'
  else
    echo "FAIL: reassigned port handling: out=$(cat "$TMP/out") state=$(state_port)"; fail=1
  fi
else
  echo "FAIL: reassigned-port start rejected: $(cat "$TMP/err")"; fail=1
fi
unset TEST_STUB_FREE_PORT

# --- UI host shorthand: lo is loopback and needs no password ---
TEST_UI_PASSWORD=''
if run_launcher openchamber start --tool opencode@2.0.0 --ui-host lo "$TMP/project"; then
  if oargv | grep -q -- '--host 127.0.0.1'; then
    echo 'PASS: --ui-host lo binds loopback'
  else
    echo "FAIL: loopback UI host argv: $(oargv)"; fail=1
  fi
else
  echo "FAIL: loopback UI start rejected: $(cat "$TMP/err")"; fail=1
fi
unset TEST_UI_PASSWORD

# --- a network-exposed UI without a password falls back to a printed default ---
TEST_UI_PASSWORD=''
if run_launcher openchamber start --tool opencode@2.0.0 --ui-host all "$TMP/project"; then
  if [[ "$(oenv OPENCHAMBER_UI_PASSWORD)" == "openchamber" ]] && grep -q "default 'openchamber'" "$TMP/err"; then
    echo 'PASS: a network bind without a UI password uses a printed default'
  else
    echo "FAIL: default UI password handling: env=$(oenv OPENCHAMBER_UI_PASSWORD) err=$(cat "$TMP/err")"; fail=1
  fi
else
  echo "FAIL: default-UI-password start rejected: $(cat "$TMP/err")"; fail=1
fi
unset TEST_UI_PASSWORD

# --- a missing server password falls back to a printed default ---
TEST_SERVER_PASSWORD='' TEST_OPENCODE_PASSWORD=''
if run_launcher openchamber start --tool opencode@2.0.0 "$TMP/project"; then
  if dcalls | grep -q -- '-e OPENCODE_PASSWORD' && [[ "$(oenv OPENCODE_PASSWORD)" == "opencode" ]] && grep -q "default 'opencode'" "$TMP/err"; then
    echo 'PASS: a missing server password falls back to a printed default'
  else
    echo "FAIL: default server password: docker=$(dcalls) env=$(oenv OPENCODE_PASSWORD) err=$(cat "$TMP/err")"; fail=1
  fi
else
  echo "FAIL: default-server-password start rejected: $(cat "$TMP/err")"; fail=1
fi
unset TEST_SERVER_PASSWORD TEST_OPENCODE_PASSWORD

# --- password files: contents reach the children, the path is the only argv ---
printf 'file secret\n' > "$TMP/server.pw"
printf 'ui secret\n' > "$TMP/ui.pw"
if run_launcher openchamber start --tool opencode@2.0.0 \
     --server-password-file "$TMP/server.pw" --ui-password-file "$TMP/ui.pw" "$TMP/project"; then
  if [[ "$(oenv OPENCODE_PASSWORD)" == 'file secret' ]] \
     && [[ "$(oenv OPENCHAMBER_UI_PASSWORD)" == 'ui secret' ]] \
     && dcalls | grep -q -- '-e OPENCODE_SERVER_PASSWORD' \
     && ! oargv | grep -q 'file secret'; then
    echo 'PASS: password files reach the server and UI, never an argument list'
  else
    echo "FAIL: password files: env=$(cat "$TMP/oenv") docker=$(dcalls)"; fail=1
  fi
else
  echo "FAIL: password-file start rejected: $(cat "$TMP/err")"; fail=1
fi

# --- serve start accepts the server password file too ---
if run_launcher serve start --tool opencode@2.0.0 --server-password-file "$TMP/server.pw" "$TMP/project"; then
  if dcalls | grep -q -- '-e OPENCODE_SERVER_PASSWORD'; then
    echo 'PASS: serve start forwards the password-file value by variable name'
  else
    echo "FAIL: serve password file: $(dcalls)"; fail=1
  fi
else
  echo "FAIL: serve password-file start rejected: $(cat "$TMP/err")"; fail=1
fi

# --- a missing or empty password file fails before Docker ---
if run_launcher openchamber start --tool opencode@2.0.0 --server-password-file "$TMP/nope.pw" "$TMP/project"; then
  echo 'FAIL: missing password file accepted'; fail=1
else
  if grep -q 'server password file not found' "$TMP/err" && [[ ! -s "$TMP/dcalls" ]]; then
    echo 'PASS: a missing password file is refused before Docker'
  else
    echo "FAIL: missing password file: $(cat "$TMP/err")"; fail=1
  fi
fi
: > "$TMP/empty.pw"
if run_launcher openchamber start --tool opencode@2.0.0 --ui-password-file "$TMP/empty.pw" "$TMP/project"; then
  echo 'FAIL: empty password file accepted'; fail=1
else
  if grep -q 'UI password file is empty' "$TMP/err"; then
    echo 'PASS: an empty password file is refused'
  else
    echo "FAIL: empty password file: $(cat "$TMP/err")"; fail=1
  fi
fi

# --- --ui-password-file is openchamber-only ---
if run_launcher serve start --tool opencode@2.0.0 --ui-password-file "$TMP/ui.pw" "$TMP/project"; then
  echo 'FAIL: serve accepted --ui-password-file'; fail=1
else
  if grep -q -- '--ui-password-file requires a FILE for openchamber' "$TMP/err"; then
    echo 'PASS: --ui-password-file is rejected for serve'
  else
    echo "FAIL: ui-password-file guard: $(cat "$TMP/err")"; fail=1
  fi
fi

# --- the UI password follows the server's precedence when both are set ---
# The server exports OPENCODE_SERVER_PASSWORD when it is set, so a differing
# OPENCODE_PASSWORD must not be what the UI is given.
if TEST_SERVER_PASSWORD='server-secret' TEST_OPENCODE_PASSWORD='other-secret' \
   run_launcher openchamber start --tool opencode@2.0.0 "$TMP/project"; then
  if [[ "$(oenv OPENCODE_PASSWORD)" == 'server-secret' ]]; then
    echo 'PASS: the UI password follows the server precedence when both vars are set'
  else
    echo "FAIL: password precedence: docker=$(dcalls) env=$(oenv OPENCODE_PASSWORD)"; fail=1
  fi
else
  echo "FAIL: both-passwords start rejected: $(cat "$TMP/err")"; fail=1
fi
unset TEST_SERVER_PASSWORD TEST_OPENCODE_PASSWORD

# --- a missing openchamber binary is refused before Docker (explicit cli) ---
if SANDBOX_OPENCHAMBER_BIN="$TMP/no-such-openchamber" run_launcher openchamber start --openchamber-mode cli --tool opencode@2.0.0 "$TMP/project"; then
  echo 'FAIL: start accepted without openchamber installed'; fail=1
else
  if grep -q 'no-such-openchamber' "$TMP/err" && [[ ! -s "$TMP/dcalls" ]]; then
    echo 'PASS: a missing openchamber binary is refused before Docker'
  else
    echo "FAIL: missing-binary handling: $(cat "$TMP/err")"; fail=1
  fi
fi

# --- openchamber supports only the OpenCode tool ---
if run_launcher openchamber start --tool claude "$TMP/project"; then
  echo 'FAIL: openchamber accepted a non-opencode tool'; fail=1
else
  if grep -q 'OpenCode' "$TMP/err"; then
    echo 'PASS: openchamber rejects non-opencode tools'
  else
    echo "FAIL: non-opencode diagnostic: $(cat "$TMP/err")"; fail=1
  fi
fi

# --- openchamber requires OpenCode v2 (OpenChamber 2.0.20+) ---
if run_launcher openchamber start --tool opencode@1.18.31 "$TMP/project"; then
  echo 'FAIL: openchamber accepted an OpenCode v1 tool'; fail=1
else
  if grep -q 'use --tool opencode@2.x' "$TMP/err" && [[ ! -s "$TMP/dcalls" ]]; then
    echo 'PASS: openchamber requires OpenCode v2 (refused before Docker)'
  else
    echo "FAIL: v1 refusal: $(cat "$TMP/err")"; fail=1
  fi
fi

# --- a data-dir override reaches the UI ---
SANDBOX_OPENCHAMBER_DATA_DIR="$TMP/oc-data" run_launcher openchamber start --tool opencode@2.0.0 "$TMP/project"
if [[ "$(oenv OPENCHAMBER_DATA_DIR)" == "$TMP/oc-data" ]]; then
  echo 'PASS: data-dir override reaches the UI'
else
  echo "FAIL: data-dir forwarding: $(oenv OPENCHAMBER_DATA_DIR)"; fail=1
fi

# --- stop locates the instance in the same configured data dir ---
if SANDBOX_OPENCHAMBER_DATA_DIR="$TMP/oc-data" TEST_DOCKER_EXISTS=1 run_launcher openchamber stop --tool opencode@2.0.0 "$TMP/project"; then
  if [[ "$(oenv OPENCHAMBER_DATA_DIR)" == "$TMP/oc-data" ]]; then
    echo 'PASS: stop targets the configured data dir'
  else
    echo "FAIL: stop data dir: $(oenv OPENCHAMBER_DATA_DIR)"; fail=1
  fi
else
  echo "FAIL: data-dir stop rejected: $(cat "$TMP/err")"; fail=1
fi

# --- reuse: an already-running server is not restarted ---
TEST_DOCKER_EXISTS=1
TEST_DOCKER_RUNNING=true
TEST_DOCKER_STUB_PORT=5090
TEST_DOCKER_STUB_PACKAGE='@opencode/cli@2.0.0'
TEST_DOCKER_STUB_PASSWORD='reuse-secret'
if run_launcher openchamber start --tool opencode@2.0.0 "$TMP/project"; then
  if ! dcalls | grep -q 'run --remove-orphans -d'; then
    echo 'PASS: an already-running server is reused, not restarted'
  else
    echo "FAIL: reuse restarted the server: $(dcalls)"; fail=1
  fi
  if [[ "$(oenv OPENCODE_HOST)" == "http://127.0.0.1:5090" ]]; then
    echo 'PASS: reuse attaches the UI to the running server port'
  else
    echo "FAIL: reuse port: $(oenv OPENCODE_HOST)"; fail=1
  fi
  if [[ "$(oenv OPENCODE_PASSWORD)" == 'reuse-secret' ]]; then
    echo "PASS: reuse hands the UI the running server's password, not the caller's"
  else
    echo "FAIL: reuse password: got '$(oenv OPENCODE_PASSWORD)'"; fail=1
  fi
else
  echo "FAIL: reuse start rejected: $(cat "$TMP/err")"; fail=1
fi
unset TEST_DOCKER_EXISTS TEST_DOCKER_RUNNING TEST_DOCKER_STUB_PORT TEST_DOCKER_STUB_PACKAGE TEST_DOCKER_STUB_PASSWORD

# --- stop: stops the UI instance and the sandboxed server ---
# (state from the explicit --ui-port 3001 run above is still on disk)
TEST_DOCKER_EXISTS=1
TEST_SANDBOX_PROGRESS=true
if run_launcher openchamber stop --tool opencode@2.0.0 "$TMP/project"; then
  if oargv | grep -q 'stop --port'; then
    echo 'PASS: stop targets the recorded UI instance'
  else
    echo "FAIL: stop UI argv: $(oargv)"; fail=1
  fi
  if dcalls | grep -q 'stop ai-sandbox-serve-1234-' && dcalls | grep -q 'rm ai-sandbox-serve-1234-'; then
    echo 'PASS: stop removes the sandboxed server'
  else
    echo "FAIL: stop server removal: $(dcalls)"; fail=1
  fi
  ok=1
  grep -qF 'oc-sandbox: OpenChamber stopped' "$TMP/out" || ok=0
  grep -qF '  UI:        stopped (port 3000)' "$TMP/out" || ok=0
  grep -qF '  Server:    stopped' "$TMP/out" || ok=0
  grep -qF "  Workspace: $TMP/project" "$TMP/out" || ok=0
  grep -qF 'oc-sandbox: Stopping OpenChamber UI...' "$TMP/err" || ok=0
  grep -qF 'oc-sandbox: Stopping OpenCode server...' "$TMP/err" || ok=0
  grep -qF 'Checking tool and version' "$TMP/err" && ok=0
  if [[ "$ok" == 1 ]]; then
    echo 'PASS: stop prints progress lines and one compact summary'
  else
    echo "FAIL: stop output: out=[$(cat "$TMP/out")] err=[$(cat "$TMP/err")]"; fail=1
  fi
else
  echo "FAIL: openchamber stop rejected: $(cat "$TMP/err")"; fail=1
fi

# --- stop --keep-server leaves the server running ---
if run_launcher openchamber start --tool opencode@2.0.0 --ui-port 3002 "$TMP/project"; then :; else
  echo "FAIL: restart for keep-server rejected: $(cat "$TMP/err")"; fail=1
fi
if run_launcher openchamber stop --keep-server --tool opencode@2.0.0 "$TMP/project"; then
  if oargv | grep -q 'stop --port' && ! dcalls | grep -q 'stop ai-sandbox-serve'; then
    echo 'PASS: stop --keep-server stops the UI but leaves the server'
  else
    echo "FAIL: keep-server: argv=$(oargv) docker=$(dcalls)"; fail=1
  fi
  ok=1
  grep -qF 'oc-sandbox: OpenChamber UI stopped' "$TMP/out" || ok=0
  grep -qF '  UI:        stopped (port 3002)' "$TMP/out" || ok=0
  grep -qF '  Server:    still running at http://127.0.0.1:4096' "$TMP/out" || ok=0
  grep -qF "  Stop:      oc-sandbox serve stop $TMP/project" "$TMP/out" || ok=0
  if [[ "$ok" == 1 ]]; then
    echo 'PASS: keep-server prints the running server URL and next step'
  else
    echo "FAIL: keep-server output: $(cat "$TMP/out")"; fail=1
  fi
else
  echo "FAIL: keep-server stop rejected: $(cat "$TMP/err")"; fail=1
fi
unset TEST_DOCKER_EXISTS TEST_SANDBOX_PROGRESS

# --- openchamber start under bwrap refuses a v1 host OpenCode ---
OPENCODE_STUB_VERSION=1.18.31
if run_bwrap openchamber start --runtime bwrap --tool opencode@2.0.26 "$TMP/project"; then
  echo 'FAIL: openchamber accepted a v1 host under bwrap'; fail=1
else
  if grep -q '2.0.20' "$TMP/err"; then
    echo 'PASS: openchamber requires a v2 host under bwrap'
  else echo "FAIL: openchamber v1-host diagnostic: $(cat "$TMP/err")"; fail=1; fi
fi
unset OPENCODE_STUB_VERSION
cleanup_bwrap

# --- openchamber start under bwrap reuses a running server (state, not labels) ---
sf="$(serve_state_path)"; mkdir -p "$(dirname "$sf")"
setsid sh -c 'echo $$ > "$1"; exec sleep 300' _ "$TMP/oc.pgid" &
sleep 0.3
{
  echo "runtime=bwrap"; echo "package=@opencode/cli@2.0.26"
  echo "port=4096"; echo "hostname=0.0.0.0"
  echo "pgid=$(cat "$TMP/oc.pgid")"; echo "pw_var=OPENCODE_PASSWORD"
} > "$sf"
if run_bwrap openchamber start --runtime bwrap --tool opencode "$TMP/project"; then
  if grep -q 'OpenChamber ready' "$TMP/out"; then
    echo 'PASS: openchamber start under bwrap reuses the running server'
  else echo "FAIL: openchamber reuse output: $(cat "$TMP/out") $(cat "$TMP/err")"; fail=1; fi
else
  echo "FAIL: openchamber start under bwrap failed: $(cat "$TMP/err")"; fail=1
fi
kill -KILL -- "-$(cat "$TMP/oc.pgid")" 2>/dev/null || true
rm -rf "$TMP/home/.local/state"

# --- auto mode falls back to the macOS desktop app, announcing it ---
rm -rf "$TMP/home/.local/state"; : > "$TMP/aenv"
if TEST_APP_PORT=7124 \
   SANDBOX_OPENCHAMBER_BIN="$TMP/no-such-openchamber" \
   SANDBOX_OPENCHAMBER_APP="$TMP/fake-openchamber-app" \
   AI_SANDBOX_PLATFORM=macos \
   run_launcher openchamber start --tool opencode@2.0.0 "$TMP/project"; then
  if grep -q 'using the OpenChamber.app desktop UI' "$TMP/err" \
     && grep -q 'OpenChamber app ready' "$TMP/out" \
     && [[ "$(grep '^OPENCODE_HOST=' "$TMP/aenv" | cut -d= -f2-)" == "http://127.0.0.1:4096" ]] \
     && [[ "$(grep '^OPENCODE_SKIP_START=' "$TMP/aenv" | cut -d= -f2-)" == "true" ]] \
     && [[ "$(state_field mode)" == "app" ]] \
     && [[ "$(state_port)" == "7124" ]]; then
    echo 'PASS: auto falls back to the desktop app with a warning and records it'
  else
    echo "FAIL: app fallback: out=$(cat "$TMP/out") err=$(cat "$TMP/err") env=$(cat "$TMP/aenv")"; fail=1
  fi
else
  echo "FAIL: app fallback start failed: $(cat "$TMP/err")"; fail=1
fi

# --- stopping an app-mode instance kills the recorded process group ---
app_pid="$(state_field pid)"
if run_launcher openchamber stop --tool opencode@2.0.0 "$TMP/project"; then
  if [[ -n "$app_pid" ]] && ! kill -0 -- "-$app_pid" 2>/dev/null \
     && grep -qE 'UI: +stopped' "$TMP/out"; then
    echo 'PASS: app mode records a pid and stop terminates it'
  else
    echo "FAIL: app stop: out=$(cat "$TMP/out") err=$(cat "$TMP/err") pid=$app_pid"; fail=1
  fi
else
  echo "FAIL: app stop failed: $(cat "$TMP/err")"; fail=1
fi

# --- explicit cli keeps using the CLI even when the app is installed ---
: > "$TMP/aenv"
if TEST_APP_PORT=7125 \
   SANDBOX_OPENCHAMBER_APP="$TMP/fake-openchamber-app" \
   AI_SANDBOX_PLATFORM=macos \
   run_launcher openchamber start --openchamber-mode cli --tool opencode@2.0.0 "$TMP/project"; then
  if oargv | grep -q 'serve' && [[ ! -s "$TMP/aenv" ]] && [[ "$(state_field mode)" == "cli" ]]; then
    echo 'PASS: --openchamber-mode cli never launches the desktop app'
  else
    echo "FAIL: cli mode: argv=$(oargv) appenv=$(cat "$TMP/aenv")"; fail=1
  fi
else
  echo "FAIL: cli mode start failed: $(cat "$TMP/err")"; fail=1
fi
run_launcher openchamber stop --tool opencode@2.0.0 "$TMP/project" >/dev/null 2>&1
rm -rf "$TMP/home/.local/state"

# --- explicit app mode without the app is refused before Docker ---
: > "$TMP/aenv"
if SANDBOX_OPENCHAMBER_APP="$TMP/no-such-app" AI_SANDBOX_PLATFORM=macos \
   run_launcher openchamber start --openchamber-mode app --tool opencode@2.0.0 "$TMP/project"; then
  echo 'FAIL: app mode accepted without OpenChamber.app installed'; fail=1
else
  if grep -q 'brew install --cask openchamber' "$TMP/err" && [[ ! -s "$TMP/dcalls" ]]; then
    echo 'PASS: --openchamber-mode app without the app is refused before Docker'
  else
    echo "FAIL: app-mode prerequisite: $(cat "$TMP/err")"; fail=1
  fi
fi

# --- app mode is macOS-only ---
if SANDBOX_OPENCHAMBER_APP="$TMP/fake-openchamber-app" AI_SANDBOX_PLATFORM=linux \
   run_launcher openchamber start --openchamber-mode app --tool opencode@2.0.0 "$TMP/project"; then
  echo 'FAIL: app mode accepted on a non-macOS host'; fail=1
else
  if grep -q 'requires the macOS desktop app' "$TMP/err"; then
    echo 'PASS: --openchamber-mode app is refused on non-macOS hosts'
  else
    echo "FAIL: app-mode platform guard: $(cat "$TMP/err")"; fail=1
  fi
fi

exit "$fail"