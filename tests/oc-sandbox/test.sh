#!/usr/bin/env bash
set -u

# Tests for the oc-sandbox command: argument parsing, OpenCode-only gating,
# the ai-sandbox forwarders, and the shell completions. No Docker required
# (the gated paths fail before any container).

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LAUNCHER="$ROOT/bin/oc-sandbox"
AI_LAUNCHER="$ROOT/bin/ai-sandbox"

pass=0
fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

# shellcheck source=/dev/null
source "$LAUNCHER"

# --- help / version ---
out="$(bash "$LAUNCHER" --help 2>&1)" && code=0 || code=$?
if [[ $code -eq 0 && "$out" == *"oc-sandbox serve"* && "$out" == *"oc-sandbox openchamber"* && "$out" == *"USAGE:"* ]]; then
  ok "help: lists serve and openchamber"
else bad "help (code=$code): $out"; fi

out="$(bash "$LAUNCHER" --version 2>&1)"
[[ "$out" == oc-sandbox\ * ]] && ok "version: oc-sandbox prefix" || bad "version: '$out'"

help_out="$(bash "$LAUNCHER" --help 2>&1)"
[[ "$help_out" == *"auto|docker|bwrap|seatbelt"* ]] &&
  ok "help: oc-sandbox lists every runtime" || bad "help: oc-sandbox runtime list"
[[ "$help_out" == *"--git-allow"* && "$help_out" == *"--no-mounts"* && "$help_out" == *"--openchamber-bin"* &&
   "$help_out" == *"--openchamber-data-dir"* ]] &&
  ok "help: oc-sandbox lists one-off override options" || bad "help: oc-sandbox one-off override options"
[[ "$help_out" == *"  General:"* && "$help_out" == *"  Git policy and identity:"* &&
   "$help_out" == *"  Browser and privacy:"* && "$help_out" == *"  Mounts, caches, and passthrough:"* &&
   "$help_out" == *"  OpenCode server:"* && "$help_out" == *"  OpenChamber UI:"* ]] &&
  ok "help: oc-sandbox options are categorised" || bad "help: oc-sandbox options are categorised"
comp="$(cat "$ROOT/share/ai-sandbox/completions/oc-sandbox.bash")"
[[ "$comp" == *"seatbelt"* && "$comp" == *"auto"* ]] &&
  ok "completion: oc-sandbox bash lists every runtime" || bad "completion: oc-sandbox runtime list"

# --- subcommand required / unknown ---
if bash "$LAUNCHER" >/dev/null 2>&1; then bad "no subcommand should fail"; else ok "no subcommand errors"; fi
if bash "$LAUNCHER" bogus >/dev/null 2>&1; then bad "unknown subcommand should fail"; else ok "unknown subcommand errors"; fi

# --- OpenCode-only tool gating ---
if bash "$LAUNCHER" serve start --tool codex "$ROOT" >/dev/null 2>&1; then
  bad "--tool codex should be refused"
else ok "--tool codex refused"; fi

# --- argument parsing (source-level) ---
parse_oc_args serve start --tool=opencode --hostname=lo --port=5080 /ws
[[ "$CLI_TOOL" == opencode && "$SERVE_ACTION" == start && "$SERVE_HOSTNAME" == 127.0.0.1 && "$SERVE_PORT" == 5080 && "$WORKSPACE_ARG" == /ws ]] \
  && ok "parse: serve equals form" || bad "parse: serve equals form (tool=$CLI_TOOL action=$SERVE_ACTION host=$SERVE_HOSTNAME port=$SERVE_PORT ws=$WORKSPACE_ARG)"

parse_oc_args openchamber start --ui-port 3001 --ui-host lo /ws
[[ "$OPENCHAMBER_ACTION" == start && "$SERVE_ACTION" == start && "$OPENCHAMBER_UI_PORT" == 3001 && "$OPENCHAMBER_UI_HOST" == lo && "$WORKSPACE_ARG" == /ws ]] \
  && ok "parse: openchamber options" || bad "parse: openchamber options (action=$OPENCHAMBER_ACTION port=$OPENCHAMBER_UI_PORT host=$OPENCHAMBER_UI_HOST)"

parse_oc_args serve start --headless /ws
[[ "$SERVE_HEADLESS" == true ]] && ok "parse: serve --headless" || bad "parse: serve --headless"

parse_oc_args serve start --auto-symlinks-mode rw /ws
[[ "${CLI_AUTO_SYMLINKS_MODE:-}" == rw ]] && ok "parse: serve --auto-symlinks-mode" || bad "parse: serve --auto-symlinks-mode (got '${CLI_AUTO_SYMLINKS_MODE:-}')"
parse_oc_args openchamber start --auto-symlinks-mode=ro /ws
[[ "${CLI_AUTO_SYMLINKS_MODE:-}" == ro ]] && ok "parse: openchamber --auto-symlinks-mode equals form" || bad "parse: openchamber --auto-symlinks-mode equals form (got '${CLI_AUTO_SYMLINKS_MODE:-}')"
if parse_oc_args serve start --auto-symlinks-mode >/dev/null 2>&1; then bad "parse: missing --auto-symlinks-mode value"; else ok "parse: missing --auto-symlinks-mode value"; fi
if parse_oc_args serve start --auto-symlinks-mode banana >/dev/null 2>&1; then bad "parse: invalid --auto-symlinks-mode value"; else ok "parse: invalid --auto-symlinks-mode value"; fi
parse_oc_args serve start --deny /secret/one --deny=/secret/two /ws
[[ "${#CLI_DENY[@]}" -eq 2 && "${CLI_DENY[0]}" == /secret/one && "${CLI_DENY[1]}" == /secret/two ]] \
  && ok "parse: oc --deny collects paths" || bad "parse: oc --deny (${CLI_DENY[*]:-})"

parse_oc_args serve start --git-allow '^reset' --git-block '^push' --git-identity-name Bot --git-identity-email bot@example.com \
  --no-git-host-config --browser --no-browser --browser-url http://localhost:9999/mcp --deny /secret \
  --no-mounts --no-language-caches --no-android --xdg-cache --no-git-worktree --no-auto-symlinks \
  --no-claude-config --no-codex-config --no-opencode-config --no-opencode-data --no-opencode-cache --no-opencode-state /ws
[[ "${#CLI_GIT_ALLOW[@]}" -eq 1 && "${CLI_GIT_ALLOW[0]}" == '^reset' && "${CLI_GIT_BLOCK[0]}" == '^push' &&
   "${CLI_GIT_IDENTITY_NAME:-}" == Bot && "${CLI_GIT_IDENTITY_EMAIL:-}" == bot@example.com &&
   "${CLI_GIT_HOST_CONFIG_PASSTHROUGH:-}" == false && "${CLI_BROWSER:-}" == false &&
   "${CLI_BROWSER_MCP_URL:-}" == http://localhost:9999/mcp && "${#CLI_DENY[@]}" -eq 1 &&
   "${CLI_MOUNTS_ENABLED:-}" == false && "${CLI_LANGUAGE_CACHES_ENABLED:-}" == false &&
   "${CLI_ANDROID_ENABLED:-}" == false && "${CLI_XDG_CACHE_ENABLED:-}" == true &&
   "${CLI_AUTO_GIT_WORKTREE:-}" == false && "${CLI_AUTO_SYMLINKS:-}" == false &&
   "${CLI_OPENCODE_STATE_PASSTHROUGH:-}" == false ]] \
  && ok "parse: oc accepts shared one-off overrides" || bad "parse: oc shared one-off overrides"

parse_oc_args openchamber start --openchamber-bin /opt/oc-bin --openchamber-app /opt/oc-app --openchamber-data-dir /opt/oc-data /ws
[[ "$CLI_OPENCHAMBER_BIN" == /opt/oc-bin && "$CLI_OPENCHAMBER_APP" == /opt/oc-app && "$CLI_OPENCHAMBER_DATA_DIR" == /opt/oc-data && "$OPENCHAMBER_ACTION" == start ]] \
  && ok "parse: openchamber bin/app/data-dir" || bad "parse: openchamber bin/app/data-dir"
parse_oc_args openchamber stop --openchamber-bin=/opt/oc-bin --openchamber-app=/opt/oc-app --openchamber-data-dir=/opt/oc-data /ws
[[ "$CLI_OPENCHAMBER_BIN" == /opt/oc-bin && "$CLI_OPENCHAMBER_APP" == /opt/oc-app && "$CLI_OPENCHAMBER_DATA_DIR" == /opt/oc-data && "$OPENCHAMBER_ACTION" == stop ]] \
  && ok "parse: openchamber bin/app/data-dir equals form and stop" || bad "parse: openchamber bin/app/data-dir equals form"
if parse_oc_args serve start --openchamber-bin /opt/oc-bin /ws >/dev/null 2>&1; then bad "--openchamber-bin gated to openchamber"; else ok "--openchamber-bin gated to openchamber"; fi
if parse_oc_args openchamber start --openchamber-data-dir >/dev/null 2>&1; then bad "parse: missing --openchamber-data-dir value"; else ok "parse: missing --openchamber-data-dir value"; fi
if parse_oc_args openchamber start --openchamber-bin '' /ws >/dev/null 2>&1; then bad "parse: empty --openchamber-bin rejected"; else ok "parse: empty --openchamber-bin rejected"; fi

# CLI overrides env/config in openchamber_load_config.
(
  WORKSPACE_CONFIG_VALID=false
  USER_CONFIG_VALID=false
  HOME="/tmp/oc-home-test"
  OPENCHAMBER_UI_HOST=""
  OPENCHAMBER_UI_PORT=""
  OPENCHAMBER_MODE=""
  SANDBOX_OPENCHAMBER_BIN="env-bin"
  SANDBOX_OPENCHAMBER_APP="env-app"
  SANDBOX_OPENCHAMBER_DATA_DIR="env-data"
  CLI_OPENCHAMBER_BIN="/cli-bin"
  CLI_OPENCHAMBER_APP="/cli-app"
  CLI_OPENCHAMBER_DATA_DIR="/cli-data"
  openchamber_load_config || exit 1
  [[ "$OC_BIN" == "/cli-bin" && "$OC_APP_BIN" == "/cli-app" && "$OC_DATA_DIR" == "/cli-data" ]]
) && ok "openchamber_load_config: CLI bin/app/data-dir beat env" || bad "openchamber_load_config: CLI overrides"

if parse_oc_args openchamber start --keep-server >/dev/null 2>&1; then bad "--keep-server gated to stop"; else ok "--keep-server gated to stop"; fi
if parse_oc_args serve start -- >/dev/null 2>&1; then bad "serve rejects --"; else ok "serve rejects --"; fi
if parse_oc_args openchamber bogus >/dev/null 2>&1; then bad "bogus openchamber action errors"; else ok "bogus openchamber action errors"; fi

# --- forwarders from ai-sandbox ---
out="$(bash "$AI_LAUNCHER" oc --version 2>&1)"
[[ "$out" == oc-sandbox\ * ]] && ok "ai-sandbox oc forwards" || bad "ai-sandbox oc -> '$out'"
out="$(bash "$AI_LAUNCHER" serve --help 2>&1)"
[[ "$out" == *"now lives in oc-sandbox"* && "$out" == *"USAGE:"* ]] && ok "ai-sandbox serve forwards with a deprecation line" || bad "ai-sandbox serve --help -> '$out'"
out="$(bash "$AI_LAUNCHER" openchamber bogus 2>&1)" && code=0 || code=$?
[[ $code -ne 0 && "$out" == *"openchamber requires start or stop"* ]] && ok "ai-sandbox openchamber forwards errors" || bad "ai-sandbox openchamber bogus (code=$code) -> '$out'"

# --- sourcing oc-sandbox defines the shared engine ---
declare -F serve_start_host >/dev/null && declare -F resolve >/dev/null && declare -F launcher_init >/dev/null \
  && ok "sourcing oc-sandbox defines shared functions" || bad "sourcing oc-sandbox functions"

# --- AI_SANDBOX_DIR must point at a full data dir (compose + lib/) ---
BADDIR="$(mktemp -d)"
cp "$ROOT/share/ai-sandbox/docker-compose.yml" "$BADDIR/" 2>/dev/null || true
for _bin in ai-sandbox oc-sandbox; do
  out="$(AI_SANDBOX_DIR="$BADDIR" bash "$ROOT/bin/$_bin" --version 2>&1)" && code=0 || code=$?
  [[ $code -ne 0 && "$out" == *"shared library"* ]] \
    && ok "AI_SANDBOX_DIR without lib fails clearly ($_bin)" \
    || bad "AI_SANDBOX_DIR without lib ($_bin): code=$code out=$out"
done
rm -rf "$BADDIR"

# --- list ---
GRID="$(mktemp -d)"
mkdir -p "$GRID/home/.config"
LSTATE="$GRID/state"
mkdir -p "$LSTATE/ai-sandbox/serve/ai-sandbox-serve-1234-bwraprec"
cat > "$LSTATE/ai-sandbox/serve/ai-sandbox-serve-1234-bwraprec/serve.state" <<'EOF'
runtime=bwrap
package=@opencode/cli@2.0.26
port=4613
hostname=127.0.0.1
pgid=99999999
pw_var=OPENCODE_PASSWORD
workspace=/tmp/ws-bwrap
EOF
cat > "$LSTATE/ai-sandbox/serve/ai-sandbox-serve-1234-bwraprec/openchamber.state" <<'EOF'
port=3000
host=all
workspace=/tmp/ws-bwrap
server=ai-sandbox-serve-1234-bwraprec
EOF
mkdir -p "$LSTATE/ai-sandbox/serve/ai-sandbox-serve-1234-sbrec"
cat > "$LSTATE/ai-sandbox/serve/ai-sandbox-serve-1234-sbrec/serve.state" <<'EOF'
runtime=seatbelt
package=@opencode/cli@2.0.26
port=4717
hostname=127.0.0.1
pgid=99999998
pw_var=OPENCODE_PASSWORD
workspace=/tmp/ws-seatbelt
EOF
mkdir -p "$GRID/bin"
cat > "$GRID/bin/docker" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "container" && "$2" == "ls" ]]; then
  echo "ai-sandbox-serve-1234-dockerrec"
  exit 0
fi
if [[ "$1" == "inspect" ]]; then
  case "$3" in
    *ai-sandbox.serve.workspace*) echo "/tmp/ws-docker" ;;
    *ai-sandbox.serve.port*) echo "4096" ;;
    *ai-sandbox.serve.hostname*) echo "0.0.0.0" ;;
    *ai-sandbox.serve.package*) echo "@opencode/cli@2.0.26" ;;
    *State.Status*) echo "running" ;;
    *) echo "" ;;
  esac
  exit 0
fi
exit 0
EOF
chmod +x "$GRID/bin/docker"
lout="$( cd "$GRID" && PATH="$GRID/bin:$PATH" XDG_STATE_HOME="$LSTATE" \
  HOME="$GRID/home" XDG_CONFIG_HOME="$GRID/home/.config" \
  SANDBOX_UID=1234 SANDBOX_GID=1234 SANDBOX_USERNAME=tester SANDBOX_HOME=/home/tester \
  SANDBOX_PROGRESS=false bash "$LAUNCHER" list 2>&1 )"
[[ "$lout" == *WORKSPACE* && "$lout" == *"/tmp/ws-bwrap"* && "$lout" == *"/tmp/ws-docker"* ]] \
  && ok "list: shows the workspace for both backends" || bad "list: workspaces ($lout)"
[[ "$lout" == *bwrap* && "$lout" == *docker* ]] \
  && ok "list: shows both backends" || bad "list: backends ($lout)"
[[ "$lout" == *4613* && "$lout" == *4096* ]] \
  && ok "list: shows both ports" || bad "list: ports ($lout)"
[[ "$lout" == *stale* && "$lout" == *running* ]] \
  && ok "list: shows running and stale statuses" || bad "list: statuses ($lout)"
[[ "$lout" == *TYPE* && "$lout" == *LINKED* ]] \
  && ok "list: has TYPE and LINKED columns" || bad "list: columns ($lout)"
ui_line="$(printf '%s\n' "$lout" | grep -m1 '^openchamber' || true)"
[[ "$ui_line" == *3000* && "$ui_line" == */tmp/ws-bwrap* && "$ui_line" == *server* ]] \
  && ok "list: OpenChamber row linked to its server" || bad "list: openchamber row ($ui_line)"
srv_line="$(printf '%s\n' "$lout" | grep -m1 '^server' || true)"
[[ "$srv_line" == */tmp/ws-bwrap* && "$srv_line" == *openchamber* ]] \
  && ok "list: server row links to its OpenChamber UI" || bad "list: server link row ($srv_line)"
[[ "$lout" == *seatbelt* && "$lout" == */tmp/ws-seatbelt* && "$lout" == *4717* ]] \
  && ok "list: shows the seatbelt backend row" || bad "list: seatbelt row ($lout)"

# Empty listing.
cat > "$GRID/bin/docker" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$GRID/bin/docker"
lout="$( cd "$GRID" && PATH="$GRID/bin:$PATH" XDG_STATE_HOME="$GRID/empty" \
  HOME="$GRID/home" XDG_CONFIG_HOME="$GRID/home/.config" \
  SANDBOX_UID=1234 SANDBOX_PROGRESS=false bash "$LAUNCHER" list 2>&1 )" && dcode=0 || dcode=$?
[[ $dcode -eq 0 && "$lout" == *"no servers or OpenChamber UIs"* ]] \
  && ok "list: empty prints no servers or UIs and exits 0" || bad "list: empty (code=$dcode out=$lout)"
rm -rf "$GRID"

# --- bash completions ---
OC_COMP="$ROOT/share/ai-sandbox/completions/oc-sandbox.bash"
AI_COMP="$ROOT/share/ai-sandbox/completions/ai-sandbox.bash"
if [[ -s "$OC_COMP" ]]; then
  # shellcheck source=/dev/null
  source "$OC_COMP" 2>/dev/null
  if declare -F _oc_sandbox >/dev/null; then
    COMP_WORDS=("oc-sandbox" "serve" ""); COMP_CWORD=2; _oc_sandbox
    j="$(printf '%s' "${COMPREPLY[@]}")"
    [[ "$j" == *start* && "$j" == *stop* && "$j" == *attach* ]] && ok "completion: serve actions" || bad "completion: serve actions ($j)"

    COMP_WORDS=("oc-sandbox" "serve" "start" "--tool" ""); COMP_CWORD=4; _oc_sandbox
    j="$(printf '%s' "${COMPREPLY[@]}")"
    [[ "$j" == *opencode* && "$j" != *claude* ]] && ok "completion: oc --tool only opencode" || bad "completion: oc --tool ($j)"

    COMP_WORDS=("oc-sandbox" "openchamber" "start" "--ui-"); COMP_CWORD=3; _oc_sandbox
    j="$(printf '%s' "${COMPREPLY[@]}")"
    [[ "$j" == *--ui-port* && "$j" == *--ui-host* ]] && ok "completion: openchamber UI options" || bad "completion: openchamber UI ($j)"

    COMP_WORDS=("oc-sandbox" "openchamber" "start" "--openchamber-"); COMP_CWORD=3; _oc_sandbox
    j="$(printf '%s' "${COMPREPLY[@]}")"
    [[ "$j" == *--openchamber-bin* && "$j" == *--openchamber-app* && "$j" == *--openchamber-data-dir* ]] \
      && ok "completion: openchamber path overrides" || bad "completion: openchamber path overrides ($j)"

    COMP_WORDS=("oc-sandbox" "serve" "start" "--git-"); COMP_CWORD=3; _oc_sandbox
    j="$(printf '%s' "${COMPREPLY[@]}")"
    [[ "$j" == *--git-allow* && "$j" == *--git-block* ]] \
      && ok "completion: serve includes shared override flags" || bad "completion: serve shared flags ($j)"

    COMP_WORDS=("oc-sandbox" "serve" "start" "--auto-symlinks-mode" ""); COMP_CWORD=4; _oc_sandbox
    j="$(printf '%s' "${COMPREPLY[@]}")"
    [[ "$j" == *ro* && "$j" == *rw* ]] && ok "completion: --auto-symlinks-mode completes ro/rw" || bad "completion: --auto-symlinks-mode ($j)"

    COMP_WORDS=("oc-sandbox" "serve" "start" "--auto-sym"); COMP_CWORD=3; _oc_sandbox
    j="$(printf '%s' "${COMPREPLY[@]}")"
    [[ "$j" == *--auto-symlinks-mode* ]] && ok "completion: serve includes --auto-symlinks-mode" || bad "completion: serve --auto-symlinks-mode ($j)"

    COMP_WORDS=("oc-sandbox" ""); COMP_CWORD=1; _oc_sandbox
    j="$(printf '%s' "${COMPREPLY[@]}")"
    [[ "$j" == *serve* && "$j" == *openchamber* && "$j" == *list* ]] && ok "completion: subcommands offered" || bad "completion: subcommands ($j)"
  else bad "completion: _oc_sandbox defined"; fi
else bad "completion: oc-sandbox.bash exists"; fi

if [[ -s "$AI_COMP" ]]; then
  COMPREPLY=()
  # shellcheck source=/dev/null
  source "$AI_COMP" 2>/dev/null
  COMP_WORDS=("ai-sandbox" ""); COMP_CWORD=1; _ai_sandbox
  j="$(printf '<%s>' "${COMPREPLY[@]}")"
  [[ "$j" == *"<oc>"* && "$j" != *"<serve>"* && "$j" != *"<openchamber>"* ]] \
    && ok "completion: ai-sandbox offers oc, not serve/openchamber" || bad "completion: ai-sandbox subcommands ($j)"
else bad "completion: ai-sandbox.bash exists"; fi

# zsh _arguments ends an option explanation at the first `]`; nested brackets or
# unescaped colons inside the explanation produce "invalid option definition".
for zc in "$ROOT/share/ai-sandbox/completions/_ai-sandbox" \
          "$ROOT/share/ai-sandbox/completions/_oc-sandbox"; do
  if grep -Eq "^[[:space:]]*'--[^']*=\[[^]]*(\[|:)[^]]*\]" "$zc"; then
    bad "completion: $(basename "$zc") option explanation has nested brackets/colons"
  else
    ok "completion: $(basename "$zc") option explanations are zsh-safe"
  fi
done

echo ""
echo "$pass passed, $fail failed"
[[ $fail -eq 0 ]]