#!/bin/bash
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LAUNCHER="$SCRIPT_DIR/../../bin/ai-sandbox"
# shellcheck source=/dev/null
source "$LAUNCHER"

pass=0
fail=0
PROFILE_TMP_DIRS=()
cleanup_launcher_tests() {
    local dir
    for dir in "${PROFILE_TMP_DIRS[@]}"; do
        rm -rf "$dir"
    done
}
trap cleanup_launcher_tests EXIT

ok() { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }
assert_eq() {
    local name="$1" expected="$2" actual="$3"
    if [[ "$actual" == "$expected" ]]; then ok "$name"; else bad "$name (expected '$expected', got '$actual')"; fi
}

unset HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY
unset http_proxy https_proxy all_proxy no_proxy
unset SANDBOX_PROGRESS

if declare -F configure_proxy_env >/dev/null; then
    SANDBOX_PROXY_ENV_PASSTHROUGH=true
    HTTP_PROXY='http://uppercase-http.test:8001'
    HTTPS_PROXY='http://user:p@ss@uppercase-https.test:8002/path with space'
    ALL_PROXY='socks5://uppercase-all.test:8003'
    NO_PROXY='localhost,127.0.0.1,.internal.test'
    http_proxy='http://lowercase-http.test:9001'
    https_proxy='http://lowercase-https.test:9002'
    all_proxy='socks5://lowercase-all.test:9003'
    no_proxy='localhost,.lowercase.test'
    configure_proxy_env
    assert_eq "proxy: all eight variables produce argument pairs" "16" "${#PROXY_ENV_ARGS[@]}"
    PROXY_JOINED="$(printf '<%s>' "${PROXY_ENV_ARGS[@]}")"
    [[ "$PROXY_JOINED" == *'<HTTPS_PROXY=http://user:p@ss@uppercase-https.test:8002/path with space>'* ]] &&
      ok "proxy: values preserve spaces and punctuation" ||
      bad "proxy: values preserve spaces and punctuation ($PROXY_JOINED)"
    [[ "$PROXY_JOINED" == *'<HTTP_PROXY=http://uppercase-http.test:8001>'* &&
       "$PROXY_JOINED" == *'<ALL_PROXY=socks5://uppercase-all.test:8003>'* &&
       "$PROXY_JOINED" == *'<NO_PROXY=localhost,127.0.0.1,.internal.test>'* &&
       "$PROXY_JOINED" == *'<http_proxy=http://lowercase-http.test:9001>'* &&
       "$PROXY_JOINED" == *'<https_proxy=http://lowercase-https.test:9002>'* &&
       "$PROXY_JOINED" == *'<all_proxy=socks5://lowercase-all.test:9003>'* &&
       "$PROXY_JOINED" == *'<no_proxy=localhost,.lowercase.test>'* ]] &&
      ok "proxy: uppercase and lowercase names are forwarded independently" ||
      bad "proxy: uppercase and lowercase names ($PROXY_JOINED)"

    HTTPS_PROXY=
    configure_proxy_env
    assert_eq "proxy: empty variables are omitted" "14" "${#PROXY_ENV_ARGS[@]}"

    SANDBOX_PROXY_ENV_PASSTHROUGH=false
    configure_proxy_env
    assert_eq "proxy: disabled passthrough emits no arguments" "0" "${#PROXY_ENV_ARGS[@]}"
else
    bad "proxy: configure_proxy_env function exists"
fi

unset HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY
unset http_proxy https_proxy all_proxy no_proxy SANDBOX_PROXY_ENV_PASSTHROUGH

# Host time and locale reach every agent run.
if declare -F configure_host_settings >/dev/null; then
    TZ='Pacific/Auckland' LANG='en_US.UTF-8' LC_TIME='C.UTF-8' LANGUAGE='en_US:en' configure_host_settings
    HOST_SETTINGS_JOINED="$(printf '<%s>' "${HOST_SETTINGS_ENV_ARGS[@]}" "${HOST_SETTINGS_VOLUME_ARGS[@]}")"
    [[ "$HOST_SETTINGS_JOINED" == *'<-e><TZ=Pacific/Auckland>'* &&
       "$HOST_SETTINGS_JOINED" == *'<-e><LANG=en_US.UTF-8>'* &&
       "$HOST_SETTINGS_JOINED" == *'<-e><LC_TIME=C.UTF-8>'* &&
       "$HOST_SETTINGS_JOINED" == *'<-e><LANGUAGE=en_US:en>'* ]] &&
      ok "host settings: timezone and locale are forwarded" ||
      bad "host settings: timezone and locale are forwarded ($HOST_SETTINGS_JOINED)"
    if [[ -f /etc/localtime ]]; then
        [[ "$HOST_SETTINGS_JOINED" == *'<-v></etc/localtime:/etc/localtime:ro>'* ]] &&
          ok "host settings: localtime is mounted read-only" ||
          bad "host settings: localtime mount ($HOST_SETTINGS_JOINED)"
    fi
    if [[ -f /etc/timezone ]]; then
        [[ "$HOST_SETTINGS_JOINED" == *'<-v></etc/timezone:/etc/timezone:ro>'* ]] &&
          ok "host settings: timezone name is mounted read-only" ||
          bad "host settings: timezone name mount ($HOST_SETTINGS_JOINED)"
    fi
    TZ='' LANG='' LC_TIME='' LANGUAGE='' configure_host_settings
    HOST_SETTINGS_JOINED="$(printf '<%s>' "${HOST_SETTINGS_ENV_ARGS[@]}")"
    [[ "$HOST_SETTINGS_JOINED" != *'<TZ='* && "$HOST_SETTINGS_JOINED" != *'<LANG='* &&
       "$HOST_SETTINGS_JOINED" != *'<LC_TIME='* && "$HOST_SETTINGS_JOINED" != *'<LANGUAGE='* ]] &&
      ok "host settings: empty values are omitted" ||
      bad "host settings: empty values are omitted ($HOST_SETTINGS_JOINED)"
else
    bad "host settings: configure_host_settings function exists"
fi

parse_launcher_args
assert_eq "parse: default workspace is empty sentinel" "" "$WORKSPACE_ARG"
assert_eq "parse: no CLI tool override" "" "$CLI_TOOL"
assert_eq "parse: no tool args" "0" "${#TOOL_USER_ARGS[@]}"

parse_launcher_args --tool codex "/tmp/project with spaces" -- --model "gpt-5.4" "prompt with spaces"
assert_eq "parse: tool" "codex" "$CLI_TOOL"
assert_eq "parse: workspace" "/tmp/project with spaces" "$WORKSPACE_ARG"
assert_eq "parse: passthrough count" "3" "${#TOOL_USER_ARGS[@]}"
assert_eq "parse: passthrough first" "--model" "${TOOL_USER_ARGS[0]}"
assert_eq "parse: passthrough spaced value" "prompt with spaces" "${TOOL_USER_ARGS[2]}"

parse_launcher_args --allow-local-git
assert_eq "parse: allow-local-git sets CLI_ALLOW_LOCAL_GIT" "true" "${CLI_ALLOW_LOCAL_GIT:-}"

parse_launcher_args
assert_eq "parse: no flag leaves CLI_ALLOW_LOCAL_GIT empty" "" "${CLI_ALLOW_LOCAL_GIT:-}"

parse_launcher_args --allow-local-git --tool codex
assert_eq "parse: allow-local-git with tool" "true" "${CLI_ALLOW_LOCAL_GIT:-}"
assert_eq "parse: tool with allow-local-git" "codex" "$CLI_TOOL"

parse_launcher_args --tool codex --allow-local-git
assert_eq "parse: flag order independence (tool)" "codex" "$CLI_TOOL"
assert_eq "parse: flag order independence (override)" "true" "${CLI_ALLOW_LOCAL_GIT:-}"

parse_launcher_args --git-preset daily
assert_eq "parse: git-preset sets CLI_GIT_PRESET" "daily" "${CLI_GIT_PRESET:-}"

parse_launcher_args --tool codex --git-preset strict
assert_eq "parse: git-preset with tool" "codex" "$CLI_TOOL"
assert_eq "parse: git-preset strict value" "strict" "${CLI_GIT_PRESET:-}"

parse_launcher_args
assert_eq "parse: no flag leaves CLI_GIT_PRESET empty" "" "${CLI_GIT_PRESET:-}"

parse_launcher_args --runtime bwrap
assert_eq "parse: runtime sets CLI_RUNTIME" "bwrap" "${CLI_RUNTIME:-}"
parse_launcher_args --runtime=opencode-only
assert_eq "parse: runtime equals form" "opencode-only" "${CLI_RUNTIME:-}"
parse_launcher_args --read-home
assert_eq "parse: read-home sets CLI_READ_HOME" "true" "${CLI_READ_HOME:-}"
parse_launcher_args --auto-symlinks-mode rw
assert_eq "parse: auto-symlinks-mode sets CLI_AUTO_SYMLINKS_MODE" "rw" "${CLI_AUTO_SYMLINKS_MODE:-}"
parse_launcher_args --auto-symlinks-mode=ro
assert_eq "parse: auto-symlinks-mode equals form" "ro" "${CLI_AUTO_SYMLINKS_MODE:-}"
parse_launcher_args
assert_eq "parse: no runtime leaves CLI_RUNTIME empty" "" "${CLI_RUNTIME:-}"
assert_eq "parse: no read-home leaves CLI_READ_HOME empty" "" "${CLI_READ_HOME:-}"
assert_eq "parse: no auto-symlinks-mode leaves CLI_AUTO_SYMLINKS_MODE empty" "" "${CLI_AUTO_SYMLINKS_MODE:-}"
if parse_launcher_args --runtime >/dev/null 2>&1; then bad "parse: missing runtime value"; else ok "parse: missing runtime value"; fi
if parse_launcher_args --read-home=true >/dev/null 2>&1; then bad "parse: read-home equals value rejected"; else ok "parse: read-home equals value rejected"; fi
if parse_launcher_args --auto-symlinks-mode >/dev/null 2>&1; then bad "parse: missing auto-symlinks-mode value"; else ok "parse: missing auto-symlinks-mode value"; fi
if parse_launcher_args --auto-symlinks-mode banana >/dev/null 2>&1; then bad "parse: invalid auto-symlinks-mode value"; else ok "parse: invalid auto-symlinks-mode value"; fi

WORKSPACE_CONFIG_VALID=false
USER_CONFIG_VALID=false
unset SANDBOX_RUNTIME SANDBOX_BWRAP_READ_HOME
assert_eq "resolve_runtime: default auto" "auto" "$(resolve_runtime "")"
assert_eq "resolve_runtime: CLI wins" "bwrap" "$(resolve_runtime bwrap)"
SANDBOX_RUNTIME=bwrap
assert_eq "resolve_runtime: env" "bwrap" "$(resolve_runtime "")"
assert_eq "resolve_runtime: CLI beats env" "docker" "$(resolve_runtime docker)"
unset SANDBOX_RUNTIME
assert_eq "resolve_read_home: default false" "false" "$(resolve_read_home "")"
assert_eq "resolve_read_home: CLI true" "true" "$(resolve_read_home true)"
SANDBOX_BWRAP_READ_HOME=true
assert_eq "resolve_read_home: env true" "true" "$(resolve_read_home "")"
assert_eq "resolve_read_home: CLI true beats env" "true" "$(resolve_read_home true)"
unset SANDBOX_BWRAP_READ_HOME

# --opt=value (single-token "=") form is accepted for every value-taking option.
parse_launcher_args --tool=codex
assert_eq "parse: tool equals form" "codex" "$CLI_TOOL"

parse_launcher_args --tool=opencode@v2.0.18
assert_eq "parse: tool equals form keeps @version" "opencode@v2.0.18" "$CLI_TOOL"

parse_launcher_args --git-preset=relaxed
assert_eq "parse: git-preset equals form" "relaxed" "${CLI_GIT_PRESET:-}"

parse_launcher_args --git-allow '^reset' --git-block '^stash pop' --git-allow '^checkout --' \
  --git-identity-name 'Test Bot' --git-identity-email 'bot@example.com' --no-git-host-config
assert_eq "parse: --git-allow collects rules" "2" "${#CLI_GIT_ALLOW[@]}"
assert_eq "parse: --git-allow first rule" "^reset" "${CLI_GIT_ALLOW[0]}"
assert_eq "parse: --git-allow second rule" "^checkout --" "${CLI_GIT_ALLOW[1]}"
assert_eq "parse: --git-block collects rules" "1" "${#CLI_GIT_BLOCK[@]}"
assert_eq "parse: --git-block first rule" "^stash pop" "${CLI_GIT_BLOCK[0]}"
assert_eq "parse: --git-identity-name sets value" "Test Bot" "${CLI_GIT_IDENTITY_NAME:-}"
assert_eq "parse: --git-identity-email sets value" "bot@example.com" "${CLI_GIT_IDENTITY_EMAIL:-}"
assert_eq "parse: --no-git-host-config sets false" "false" "${CLI_GIT_HOST_CONFIG_PASSTHROUGH:-}"

parse_launcher_args --git-allow=^commit --git-block=^tag --git-identity-name=Bot2 --git-identity-email=bot2@example.com
assert_eq "parse: --git-allow equals form" "^commit" "${CLI_GIT_ALLOW[0]}"
assert_eq "parse: --git-block equals form" "^tag" "${CLI_GIT_BLOCK[0]}"
assert_eq "parse: --git-identity-name equals form" "Bot2" "${CLI_GIT_IDENTITY_NAME:-}"
assert_eq "parse: --git-identity-email equals form" "bot2@example.com" "${CLI_GIT_IDENTITY_EMAIL:-}"

parse_launcher_args
assert_eq "parse: no --git-allow leaves array empty" "0" "${#CLI_GIT_ALLOW[@]}"
assert_eq "parse: no --git-block leaves array empty" "0" "${#CLI_GIT_BLOCK[@]}"
assert_eq "parse: no --git-identity-name leaves empty" "" "${CLI_GIT_IDENTITY_NAME:-}"
assert_eq "parse: no --git-identity-email leaves empty" "" "${CLI_GIT_IDENTITY_EMAIL:-}"
assert_eq "parse: no --no-git-host-config leaves empty" "" "${CLI_GIT_HOST_CONFIG_PASSTHROUGH:-}"

parse_launcher_args --browser
assert_eq "parse: --browser sets true" "true" "${CLI_BROWSER:-}"
parse_launcher_args --no-browser
assert_eq "parse: --no-browser sets false" "false" "${CLI_BROWSER:-}"
parse_launcher_args --browser-url http://localhost:9999/mcp
assert_eq "parse: --browser-url sets URL" "http://localhost:9999/mcp" "${CLI_BROWSER_MCP_URL:-}"
parse_launcher_args --browser-url=http://localhost:9191/mcp
assert_eq "parse: --browser-url equals form" "http://localhost:9191/mcp" "${CLI_BROWSER_MCP_URL:-}"
parse_launcher_args
assert_eq "parse: no browser leaves empty" "" "${CLI_BROWSER:-}"
assert_eq "parse: no browser-url leaves empty" "" "${CLI_BROWSER_MCP_URL:-}"
if parse_launcher_args --browser=true >/dev/null 2>&1; then bad "parse: --browser equals value rejected"; else ok "parse: --browser equals value rejected"; fi
if parse_launcher_args --browser-url >/dev/null 2>&1; then bad "parse: missing --browser-url value"; else ok "parse: missing --browser-url value"; fi
if parse_launcher_args --browser-url '' >/dev/null 2>&1; then bad "parse: empty --browser-url rejected"; else ok "parse: empty --browser-url rejected"; fi

parse_launcher_args --deny /secret/one --deny=/secret/two
assert_eq "parse: --deny collects paths" "2" "${#CLI_DENY[@]}"
assert_eq "parse: --deny first path" "/secret/one" "${CLI_DENY[0]}"
assert_eq "parse: --deny equals form" "/secret/two" "${CLI_DENY[1]}"
parse_launcher_args
assert_eq "parse: no --deny leaves array empty" "0" "${#CLI_DENY[@]}"
if parse_launcher_args --deny >/dev/null 2>&1; then bad "parse: missing --deny value"; else ok "parse: missing --deny value"; fi
if parse_launcher_args --deny '' >/dev/null 2>&1; then bad "parse: empty --deny rejected"; else ok "parse: empty --deny rejected"; fi

parse_launcher_args --no-mounts --no-language-caches --no-android --xdg-cache \
  --no-git-worktree --no-auto-symlinks --no-claude-config --no-codex-config \
  --no-opencode-config --no-opencode-data --no-opencode-cache --no-opencode-state
assert_eq "parse: --no-mounts sets false" "false" "${CLI_MOUNTS_ENABLED:-}"
assert_eq "parse: --no-language-caches sets false" "false" "${CLI_LANGUAGE_CACHES_ENABLED:-}"
assert_eq "parse: --no-android sets false" "false" "${CLI_ANDROID_ENABLED:-}"
assert_eq "parse: --xdg-cache sets true" "true" "${CLI_XDG_CACHE_ENABLED:-}"
assert_eq "parse: --no-git-worktree sets false" "false" "${CLI_AUTO_GIT_WORKTREE:-}"
assert_eq "parse: --no-auto-symlinks sets false" "false" "${CLI_AUTO_SYMLINKS:-}"
assert_eq "parse: --no-claude-config sets false" "false" "${CLI_CLAUDE_CONFIG_PASSTHROUGH:-}"
assert_eq "parse: --no-codex-config sets false" "false" "${CLI_CODEX_CONFIG_PASSTHROUGH:-}"
assert_eq "parse: --no-opencode-config sets false" "false" "${CLI_OPENCODE_CONFIG_PASSTHROUGH:-}"
assert_eq "parse: --no-opencode-data sets false" "false" "${CLI_OPENCODE_DATA_PASSTHROUGH:-}"
assert_eq "parse: --no-opencode-cache sets false" "false" "${CLI_OPENCODE_CACHE_PASSTHROUGH:-}"
assert_eq "parse: --no-opencode-state sets false" "false" "${CLI_OPENCODE_STATE_PASSTHROUGH:-}"

parse_launcher_args --no-xdg-cache
assert_eq "parse: --no-xdg-cache sets false" "false" "${CLI_XDG_CACHE_ENABLED:-}"
parse_launcher_args
assert_eq "parse: no mount toggles leave empty" "" "${CLI_MOUNTS_ENABLED:-}"
assert_eq "parse: no language-cache toggle leaves empty" "" "${CLI_LANGUAGE_CACHES_ENABLED:-}"
assert_eq "parse: no tool-config toggles leave empty" "" "${CLI_CLAUDE_CONFIG_PASSTHROUGH:-}${CLI_CODEX_CONFIG_PASSTHROUGH:-}${CLI_OPENCODE_CONFIG_PASSTHROUGH:-}${CLI_OPENCODE_DATA_PASSTHROUGH:-}${CLI_OPENCODE_CACHE_PASSTHROUGH:-}${CLI_OPENCODE_STATE_PASSTHROUGH:-}"

if parse_launcher_args --git-allow >/dev/null 2>&1; then bad "parse: missing --git-allow value"; else ok "parse: missing --git-allow value"; fi
if parse_launcher_args --git-allow '' >/dev/null 2>&1; then bad "parse: empty --git-allow rejected"; else ok "parse: empty --git-allow rejected"; fi
if parse_launcher_args --git-block >/dev/null 2>&1; then bad "parse: missing --git-block value"; else ok "parse: missing --git-block value"; fi
if parse_launcher_args --git-block '' >/dev/null 2>&1; then bad "parse: empty --git-block rejected"; else ok "parse: empty --git-block rejected"; fi
if parse_launcher_args --git-identity-name >/dev/null 2>&1; then bad "parse: missing --git-identity-name value"; else ok "parse: missing --git-identity-name value"; fi
if parse_launcher_args --git-identity-email >/dev/null 2>&1; then bad "parse: missing --git-identity-email value"; else ok "parse: missing --git-identity-email value"; fi

if parse_launcher_args --allow-local-git=true >/dev/null 2>&1; then bad "parse: flag with equals value rejected"; else ok "parse: flag with equals value rejected"; fi

# Reset state
unset CLI_ALLOW_LOCAL_GIT

if parse_launcher_args --tool >/dev/null 2>&1; then bad "parse: missing tool value"; else ok "parse: missing tool value"; fi
if parse_launcher_args --git-preset >/dev/null 2>&1; then bad "parse: missing git-preset value"; else ok "parse: missing git-preset value"; fi
if parse_launcher_args --bogus >/dev/null 2>&1; then bad "parse: unsupported option"; else ok "parse: unsupported option"; fi
if parse_launcher_args one two >/dev/null 2>&1; then bad "parse: multiple workspaces"; else ok "parse: multiple workspaces"; fi

# --mount collects extra-mount specs (repeatable, token and "=" forms).
parse_launcher_args --mount '~/.cache/opencode:rw' --mount '/opt/shared'
assert_eq "parse: --mount collects specs" "2" "${#CLI_MOUNTS[@]}"
assert_eq "parse: --mount first spec" "~/.cache/opencode:rw" "${CLI_MOUNTS[0]}"
assert_eq "parse: --mount second spec" "/opt/shared" "${CLI_MOUNTS[1]}"
parse_launcher_args --mount=~/.config/cc-switch
assert_eq "parse: --mount equals form" "~/.config/cc-switch" "${CLI_MOUNTS[0]}"
parse_launcher_args
assert_eq "parse: no --mount leaves CLI_MOUNTS empty" "0" "${#CLI_MOUNTS[@]}"
if parse_launcher_args --mount >/dev/null 2>&1; then bad "parse: missing --mount value"; else ok "parse: missing --mount value"; fi

WORKSPACE_CONFIG_VALID=false
USER_CONFIG_VALID=false
unset SANDBOX_TOOL
assert_eq "select: default Claude" "claude" "$(resolve_tool "")"
SANDBOX_TOOL=codex
assert_eq "select: environment" "codex" "$(resolve_tool "")"
SANDBOX_TOOL=opencode
assert_eq "select: environment opencode" "opencode" "$(resolve_tool "")"
assert_eq "select: CLI beats environment" "claude" "$(resolve_tool claude)"
unset SANDBOX_TOOL
if resolve_tool unknown >/dev/null 2>&1; then bad "select: unknown tool"; else ok "select: unknown tool"; fi
unset SANDBOX_TOOL

# Bundled @version: tool is echoed, version is captured in the global.
resolve_tool opencode@v1.29.11 >/dev/null
assert_eq "select: CLI bundled version keeps tool" "opencode" "$CLI_RESOLVED_TOOL"
assert_eq "select: CLI bundled version captured (with v)" "v1.29.11" "$CLI_TOOL_VERSION"
resolve_tool opencode@1.29.11 >/dev/null
assert_eq "select: CLI bundled version captured (no v)" "1.29.11" "$CLI_TOOL_VERSION"
resolve_tool claude >/dev/null
assert_eq "select: plain CLI clears bundled version" "" "$CLI_TOOL_VERSION"
resolve_tool codex@2.5.0 >/dev/null
assert_eq "select: bundled version on codex" "codex" "$CLI_RESOLVED_TOOL"
assert_eq "select: bundled version on codex captured" "2.5.0" "$CLI_TOOL_VERSION"
unset CLI_TOOL_VERSION CLI_RESOLVED_TOOL

if command -v yq >/dev/null 2>&1; then
    LAUNCHER_TMP="$(mktemp -d)"
    PROFILE_TMP_DIRS+=("$LAUNCHER_TMP")
    printf 'tool: codex\n' > "$LAUNCHER_TMP/workspace.yaml"
    printf 'tool: claude\n' > "$LAUNCHER_TMP/user.yaml"
    WORKSPACE_CONFIG="$LAUNCHER_TMP/workspace.yaml"
    USER_CONFIG="$LAUNCHER_TMP/user.yaml"
    WORKSPACE_CONFIG_VALID=true
    USER_CONFIG_VALID=true
    assert_eq "select: workspace beats user" "codex" "$(resolve_tool "")"
    SANDBOX_TOOL=claude
    assert_eq "select: environment beats workspace" "claude" "$(resolve_tool "")"
    assert_eq "select: CLI beats all config" "codex" "$(resolve_tool codex)"
    unset SANDBOX_TOOL

    WORKSPACE_CONFIG_VALID=false
    assert_eq "select: user fills workspace gap" "claude" "$(resolve_tool "")"
fi

# --- --help / print_help tests ---
if declare -F print_help >/dev/null; then
    ok "help: print_help function exists outside main guard"
else
    bad "help: print_help function exists outside main guard"
fi

HELP_OUT="$(print_help)"
[[ "$HELP_OUT" == *"USAGE:"* && "$HELP_OUT" == *"--tool"* && "$HELP_OUT" == *"--allow-local-git"* && "$HELP_OUT" == *"--git-preset"* ]] &&
  ok "help: print_help includes usage and options" ||
  bad "help: print_help includes usage and options"
[[ "$HELP_OUT" == *"--help"* && "$HELP_OUT" == *"--version"* ]] &&
  ok "help: print_help lists --help and --version" ||
  bad "help: print_help lists --help and --version"
[[ "$HELP_OUT" == *"--runtime"* && "$HELP_OUT" == *"--read-home"* && "$HELP_OUT" == *"--auto-symlinks-mode"* ]] &&
  ok "help: runtime options documented" ||
  bad "help: runtime options documented"
[[ "$HELP_OUT" == *"--git-allow"* && "$HELP_OUT" == *"--git-block"* && "$HELP_OUT" == *"--no-git-host-config"* &&
   "$HELP_OUT" == *"--browser"* && "$HELP_OUT" == *"--deny"* && "$HELP_OUT" == *"--no-mounts"* &&
   "$HELP_OUT" == *"--no-opencode-state"* ]] &&
  ok "help: one-off override options documented" ||
  bad "help: one-off override options documented"
[[ "$HELP_OUT" == *"  General:"* && "$HELP_OUT" == *"  Git policy and identity:"* &&
   "$HELP_OUT" == *"  Browser and privacy:"* && "$HELP_OUT" == *"  Mounts, caches, and passthrough:"* ]] &&
  ok "help: options are categorised" ||
  bad "help: options are categorised"

# --help must print usage on stdout, exit 0, and never reach docker.
HELP_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$HELP_DIR")
mkdir -p "$HELP_DIR/bin" "$HELP_DIR/home"
printf '#!/bin/sh\n: > "$DOCKER_CAPTURE"\n' > "$HELP_DIR/bin/docker"
chmod +x "$HELP_DIR/bin/docker"
help_code=0
help_out=$(DOCKER_CAPTURE="$HELP_DIR/called" HOME="$HELP_DIR/home" PATH="$HELP_DIR/bin:$PATH" bash "$LAUNCHER" --help 2>&1) || help_code=$?
[[ $help_code -eq 0 && "$help_out" == *"USAGE:"* && ! -e "$HELP_DIR/called" ]] &&
  ok "help: --help prints usage, exits 0, skips docker" ||
  bad "help: --help prints usage, exits 0, skips docker (code=$help_code)"

# Subcommand -h/--help must print usage, exit 0, and never reach docker, both
# before and after the action word.
SUBHELP_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$SUBHELP_DIR")
mkdir -p "$SUBHELP_DIR/bin" "$SUBHELP_DIR/home"
printf '#!/bin/sh\n: > "$DOCKER_CAPTURE"\n' > "$SUBHELP_DIR/bin/docker"
chmod +x "$SUBHELP_DIR/bin/docker"
for subhelp_args in "serve --help" "serve attach -h" "openchamber --help" "openchamber start --help" "openchamber stop -h"; do
    rm -f "$SUBHELP_DIR/called"
    subhelp_code=0
    subhelp_out=$(DOCKER_CAPTURE="$SUBHELP_DIR/called" HOME="$SUBHELP_DIR/home" PATH="$SUBHELP_DIR/bin:$PATH" bash "$LAUNCHER" $subhelp_args 2>&1) || subhelp_code=$?
    [[ $subhelp_code -eq 0 && "$subhelp_out" == *"USAGE:"* && ! -e "$SUBHELP_DIR/called" ]] &&
      ok "help: '$subhelp_args' prints usage, exits 0, skips docker" ||
      bad "help: '$subhelp_args' prints usage, exits 0, skips docker (code=$subhelp_code)"
done

# A bogus subcommand action still errors instead of printing help.
bogus_code=0
bogus_out=$(DOCKER_CAPTURE="$SUBHELP_DIR/called" HOME="$SUBHELP_DIR/home" PATH="$SUBHELP_DIR/bin:$PATH" bash "$LAUNCHER" openchamber bogus 2>&1) || bogus_code=$?
[[ $bogus_code -ne 0 && "$bogus_out" == *"openchamber requires start or stop"* ]] &&
  ok "help: a bogus openchamber action still errors" ||
  bad "help: a bogus openchamber action still errors (code=$bogus_code, out=$bogus_out)"

# --- resolve_allow_local tests ---
# Follows the resolve_tool pattern: CLI value wins, else resolve() from env/config/default.

# Without yq, only env var and default matter
WORKSPACE_CONFIG_VALID=false
USER_CONFIG_VALID=false
unset SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS
assert_eq "resolve_allow_local: default false" "false" "$(resolve_allow_local "")"
assert_eq "resolve_allow_local: CLI true wins" "true" "$(resolve_allow_local true)"
SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS=true
assert_eq "resolve_allow_local: env true" "true" "$(resolve_allow_local "")"
SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS=false
assert_eq "resolve_allow_local: env false" "false" "$(resolve_allow_local "")"
assert_eq "resolve_allow_local: CLI true beats env false" "true" "$(resolve_allow_local true)"
unset SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS

if command -v yq >/dev/null 2>&1; then
    ALLOW_TMP="$(mktemp -d)"
    PROFILE_TMP_DIRS+=("$ALLOW_TMP")
    printf 'git:\n  allow_local_operations: true\n' > "$ALLOW_TMP/workspace.yaml"
    printf 'git:\n  allow_local_operations: false\n' > "$ALLOW_TMP/user.yaml"
    WORKSPACE_CONFIG="$ALLOW_TMP/workspace.yaml"
    USER_CONFIG="$ALLOW_TMP/user.yaml"
    WORKSPACE_CONFIG_VALID=true
    USER_CONFIG_VALID=true
    unset SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS
    assert_eq "resolve_allow_local: workspace true beats user false" "true" "$(resolve_allow_local "")"
    WORKSPACE_CONFIG_VALID=false
    assert_eq "resolve_allow_local: user false when workspace invalid" "false" "$(resolve_allow_local "")"
    SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS=true
    assert_eq "resolve_allow_local: env beats workspace" "true" "$(resolve_allow_local "")"
    assert_eq "resolve_allow_local: CLI beats env" "false" "$(resolve_allow_local false)"
    unset SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS
fi

# --- resolve_git_preset tests ---
# Mirrors resolve_allow_local: CLI value wins, else resolve() from
# env/config/default. Default is "daily".
WORKSPACE_CONFIG_VALID=false
USER_CONFIG_VALID=false
unset SANDBOX_GIT_PRESET
assert_eq "resolve_git_preset: default daily" "daily" "$(resolve_git_preset "")"
assert_eq "resolve_git_preset: CLI strict wins" "strict" "$(resolve_git_preset strict)"
SANDBOX_GIT_PRESET=relaxed
assert_eq "resolve_git_preset: env relaxed" "relaxed" "$(resolve_git_preset "")"
assert_eq "resolve_git_preset: CLI beats env" "daily" "$(resolve_git_preset daily)"
unset SANDBOX_GIT_PRESET

if command -v yq >/dev/null 2>&1; then
    PRESET_TMP="$(mktemp -d)"
    PROFILE_TMP_DIRS+=("$PRESET_TMP")
    printf 'git:\n  policy:\n    preset: relaxed\n' > "$PRESET_TMP/workspace.yaml"
    printf 'git:\n  policy:\n    preset: strict\n' > "$PRESET_TMP/user.yaml"
    WORKSPACE_CONFIG="$PRESET_TMP/workspace.yaml"
    USER_CONFIG="$PRESET_TMP/user.yaml"
    WORKSPACE_CONFIG_VALID=true
    USER_CONFIG_VALID=true
    unset SANDBOX_GIT_PRESET
    assert_eq "resolve_git_preset: workspace beats user" "relaxed" "$(resolve_git_preset "")"
    WORKSPACE_CONFIG_VALID=false
    assert_eq "resolve_git_preset: user when workspace invalid" "strict" "$(resolve_git_preset "")"
    SANDBOX_GIT_PRESET=daily
    assert_eq "resolve_git_preset: env beats workspace" "daily" "$(resolve_git_preset "")"
    unset SANDBOX_GIT_PRESET
fi

# Restore state for subsequent tests
WORKSPACE_CONFIG_VALID=false
USER_CONFIG_VALID=false

reset_profile_context() {
    PROFILE_TMP="$(mktemp -d)"
    PROFILE_TMP_DIRS+=("$PROFILE_TMP")
    HOME="$PROFILE_TMP/host-home"
    SANDBOX_HOME="/home/tester"
    mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.config/opencode" "$HOME/.local/share/opencode" "$HOME/.cache/opencode" "$HOME/.local/state/opencode"
    printf '{}\n' > "$HOME/.claude.json"
    WORKSPACE_CONFIG="$PROFILE_TMP/missing-workspace.yaml"
    USER_CONFIG="$PROFILE_TMP/missing-user.yaml"
    WORKSPACE_CONFIG_VALID=false
    USER_CONFIG_VALID=false
    unset CLAUDE_VERSION CLAUDE_CONFIG_PASSTHROUGH CLAUDE_CONFIG_DIR CLAUDE_CONFIG_FILE
    unset CODEX_VERSION CODEX_CONFIG_PASSTHROUGH CODEX_CONFIG_DIR
    unset OPENCODE_VERSION OPENCODE_CONFIG_PASSTHROUGH OPENCODE_DATA_PASSTHROUGH OPENCODE_CACHE_PASSTHROUGH OPENCODE_STATE_PASSTHROUGH OPENCODE_CONFIG_DIR OPENCODE_DATA_DIR OPENCODE_CACHE_DIR OPENCODE_STATE_DIR
    unset XDG_STATE_HOME
    unset ANTHROPIC_API_KEY OPENAI_API_KEY
    unset CLI_TOOL_VERSION CLI_RESOLVED_TOOL
    unset TOOL_USER_ARGS
}

# Feature gates probe the resolved tool version before passing new flags.
if declare -F version_ge >/dev/null; then
    if version_ge "0.157.0" "0.157.0"; then ok "version_ge: equal versions pass"; else bad "version_ge: equal versions pass"; fi
    if version_ge "1.2.3" "0.157.0"; then ok "version_ge: newer major passes"; else bad "version_ge: newer major passes"; fi
    if version_ge "0.158.0" "0.157.0"; then ok "version_ge: newer minor passes"; else bad "version_ge: newer minor passes"; fi
    if version_ge "0.156.9" "0.157.0"; then bad "version_ge: older version rejected"; else ok "version_ge: older version rejected"; fi
    if version_ge "0.100.0" "0.157.0"; then bad "version_ge: much older version rejected"; else ok "version_ge: much older version rejected"; fi
    if version_ge "v0.160.0" "0.157.0"; then ok "version_ge: leading v accepted"; else bad "version_ge: leading v accepted"; fi
    if version_ge "latest" "0.157.0"; then ok "version_ge: dist-tag treated as current"; else bad "version_ge: dist-tag treated as current"; fi
    if version_ge "" "0.157.0"; then ok "version_ge: empty version treated as current"; else bad "version_ge: empty version treated as current"; fi
else
    bad "version_ge function exists"
fi

reset_profile_context
CLAUDE_VERSION=2.1.152
ANTHROPIC_API_KEY=anthropic-secret
OPENAI_API_KEY=openai-secret
configure_tool claude
assert_eq "profile Claude: package" "@anthropic-ai/claude-code@2.1.152" "$TOOL_PACKAGE"
assert_eq "profile Claude: autonomy flag" "--dangerously-skip-permissions" "${TOOL_DEFAULT_ARGS[0]}"
assert_eq "profile Claude: two mounts" "4" "${#TOOL_VOLUME_ARGS[@]}"
assert_eq "profile Claude: two env argument pairs" "4" "${#TOOL_ENV_ARGS[@]}"
assert_eq "profile Claude: auto-update disabled" "DISABLE_AUTOUPDATER=1" "${TOOL_ENV_ARGS[1]}"
assert_eq "profile Claude: API key name" "ANTHROPIC_API_KEY=anthropic-secret" "${TOOL_ENV_ARGS[3]}"

reset_profile_context
CODEX_VERSION=1.2.3
ANTHROPIC_API_KEY=anthropic-secret
OPENAI_API_KEY=openai-secret
configure_tool codex
assert_eq "profile Codex: package" "@openai/codex@1.2.3" "$TOOL_PACKAGE"
assert_eq "profile Codex: autonomy flag" "--dangerously-bypass-approvals-and-sandbox" "${TOOL_DEFAULT_ARGS[0]}"
assert_eq "profile Codex: daemon disabled" "--no-daemon" "${TOOL_DEFAULT_ARGS[1]}"
assert_eq "profile Codex: startup update check disabled" "check_for_update_on_startup=false" "${TOOL_DEFAULT_ARGS[3]}"
assert_eq "profile Codex: one mount" "2" "${#TOOL_VOLUME_ARGS[@]}"
assert_eq "profile Codex: mount destination" "$HOME/.codex:$SANDBOX_HOME/.codex" "${TOOL_VOLUME_ARGS[1]}"
assert_eq "profile Codex: only one API key pair" "2" "${#TOOL_ENV_ARGS[@]}"
assert_eq "profile Codex: API key name" "OPENAI_API_KEY=openai-secret" "${TOOL_ENV_ARGS[1]}"

reset_profile_context
CODEX_VERSION=0.155.9
configure_tool codex
assert_eq "profile Codex: pre-daemon-flag version keeps autonomy flag only" "1" "${#TOOL_DEFAULT_ARGS[@]}"

reset_profile_context
CODEX_VERSION=0.156.0
configure_tool codex
assert_eq "profile Codex: first daemon-flag version gets it" "--no-daemon" "${TOOL_DEFAULT_ARGS[1]}"

reset_profile_context
CODEX_VERSION=latest
configure_tool codex
assert_eq "profile Codex: latest keeps daemon flag" "--no-daemon" "${TOOL_DEFAULT_ARGS[1]}"
assert_eq "profile Codex: latest package" "@openai/codex@latest" "$TOOL_PACKAGE"

reset_profile_context
CODEX_VERSION=0.160.0
TOOL_USER_ARGS=(agents)
configure_tool codex
assert_eq "profile Codex: agents mode omits daemon flag" "3" "${#TOOL_DEFAULT_ARGS[@]}"
assert_eq "profile Codex: agents mode keeps update check off" "check_for_update_on_startup=false" "${TOOL_DEFAULT_ARGS[2]}"

reset_profile_context
CODEX_VERSION=0.160.0
TOOL_USER_ARGS=(--remote ws://localhost:3999)
configure_tool codex
assert_eq "profile Codex: remote mode omits daemon flag" "3" "${#TOOL_DEFAULT_ARGS[@]}"

reset_profile_context
CODEX_CONFIG_PASSTHROUGH=false
configure_tool codex
assert_eq "profile Codex: disabled passthrough" "0" "${#TOOL_VOLUME_ARGS[@]}"

reset_profile_context
CLAUDE_CONFIG_PASSTHROUGH=true
CLI_CLAUDE_CONFIG_PASSTHROUGH=false
configure_tool claude
assert_eq "profile Claude: CLI --no-claude-config overrides env" "0" "${#TOOL_VOLUME_ARGS[@]}"
unset CLI_CLAUDE_CONFIG_PASSTHROUGH

reset_profile_context
CODEX_CONFIG_PASSTHROUGH=true
CLI_CODEX_CONFIG_PASSTHROUGH=false
configure_tool codex
assert_eq "profile Codex: CLI --no-codex-config overrides env" "0" "${#TOOL_VOLUME_ARGS[@]}"
unset CLI_CODEX_CONFIG_PASSTHROUGH

reset_profile_context
CODEX_CONFIG_DIR="$PROFILE_TMP/custom codex"
mkdir -p "$CODEX_CONFIG_DIR"
configure_tool codex
assert_eq "profile Codex: custom mount preserves spaces" "$CODEX_CONFIG_DIR:$SANDBOX_HOME/.codex" "${TOOL_VOLUME_ARGS[1]}"

reset_profile_context
STUB_BIN="$PROFILE_TMP/bin"
mkdir -p "$STUB_BIN"
printf '#!/bin/sh\nprintf "codex-cli 4.5.6\\n"\n' > "$STUB_BIN/codex"
chmod +x "$STUB_BIN/codex"
OLD_PATH="$PATH"
PATH="$STUB_BIN:$PATH"
configure_tool codex
assert_eq "profile Codex: host version fallback" "@openai/codex@4.5.6" "$TOOL_PACKAGE"
PATH="$OLD_PATH"

reset_profile_context
EMPTY_BIN="$PROFILE_TMP/empty-bin"
/bin/mkdir -p "$EMPTY_BIN"
PATH="$EMPTY_BIN"
configure_tool codex
assert_eq "profile Codex: absent host CLI is unpinned" "@openai/codex" "$TOOL_PACKAGE"
PATH="$OLD_PATH"

reset_profile_context
OPENCODE_VERSION=1.18.29
ANTHROPIC_API_KEY=anthropic-secret
OPENAI_API_KEY=openai-secret
configure_tool opencode
assert_eq "profile OpenCode: v1 package" "opencode-ai@1.18.29" "$TOOL_PACKAGE"
assert_eq "profile OpenCode: v1 autonomy flag" "--auto" "${TOOL_DEFAULT_ARGS[0]}"
assert_eq "profile OpenCode: v1 has no standalone flag" "1" "${#TOOL_DEFAULT_ARGS[@]}"
assert_eq "profile OpenCode: four mounts" "8" "${#TOOL_VOLUME_ARGS[@]}"
assert_eq "profile OpenCode: config mount destination" "$HOME/.config/opencode:$SANDBOX_HOME/.config/opencode" "${TOOL_VOLUME_ARGS[1]}"
assert_eq "profile OpenCode: data mount destination" "$HOME/.local/share/opencode:$SANDBOX_HOME/.local/share/opencode" "${TOOL_VOLUME_ARGS[3]}"
assert_eq "profile OpenCode: cache mount destination" "$HOME/.cache/opencode:$SANDBOX_HOME/.cache/opencode" "${TOOL_VOLUME_ARGS[5]}"
assert_eq "profile OpenCode: state mount destination" "$HOME/.local/state/opencode:$SANDBOX_HOME/.local/state/opencode" "${TOOL_VOLUME_ARGS[7]}"
assert_eq "profile OpenCode: two API keys plus auto-update" "6" "${#TOOL_ENV_ARGS[@]}"
assert_eq "profile OpenCode: auto-update disabled" "OPENCODE_DISABLE_AUTOUPDATE=true" "${TOOL_ENV_ARGS[1]}"
[[ "$(printf '<%s>' "${TOOL_ENV_ARGS[@]}")" == *"<ANTHROPIC_API_KEY=anthropic-secret>"* &&
   "$(printf '<%s>' "${TOOL_ENV_ARGS[@]}")" == *"<OPENAI_API_KEY=openai-secret>"* ]] &&
  ok "profile OpenCode: both API key names forwarded" ||
  bad "profile OpenCode: both API key names forwarded ($(printf '<%s>' "${TOOL_ENV_ARGS[@]}"))"

reset_profile_context
OPENCODE_VERSION=2.0.18
ANTHROPIC_API_KEY=anthropic-secret
OPENAI_API_KEY=openai-secret
configure_tool opencode
assert_eq "profile OpenCode: v2 package" "@opencode/cli@2.0.18" "$TOOL_PACKAGE"
assert_eq "profile OpenCode: v2 autonomy flag" "--auto" "${TOOL_DEFAULT_ARGS[0]}"
assert_eq "profile OpenCode: v2 standalone flag" "--standalone" "${TOOL_DEFAULT_ARGS[1]}"
assert_eq "profile OpenCode: v2 four mounts" "8" "${#TOOL_VOLUME_ARGS[@]}"
assert_eq "profile OpenCode: v2 three env pairs" "6" "${#TOOL_ENV_ARGS[@]}"

reset_profile_context
OPENCODE_VERSION=latest
configure_tool opencode
assert_eq "profile OpenCode: latest resolves to the v2 package" "@opencode/cli@latest" "$TOOL_PACKAGE"

reset_profile_context
OPENCODE_VERSION=v2.0.18
configure_tool opencode
assert_eq "profile OpenCode: leading v in version is tolerated" "@opencode/cli@v2.0.18" "$TOOL_PACKAGE"

reset_profile_context
OPENCODE_CONFIG_PASSTHROUGH=false
OPENCODE_DATA_PASSTHROUGH=false
OPENCODE_CACHE_PASSTHROUGH=false
OPENCODE_STATE_PASSTHROUGH=false
configure_tool opencode
assert_eq "profile OpenCode: all passthroughs disabled" "0" "${#TOOL_VOLUME_ARGS[@]}"

reset_profile_context
OPENCODE_CONFIG_PASSTHROUGH=true
OPENCODE_DATA_PASSTHROUGH=true
OPENCODE_CACHE_PASSTHROUGH=true
OPENCODE_STATE_PASSTHROUGH=true
CLI_OPENCODE_CONFIG_PASSTHROUGH=false
CLI_OPENCODE_DATA_PASSTHROUGH=false
CLI_OPENCODE_CACHE_PASSTHROUGH=false
CLI_OPENCODE_STATE_PASSTHROUGH=false
configure_tool opencode
assert_eq "profile OpenCode: CLI --no-opencode-* disables all" "0" "${#TOOL_VOLUME_ARGS[@]}"
unset CLI_OPENCODE_CONFIG_PASSTHROUGH CLI_OPENCODE_DATA_PASSTHROUGH CLI_OPENCODE_CACHE_PASSTHROUGH CLI_OPENCODE_STATE_PASSTHROUGH

reset_profile_context
OPENCODE_CONFIG_PASSTHROUGH=false
configure_tool opencode
assert_eq "profile OpenCode: config-only passthrough" "6" "${#TOOL_VOLUME_ARGS[@]}"
assert_eq "profile OpenCode: data-only mount destination" "$HOME/.local/share/opencode:$SANDBOX_HOME/.local/share/opencode" "${TOOL_VOLUME_ARGS[1]}"

reset_profile_context
OPENCODE_CONFIG_DIR="$PROFILE_TMP/custom opencode config"
OPENCODE_DATA_DIR="$PROFILE_TMP/custom opencode data"
mkdir -p "$OPENCODE_CONFIG_DIR" "$OPENCODE_DATA_DIR"
configure_tool opencode
assert_eq "profile OpenCode: custom config mount preserves spaces" "$OPENCODE_CONFIG_DIR:$SANDBOX_HOME/.config/opencode" "${TOOL_VOLUME_ARGS[1]}"
assert_eq "profile OpenCode: custom data mount preserves spaces" "$OPENCODE_DATA_DIR:$SANDBOX_HOME/.local/share/opencode" "${TOOL_VOLUME_ARGS[3]}"

reset_profile_context
OPENCODE_CACHE_PASSTHROUGH=false
configure_tool opencode
assert_eq "profile OpenCode: cache-only passthrough disabled" "6" "${#TOOL_VOLUME_ARGS[@]}"

reset_profile_context
OPENCODE_CACHE_DIR="$PROFILE_TMP/custom opencode cache"
mkdir -p "$OPENCODE_CACHE_DIR"
configure_tool opencode
assert_eq "profile OpenCode: custom cache mount preserves spaces" "$OPENCODE_CACHE_DIR:$SANDBOX_HOME/.cache/opencode" "${TOOL_VOLUME_ARGS[5]}"

reset_profile_context
OPENCODE_STATE_PASSTHROUGH=false
configure_tool opencode
assert_eq "profile OpenCode: state-only passthrough disabled" "6" "${#TOOL_VOLUME_ARGS[@]}"

reset_profile_context
OPENCODE_STATE_DIR="$PROFILE_TMP/custom opencode state/opencode"
mkdir -p "$OPENCODE_STATE_DIR"
configure_tool opencode
assert_eq "profile OpenCode: custom state mount preserves spaces" "$OPENCODE_STATE_DIR:$SANDBOX_HOME/.local/state/opencode" "${TOOL_VOLUME_ARGS[7]}"

# OpenCode resolves its state directory from XDG_STATE_HOME, so the default
# source must follow it just like the other XDG tool dirs do.
reset_profile_context
XDG_STATE_HOME="$PROFILE_TMP/xdg-state"
mkdir -p "$XDG_STATE_HOME/opencode"
configure_tool opencode
assert_eq "profile OpenCode: XDG_STATE_HOME drives the state source" "$XDG_STATE_HOME/opencode:$SANDBOX_HOME/.local/state/opencode" "${TOOL_VOLUME_ARGS[7]}"
unset XDG_STATE_HOME

reset_profile_context
STUB_BIN="$PROFILE_TMP/bin"
mkdir -p "$STUB_BIN"
printf '#!/bin/sh\nprintf "opencode 1.2.3\\n"\n' > "$STUB_BIN/opencode"
chmod +x "$STUB_BIN/opencode"
OLD_PATH="$PATH"
PATH="$STUB_BIN:$PATH"
configure_tool opencode
assert_eq "profile OpenCode: host v1 version fallback" "opencode-ai@1.2.3" "$TOOL_PACKAGE"
PATH="$OLD_PATH"

# Bundled @version in the tool spec overrides env/config/host-version pins.
reset_profile_context
CLI_TOOL_VERSION=2.3.4
ANTHROPIC_API_KEY=anthropic-secret
OPENAI_API_KEY=openai-secret
configure_tool claude
assert_eq "profile Claude: bundled version wins" "@anthropic-ai/claude-code@2.3.4" "$TOOL_PACKAGE"

reset_profile_context
CLI_TOOL_VERSION=2.3.4
ANTHROPIC_API_KEY=anthropic-secret
OPENAI_API_KEY=openai-secret
configure_tool codex
assert_eq "profile Codex: bundled version wins" "@openai/codex@2.3.4" "$TOOL_PACKAGE"

reset_profile_context
CLI_TOOL_VERSION=v1.29.11
ANTHROPIC_API_KEY=anthropic-secret
OPENAI_API_KEY=openai-secret
configure_tool opencode
assert_eq "profile OpenCode: bundled v1 version wins package" "opencode-ai@v1.29.11" "$TOOL_PACKAGE"
assert_eq "profile OpenCode: bundled v1 version chips v1 flags" "--auto" "${TOOL_DEFAULT_ARGS[0]}"
assert_eq "profile OpenCode: bundled v1 version standalone omitted" "1" "${#TOOL_DEFAULT_ARGS[@]}"

reset_profile_context
CLI_TOOL_VERSION=v2.0.18
ANTHROPIC_API_KEY=anthropic-secret
OPENAI_API_KEY=openai-secret
configure_tool opencode
assert_eq "profile OpenCode: bundled v2 version wins package" "@opencode/cli@v2.0.18" "$TOOL_PACKAGE"
assert_eq "profile OpenCode: bundled v2 version chip" "--standalone" "${TOOL_DEFAULT_ARGS[1]}"

reset_profile_context
STUB_BIN="$PROFILE_TMP/bin-v2"
mkdir -p "$STUB_BIN"
printf '#!/bin/sh\nprintf "opencode v2.0.18\\n"\n' > "$STUB_BIN/opencode"
chmod +x "$STUB_BIN/opencode"
OLD_PATH="$PATH"
PATH="$STUB_BIN:$PATH"
configure_tool opencode
assert_eq "profile OpenCode: host v2 version fallback" "@opencode/cli@2.0.18" "$TOOL_PACKAGE"
assert_eq "profile OpenCode: host v2 uses standalone" "--standalone" "${TOOL_DEFAULT_ARGS[1]}"
PATH="$OLD_PATH"

reset_profile_context
EMPTY_BIN="$PROFILE_TMP/empty-bin"
/bin/mkdir -p "$EMPTY_BIN"
PATH="$EMPTY_BIN"
configure_tool opencode
assert_eq "profile OpenCode: absent host CLI defaults to the v1 package" "opencode-ai" "$TOOL_PACKAGE"
assert_eq "profile OpenCode: absent host CLI has no standalone flag" "1" "${#TOOL_DEFAULT_ARGS[@]}"
PATH="$OLD_PATH"

# PATH is emptied so detect_host_version finds no `opencode` on PATH. Otherwise
# an installed host opencode would run during version detection and create
# ~/.config/opencode, ~/.local/share/opencode, and ~/.local/state/opencode
# inside the fresh HOME, making the "absent" dirs exist and the mounts happen.
# (Same trick as the version tests.)
reset_profile_context
STUB_BIN="$PROFILE_TMP/absent-dirs"
NO_PATH="$PROFILE_TMP/nopath"
mkdir -p "$STUB_BIN" "$NO_PATH"
HOME="$PROFILE_TMP/empty-host-home"
PATH="$NO_PATH"
configure_tool opencode
assert_eq "profile OpenCode: absent host dirs are not mounted" "0" "${#TOOL_VOLUME_ARGS[@]}"
PATH="$OLD_PATH"

run_captured_launcher() {
    local capture_dir="$1"
    shift
    local LAUNCHER_RC=0
    mkdir -p "$capture_dir/bin" "$capture_dir/home"
    # The launcher may invoke docker more than once (cache warm-up run +
    # interactive run). Each invocation is captured in a numbered file;
    # `docker.args` always mirrors the LAST invocation (the interactive one),
    # which is what the pre-existing assertions read. Tests that need a
    # custom stub (warm-up failure / SIGINT) may pre-create bin/docker; the
    # default capturing stub is only installed when none exists yet.
    if [[ ! -x "$capture_dir/bin/docker" ]]; then
        printf '#!/bin/sh\nif [ "$1" = "info" ]; then exit 0; fi\nn=$(($(cat "$DOCKER_CAPTURE.count" 2>/dev/null || echo 0) + 1))\nprintf "%%s\\0" "$@" > "$DOCKER_CAPTURE.$n"\necho "$n" > "$DOCKER_CAPTURE.count"\ncp "$DOCKER_CAPTURE.$n" "$DOCKER_CAPTURE"\n' > "$capture_dir/bin/docker"
        chmod +x "$capture_dir/bin/docker"
    fi
    DOCKER_CAPTURE="$capture_dir/docker.args" \
    HOME="$capture_dir/home" \
    XDG_CONFIG_HOME="$capture_dir/home/.config" \
    SANDBOX_RUNTIME=docker \
    SANDBOX_UID=1234 \
    SANDBOX_GID=1234 \
    SANDBOX_USERNAME=tester \
    SANDBOX_HOME="${TEST_SANDBOX_HOME:-/home/tester}" \
    SANDBOX_CLEANUP="${TEST_SANDBOX_CLEANUP:-false}" \
    CLAUDE_VERSION=integration-test \
    CODEX_VERSION=integration-test \
    OPENCODE_VERSION=integration-test \
    HTTP_PROXY="${TEST_HTTP_PROXY:-}" \
    HTTPS_PROXY= ALL_PROXY= NO_PROXY= \
    http_proxy= https_proxy= all_proxy= no_proxy= \
    SANDBOX_PROXY_ENV_PASSTHROUGH="${TEST_PROXY_PASSTHROUGH:-true}" \
    AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" \
    PATH="$capture_dir/bin:$PATH" \
      bash "$LAUNCHER" "$@" >"$capture_dir/launcher.stdout" 2>"$capture_dir/launcher.stderr" || LAUNCHER_RC=$?
    mapfile -d '' -t CAPTURED_DOCKER_ARGS < "$capture_dir/docker.args"
    return "$LAUNCHER_RC"
}

CAPTURE_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR")
TEST_HTTP_PROXY='http://codex-proxy.test:7890'
LANG=C.UTF-8 run_captured_launcher "$CAPTURE_DIR" --tool codex "$SCRIPT_DIR/../.." -- --model "gpt test" resume
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *'<-e><LANG=C.UTF-8>'* ]] &&
  ok "integration: host locale reaches interactive run" ||
  bad "integration: host locale missing from interactive run ($CAPTURED_JOINED)"
if [[ -f /etc/localtime ]]; then
  [[ "$CAPTURED_JOINED" == *'<-v></etc/localtime:/etc/localtime:ro>'* ]] &&
    ok "integration: host timezone reaches interactive run" ||
    bad "integration: host timezone missing from interactive run ($CAPTURED_JOINED)"
fi
TIME_CAPTURE_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$TIME_CAPTURE_DIR")
TZ='Pacific/Auckland' run_captured_launcher "$TIME_CAPTURE_DIR" --tool codex "$SCRIPT_DIR/../.."
TIME_CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$TIME_CAPTURED_JOINED" == *'<-e><TZ=Pacific/Auckland>'* ]] &&
  ok "integration: host TZ override reaches interactive run" ||
  bad "integration: host TZ override missing from interactive run ($TIME_CAPTURED_JOINED)"
WARMUP_JOINED="$(xargs -0 -I '{}' printf '<%s>' '{}' < "$TIME_CAPTURE_DIR/docker.args.1")"
[[ "$WARMUP_JOINED" == *'<-e><TZ=Pacific/Auckland>'* ]] &&
  ok "integration: host TZ override reaches warm-up run" ||
  bad "integration: host TZ override missing from warm-up run ($WARMUP_JOINED)"
mapfile -d '' -t CAPTURED_DOCKER_ARGS < "$CAPTURE_DIR/docker.args"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<@openai/codex"* ]] &&
  ok "integration: Codex package reaches Docker" ||
  bad "integration: Codex package reaches Docker ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<--dangerously-bypass-approvals-and-sandbox><--no-daemon><-c><check_for_update_on_startup=false><-c><developer_instructions="*"<--model><gpt test><resume>"* ]] &&
  ok "integration: defaults and sandbox instructions precede exact passthrough args" ||
  bad "integration: passthrough ordering ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<-v><"*":/etc/ai-sandbox/environment.md:ro>"* ]] &&
  ok "integration: the environment note is bound into Docker" ||
  bad "integration: environment note bind missing ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<-e><HTTP_PROXY=http://codex-proxy.test:7890>"* ]] &&
  ok "integration: proxy reaches Codex Docker invocation" ||
  bad "integration: proxy reaches Codex Docker invocation ($CAPTURED_JOINED)"

CAPTURE_DIR_OPENCODE="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_OPENCODE")
run_captured_launcher "$CAPTURE_DIR_OPENCODE" --tool opencode "$SCRIPT_DIR/../.." -- --model "test model" resume
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<@opencode/cli@integration-test"* ]] &&
  ok "integration: OpenCode package reaches Docker" ||
  bad "integration: OpenCode package reaches Docker ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<--auto><--standalone><--model><test model><resume>"* ]] &&
  ok "integration: OpenCode defaults precede exact passthrough args" ||
  bad "integration: OpenCode passthrough ordering ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<-e><OPENCODE_DISABLE_AUTOUPDATE=true>"* ]] &&
  ok "integration: OpenCode auto-update disabled reaches Docker" ||
  bad "integration: OpenCode auto-update disabled missing ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *'OPENCODE_CONFIG_CONTENT={"instructions":["/etc/ai-sandbox/environment-brief.md"]}'* &&
   "$CAPTURED_JOINED" == *":/etc/ai-sandbox/environment-brief.md:ro"* ]] &&
  ok "integration: OpenCode receives the brief (not the full note) as instructions" ||
  bad "integration: OpenCode brief instructions missing ($CAPTURED_JOINED)"

CAPTURE_DIR_2="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_2")
TEST_PROXY_PASSTHROUGH=false
run_captured_launcher "$CAPTURE_DIR_2" "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<@anthropic-ai/claude-code"*"<--dangerously-skip-permissions>"* ]] &&
  ok "integration: default invocation remains Claude" ||
  bad "integration: default invocation remains Claude ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<-e><DISABLE_AUTOUPDATER=1>"* ]] &&
  ok "integration: Claude auto-update disabled reaches Docker" ||
  bad "integration: Claude auto-update disabled missing ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<--append-system-prompt>"*"Read /etc/ai-sandbox/environment.md"* ]] &&
  ok "integration: Claude gets the sandbox brief as an appended system prompt" ||
  bad "integration: Claude sandbox prompt missing ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" != *"<HTTP_PROXY=http://codex-proxy.test:7890>"* ]] &&
  ok "integration: disabled proxy does not reach Docker" ||
  bad "integration: disabled proxy reaches Docker ($CAPTURED_JOINED)"
unset TEST_HTTP_PROXY TEST_PROXY_PASSTHROUGH

# --- GIT_MODE_ENV_ARGS integration tests ---
CAPTURE_DIR_OVERRIDE="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_OVERRIDE")
run_captured_launcher "$CAPTURE_DIR_OVERRIDE" --allow-local-git "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS=true>"* ]] &&
  ok "integration: --allow-local-git reaches Docker env" ||
  bad "integration: --allow-local-git reaches Docker env ($CAPTURED_JOINED)"

CAPTURE_DIR_NO_OVERRIDE="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_NO_OVERRIDE")
run_captured_launcher "$CAPTURE_DIR_NO_OVERRIDE" "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" != *"<SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS=true>"* ]] &&
  ok "integration: no override flag omits env var" ||
  bad "integration: no override flag omits env var ($CAPTURED_JOINED)"

CAPTURE_DIR_ENV_OVERRIDE="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_ENV_OVERRIDE")
SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS=true run_captured_launcher "$CAPTURE_DIR_ENV_OVERRIDE" "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS=true>"* ]] &&
  ok "integration: env var override reaches Docker" ||
  bad "integration: env var override reaches Docker ($CAPTURED_JOINED)"
unset SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS

# --- SANDBOX_GIT_PRESET integration tests ---
CAPTURE_DIR_PRESET_DEFAULT="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_PRESET_DEFAULT")
run_captured_launcher "$CAPTURE_DIR_PRESET_DEFAULT" "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><SANDBOX_GIT_PRESET=daily>"* ]] &&
  ok "integration: default git preset (daily) reaches Docker env" ||
  bad "integration: default git preset reaches Docker env ($CAPTURED_JOINED)"

CAPTURE_DIR_PRESET_CLI="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_PRESET_CLI")
run_captured_launcher "$CAPTURE_DIR_PRESET_CLI" --git-preset strict "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><SANDBOX_GIT_PRESET=strict>"* ]] &&
  ok "integration: --git-preset strict reaches Docker env" ||
  bad "integration: --git-preset strict reaches Docker env ($CAPTURED_JOINED)"

CAPTURE_DIR_PRESET_ENV="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_PRESET_ENV")
SANDBOX_GIT_PRESET=relaxed run_captured_launcher "$CAPTURE_DIR_PRESET_ENV" "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><SANDBOX_GIT_PRESET=relaxed>"* ]] &&
  ok "integration: env var git preset reaches Docker" ||
  bad "integration: env var git preset reaches Docker ($CAPTURED_JOINED)"
unset SANDBOX_GIT_PRESET

# --- Git policy CLI override integration tests ---
GIT_CLI_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$GIT_CLI_DIR")
mkdir -p "$GIT_CLI_DIR/bin" "$GIT_CLI_DIR/home"
printf '[user]\n\tname = Host\n' > "$GIT_CLI_DIR/home/.gitconfig"
cat > "$GIT_CLI_DIR/bin/docker" <<'EOF'
#!/bin/sh
if [ "$1" = "info" ]; then exit 0; fi
printf '%s\0' "$@" > "$DOCKER_CAPTURE"
for a in "$@"; do
  case "$a" in
    *:/etc/ai-sandbox/git-policy.conf:ro)
      src="${a%%:/etc/ai-sandbox/git-policy.conf:ro}"
      cat "$src" > "$GIT_POLICY_CAPTURE"
      ;;
  esac
done
exit 0
EOF
chmod +x "$GIT_CLI_DIR/bin/docker"
GIT_POLICY_CAPTURE="$GIT_CLI_DIR/policy.conf" \
SANDBOX_GIT_POLICY_ALLOW='^env-allow' \
SANDBOX_GIT_POLICY_BLOCK='^env-block' \
run_captured_launcher "$GIT_CLI_DIR" --git-allow '^cli allow' --git-block '^cli block' \
  --git-identity-name 'CLI Bot' --git-identity-email 'cli@example.com' \
  --no-git-host-config "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ -f "$GIT_CLI_DIR/policy.conf" &&
   "$(grep -Fx '^env-allow' "$GIT_CLI_DIR/policy.conf")" == '^env-allow' &&
   "$(grep -Fx '^cli allow' "$GIT_CLI_DIR/policy.conf")" == '^cli allow' &&
   "$(grep -Fx '^env-block' "$GIT_CLI_DIR/policy.conf")" == '^env-block' &&
   "$(grep -Fx '^cli block' "$GIT_CLI_DIR/policy.conf")" == '^cli block' ]] &&
  ok "integration: --git-allow/--git-block append to the policy file" ||
  bad "integration: --git-allow/--git-block policy file ($(cat "$GIT_CLI_DIR/policy.conf" 2>/dev/null))"
[[ "$CAPTURED_JOINED" == *"<-e><GIT_AUTHOR_NAME=CLI Bot>"* &&
   "$CAPTURED_JOINED" == *"<-e><GIT_COMMITTER_NAME=CLI Bot>"* &&
   "$CAPTURED_JOINED" == *"<-e><GIT_AUTHOR_EMAIL=cli@example.com>"* &&
   "$CAPTURED_JOINED" == *"<-e><GIT_COMMITTER_EMAIL=cli@example.com>"* ]] &&
  ok "integration: --git-identity-* reach Docker env" ||
  bad "integration: --git-identity-* Docker env ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" != *":/home/tester/.gitconfig:ro"* ]] &&
  ok "integration: --no-git-host-config skips host gitconfig mount" ||
  bad "integration: --no-git-host-config gitconfig still mounted ($CAPTURED_JOINED)"

# --- Extra mount (configure_extra_mounts) tests ---
reset_extra_mounts() {
    SANDBOX_EXTRA_MOUNTS=""
    SANDBOX_EXTRA_MOUNTS_ENABLED=true
}

# No mounts configured -> no volume args
reset_extra_mounts
configure_extra_mounts
assert_eq "extra: empty list emits nothing" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# Disabled -> no volume args even when mounts are set
reset_extra_mounts
SANDBOX_EXTRA_MOUNTS="~/.config/cc-switch"
SANDBOX_EXTRA_MOUNTS_ENABLED=false
configure_extra_mounts
assert_eq "extra: disabled emits nothing" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# Host-only spec: same path, ~ expanded, default read-only
reset_extra_mounts
HOME="/host/alice"
SANDBOX_EXTRA_MOUNTS="~/.config/cc-switch"
configure_extra_mounts
assert_eq "extra: host-only spec" "-v" "${EXTRA_MOUNT_VOLUME_ARGS[0]}"
assert_eq "extra: host-only destination" "/host/alice/.config/cc-switch:/host/alice/.config/cc-switch:ro" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# Absolute host-only spec, no expansion, default ro
reset_extra_mounts
SANDBOX_EXTRA_MOUNTS="/opt/shared"
configure_extra_mounts
assert_eq "extra: absolute host-only" "-v" "${EXTRA_MOUNT_VOLUME_ARGS[0]}"
assert_eq "extra: absolute host-only dest" "/opt/shared:/opt/shared:ro" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# Explicit container destination + rw flag
reset_extra_mounts
HOME="/host/alice"
SANDBOX_EXTRA_MOUNTS="~/.cache/npm:/home/user/.cache/npm:rw"
configure_extra_mounts
assert_eq "extra: explicit dest rw" "/host/alice/.cache/npm:/home/user/.cache/npm:rw" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# Multiple specs on separate lines
reset_extra_mounts
HOME="/host/alice"
printf '~/.config/cc-switch\n~/.cache/npm:/home/user/.cache/npm:rw\n' > "$PROFILE_TMP/mounts.txt"
SANDBOX_EXTRA_MOUNTS="$(cat "$PROFILE_TMP/mounts.txt")"
configure_extra_mounts
assert_eq "extra: two specs produce two -v pairs" "4" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
assert_eq "extra: first spec" "/host/alice/.config/cc-switch:/host/alice/.config/cc-switch:ro" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "extra: second spec" "/host/alice/.cache/npm:/home/user/.cache/npm:rw" "${EXTRA_MOUNT_VOLUME_ARGS[3]}"

# Lines with surrounding whitespace are trimmed; blank lines ignored
reset_extra_mounts
HOME="/host/alice"
SANDBOX_EXTRA_MOUNTS=$'  ~/.config/cc-switch  \n   \n~/.cache/npm:ro'
configure_extra_mounts
assert_eq "extra: whitespace trimmed count" "4" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
assert_eq "extra: whitespace trimmed first" "/host/alice/.config/cc-switch:/host/alice/.config/cc-switch:ro" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "extra: whitespace trimmed third" "/host/alice/.cache/npm:/host/alice/.cache/npm:ro" "${EXTRA_MOUNT_VOLUME_ARGS[3]}"

# A single trailing-token "host:ro" is treated as a flag, container == host
assert_eq "extra: host:flag keeps same path" "/host/alice/.cache/npm:/host/alice/.cache/npm:ro" "${EXTRA_MOUNT_VOLUME_ARGS[3]}"

# Existing host dirs are recorded (deduped) for the extra-mount symlink scan.
EXTRA_HOSTS_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$EXTRA_HOSTS_DIR")
reset_extra_mounts
SANDBOX_EXTRA_MOUNTS="$EXTRA_HOSTS_DIR:rw"$'\n'"$EXTRA_HOSTS_DIR:ro"
configure_extra_mounts
assert_eq "extra: host dir recorded once for symlink scan" "1" "${#EXTRA_MOUNT_HOSTS[@]}"
assert_eq "extra: recorded host dir" "$EXTRA_HOSTS_DIR" "${EXTRA_MOUNT_HOSTS[0]}"

# A "symlinks=N" pseudo-flag sets that mount's scan depth and is stripped from
# the Docker -v flags.
EXTRA_DEPTH_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$EXTRA_DEPTH_DIR")
reset_extra_mounts
SANDBOX_EXTRA_MOUNTS="$EXTRA_DEPTH_DIR:rw,symlinks=2"
configure_extra_mounts
assert_eq "extra: symlinks pseudo-flag stripped from -v" "$EXTRA_DEPTH_DIR:$EXTRA_DEPTH_DIR:rw" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "extra: per-host symlink depth recorded" "2" "${EXTRA_MOUNT_DEPTHS[0]}"

# A "symlinks_mode=ro|rw" pseudo-flag sets the target mode for symlinks
# discovered under that mount and is stripped from the Docker -v flags.
reset_extra_mounts
SANDBOX_EXTRA_MOUNTS="$EXTRA_DEPTH_DIR:rw,symlinks=2,symlinks_mode=rw"
configure_extra_mounts
assert_eq "extra: symlinks_mode pseudo-flag stripped from -v" "$EXTRA_DEPTH_DIR:$EXTRA_DEPTH_DIR:rw" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "extra: per-host symlink mode recorded" "rw" "${EXTRA_MOUNT_SYMLINK_MODES[0]:-}"

# Duplicate host dirs are recorded once and the last depth/mode wins.
reset_extra_mounts
SANDBOX_EXTRA_MOUNTS="$EXTRA_DEPTH_DIR:rw,symlinks=2,symlinks_mode=rw"$'\n'"$EXTRA_DEPTH_DIR:ro,symlinks=0,symlinks_mode=ro"
configure_extra_mounts
assert_eq "extra: duplicate host recorded once" "1" "${#EXTRA_MOUNT_HOSTS[@]}"
assert_eq "extra: duplicate host keeps last depth" "0" "${EXTRA_MOUNT_DEPTHS[0]}"
assert_eq "extra: duplicate host keeps last mode" "ro" "${EXTRA_MOUNT_SYMLINK_MODES[0]:-}"

# An invalid depth warns and falls back to the inherited global depth.
reset_extra_mounts
SANDBOX_EXTRA_MOUNTS="$EXTRA_DEPTH_DIR:rw,symlinks=deep"
configure_extra_mounts 2>/dev/null
assert_eq "extra: invalid symlinks depth ignored" "" "${EXTRA_MOUNT_DEPTHS[0]:-}"

# An invalid symlinks_mode warns and inherits the global mode.
reset_extra_mounts
SANDBOX_EXTRA_MOUNTS="$EXTRA_DEPTH_DIR:rw,symlinks_mode=banana"
EXTRA_MODE_WARN="$(configure_extra_mounts 2>&1 >/dev/null)"
assert_eq "extra: invalid symlinks_mode ignored" "" "${EXTRA_MOUNT_SYMLINK_MODES[0]:-}"
[[ "$EXTRA_MODE_WARN" == *"symlinks_mode"* ]] &&
  ok "extra: invalid symlinks_mode warns" ||
  bad "extra: invalid symlinks_mode warns ($EXTRA_MODE_WARN)"

# --- CLI --mount (configure_cli_mounts) tests ---
# CLI entries reuse the exact mounts.extra grammar and ro/rw default.
HOME="/host/alice"
SANDBOX_EXTRA_MOUNTS_ENABLED=true
EXTRA_MOUNT_VOLUME_ARGS=()
CLI_MOUNTS=('~/.cache/opencode:rw' '~/.config/cc-switch')
configure_cli_mounts
assert_eq "cli mount: two specs produce two -v pairs" "4" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
assert_eq "cli mount: rw opt-in" "/host/alice/.cache/opencode:/host/alice/.cache/opencode:rw" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "cli mount: ro default at same path" "/host/alice/.config/cc-switch:/host/alice/.config/cc-switch:ro" "${EXTRA_MOUNT_VOLUME_ARGS[3]}"

# An explicit container path is honored like a config spec.
EXTRA_MOUNT_VOLUME_ARGS=()
CLI_MOUNTS=('~/.cache/npm:/home/user/.cache/npm:rw')
configure_cli_mounts
assert_eq "cli mount: explicit container path" "/host/alice/.cache/npm:/home/user/.cache/npm:rw" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# CLI entries append after config entries, so they win on same-path overlap.
SANDBOX_EXTRA_MOUNTS="~/.cache/opencode"
CLI_MOUNTS=('~/.cache/opencode:rw')
configure_extra_mounts
configure_cli_mounts
assert_eq "cli mount: appends after config" "4" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
assert_eq "cli mount: config entry ro first" "/host/alice/.cache/opencode:/host/alice/.cache/opencode:ro" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "cli mount: cli rw entry last (wins)" "/host/alice/.cache/opencode:/host/alice/.cache/opencode:rw" "${EXTRA_MOUNT_VOLUME_ARGS[3]}"

# The mounts master switch gates --mount too, with a visible warning.
SANDBOX_EXTRA_MOUNTS=""
EXTRA_MOUNT_VOLUME_ARGS=()
CLI_MOUNTS=('~/.cache/opencode:rw')
SANDBOX_EXTRA_MOUNTS_ENABLED=false
CLI_MOUNT_WARN="$(configure_cli_mounts 2>&1 >/dev/null)"
assert_eq "cli mount: disabled emits nothing" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
[[ "$CLI_MOUNT_WARN" == *"--mount"* ]] &&
  ok "cli mount: disabled warns about --mount" ||
  bad "cli mount: disabled warns about --mount ($CLI_MOUNT_WARN)"

# No CLI mounts is a no-op (and does not warn).
SANDBOX_EXTRA_MOUNTS_ENABLED=true
EXTRA_MOUNT_VOLUME_ARGS=()
CLI_MOUNTS=()
CLI_MOUNT_WARN="$(configure_cli_mounts 2>&1 >/dev/null)"
assert_eq "cli mount: empty is a no-op" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
assert_eq "cli mount: empty does not warn" "" "$CLI_MOUNT_WARN"

unset CLI_MOUNTS
reset_extra_mounts
unset HOME

# --- Extra mount integration: specs reach docker compose run ---
# run_captured_launcher sets HOME=$capture_dir/home, so "~" expands there.
CAPTURE_DIR_EXTRA="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_EXTRA")
SANDBOX_EXTRA_MOUNTS="~/.config/cc-switch:/home/tester/.config/cc-switch:ro" \
run_captured_launcher "$CAPTURE_DIR_EXTRA" "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-v><$CAPTURE_DIR_EXTRA/home/.config/cc-switch:/home/tester/.config/cc-switch:ro>"* ]] &&
  ok "extra: mount reaches docker compose run" ||
  bad "extra: mount reaches docker compose run ($CAPTURED_JOINED)"

# CLI --mount specs reach docker compose run with the same -v rendering.
CAPTURE_DIR_CLIMOUNT="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_CLIMOUNT")
run_captured_launcher "$CAPTURE_DIR_CLIMOUNT" --mount '~/.cache/opencode:rw' "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-v><$CAPTURE_DIR_CLIMOUNT/home/.cache/opencode:$CAPTURE_DIR_CLIMOUNT/home/.cache/opencode:rw>"* ]] &&
  ok "cli mount: --mount reaches docker compose run" ||
  bad "cli mount: --mount reaches docker compose run ($CAPTURED_JOINED)"

# --- Auto-detect mount tests (git worktree / symlinks) ---
reset_auto_mounts() {
    SANDBOX_EXTRA_MOUNTS_ENABLED=true
    SANDBOX_AUTO_GIT_WORKTREE=true
    SANDBOX_AUTO_SYMLINKS=true
    unset SANDBOX_AUTO_SYMLINKS_CONFIG SANDBOX_AUTO_SYMLINKS_DEPTH SANDBOX_AUTO_SYMLINKS_MODE
    unset SANDBOX_ANDROID_MODE ANDROID_HOME ANDROID_SDK_ROOT ANDROID_NDK_ROOT
    # Suppress the host's system NDK so unrelated auto-mount tests stay stable.
    ANDROID_NDK_HOME=/nonexistent/ai-sandbox-test-ndk
    SANDBOX_ANDROID_ENABLED=false
    AUTO_MOUNTED_CONTS=()
    AUTO_SYMLINK_ROOTS=()
    EXTRA_MOUNT_HOSTS=()
    EXTRA_MOUNT_DEPTHS=()
    EXTRA_MOUNT_SYMLINK_MODES=()
    EXTRA_MOUNT_VOLUME_ARGS=()
    AUTO_ENV_ARGS=()
}

# git worktree: .git is a *linked worktree* gitdir pointing at <commondir>/worktrees/<name>.
# Both the COMMON git dir (objects/refs) and the worktree git-dir (HEAD/index) are mounted rw.
AUTO_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_DIR")
COMMON_GIT="$AUTO_DIR/.git"
WORKTREE_GIT="$AUTO_DIR/.git/worktrees/feature"
mkdir -p "$WORKTREE_GIT"
WORKSPACE_DIR="$AUTO_DIR/linked-wt"
mkdir -p "$WORKSPACE_DIR"
printf 'gitdir: %s\n' "$WORKTREE_GIT" > "$WORKSPACE_DIR/.git"
reset_auto_mounts
configure_auto_mounts
assert_eq "auto git: rw flag first" "-v" "${EXTRA_MOUNT_VOLUME_ARGS[0]}"
assert_eq "auto git: COMMON git dir mounted rw (objects/refs)" "$COMMON_GIT:$COMMON_GIT" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "auto git: worktree git-dir mounted rw (HEAD/index)" "$WORKTREE_GIT:$WORKTREE_GIT" "${EXTRA_MOUNT_VOLUME_ARGS[3]}"

# git submodule: gitdir points at .git/modules/<name>, which is itself the common dir
AUTO_SUB="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_SUB")
SUB_GIT="$AUTO_SUB/.git/modules/sub"
mkdir -p "$SUB_GIT"
WORKSPACE_DIR="$AUTO_SUB/subw"
mkdir -p "$WORKSPACE_DIR"
printf 'gitdir: %s\n' "$SUB_GIT" > "$WORKSPACE_DIR/.git"
reset_auto_mounts
configure_auto_mounts
assert_eq "auto git: submodule module dir mounted once rw" "$SUB_GIT:$SUB_GIT" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "auto git: submodule mounts only one dir" "2" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# git relocated/standalone file-gitdir: gitdir points straight at the common dir
AUTO_DIR_SINGLE="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_DIR_SINGLE")
COMMON_SINGLE="$AUTO_DIR_SINGLE/common-git"
mkdir -p "$COMMON_SINGLE"
WORKSPACE_DIR="$AUTO_DIR_SINGLE/wt"
mkdir -p "$WORKSPACE_DIR"
printf 'gitdir: %s\n' "$COMMON_SINGLE" > "$WORKSPACE_DIR/.git"
reset_auto_mounts
configure_auto_mounts
assert_eq "auto git: standalone file-gitdir mounted rw" "$COMMON_SINGLE:$COMMON_SINGLE" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "auto git: standalone mounts only one dir" "2" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# git: .git is a real directory (main worktree) -> nothing to mount
AUTO_DIR_MAIN="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_DIR_MAIN")
WORKSPACE_DIR="$AUTO_DIR_MAIN/main-wt"
mkdir -p "$WORKSPACE_DIR/.git"
reset_auto_mounts
configure_auto_mounts
assert_eq "auto git: plain .git dir mounts nothing" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# git: relative gitdir path resolved against the worktree (linked worktree)
AUTO_DIR_REL="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_DIR_REL")
mkdir -p "$AUTO_DIR_REL/.git/worktrees/foo" "$AUTO_DIR_REL/main"
printf 'gitdir: ../.git/worktrees/foo\n' > "$AUTO_DIR_REL/main/.git"
WORKSPACE_DIR="$AUTO_DIR_REL/main"
reset_auto_mounts
configure_auto_mounts
assert_eq "auto git: relative gitdir common dir mounted" "$AUTO_DIR_REL/.git:$AUTO_DIR_REL/.git" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "auto git: relative gitdir worktree dir mounted" "$AUTO_DIR_REL/.git/worktrees/foo:$AUTO_DIR_REL/.git/worktrees/foo" "${EXTRA_MOUNT_VOLUME_ARGS[3]}"

# git: absent target dir (broken gitdir) -> no mount, no crash
AUTO_DIR_BROKEN="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_DIR_BROKEN")
WORKSPACE_DIR="$AUTO_DIR_BROKEN/wt"
mkdir -p "$WORKSPACE_DIR"
printf 'gitdir: /definitely/not/here\n' > "$WORKSPACE_DIR/.git"
reset_auto_mounts
configure_auto_mounts
assert_eq "auto git: broken gitdir mounts nothing" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# symlink: a skill symlink pointing outside the config root is mounted ro at its realpath
AUTO_SYM="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_SYM")
CLAUDE_CONFIG_DIR="$AUTO_SYM/.claude"
mkdir -p "$CLAUDE_CONFIG_DIR/skills"
SKILL_REAL="$AUTO_SYM/skills-real"
mkdir -p "$SKILL_REAL"
ln -s "$SKILL_REAL" "$CLAUDE_CONFIG_DIR/skills/my-skill"
SELECTED_TOOL=claude
CLAUDE_CONFIG_PASSTHROUGH=true
reset_auto_mounts
configure_auto_mounts
assert_eq "auto symlink: external target mounted ro" "$SKILL_REAL:$SKILL_REAL:ro" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# symlink: mounting the discovered target rw is opted in globally (or per mount)
reset_auto_mounts
SANDBOX_AUTO_SYMLINKS_MODE=rw
configure_auto_mounts
assert_eq "auto symlink: mode rw mounts external target rw" "$SKILL_REAL:$SKILL_REAL:rw" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# symlink: target already inside a mounted root -> skipped
ln -s "$AUTO_SYM/.claude/skills" "$CLAUDE_CONFIG_DIR/internal"
reset_auto_mounts
configure_auto_mounts
assert_eq "auto symlink: internal target skipped (only external ro)" "2" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# symlink: relative target resolved against the link's directory
AUTO_SYM_REL="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_SYM_REL")
CLAUDE_CONFIG_DIR="$AUTO_SYM_REL/.claude"
mkdir -p "$CLAUDE_CONFIG_DIR/skills"
mkdir -p "$AUTO_SYM_REL/shared-lib"
ln -s "$AUTO_SYM_REL/shared-lib" "$CLAUDE_CONFIG_DIR/skills/lib"
reset_auto_mounts
configure_auto_mounts
assert_eq "auto symlink: relative target resolved" "$AUTO_SYM_REL/shared-lib:$AUTO_SYM_REL/shared-lib:ro" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# symlink: unmounted config root (passthrough off) is not scanned
reset_auto_mounts
CLAUDE_CONFIG_PASSTHROUGH=false
configure_auto_mounts
assert_eq "auto symlink: passthrough off scans nothing" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# workspace symlink auto-detect (mounts.auto.symlinks.workspace): a symlink inside
# the workspace pointing OUTSIDE it is mounted ro; a symlink pointing INSIDE is
# skipped (already resolved by the whole-workspace bind mount); -maxdepth bounds
# how deep the scan descends, and depth 0 turns the workspace scan off entirely.
unset SELECTED_TOOL CLAUDE_CONFIG_DIR CLAUDE_CONFIG_PASSTHROUGH
AUTO_WS_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_WS_DIR")
WORKSPACE_DIR="$AUTO_WS_DIR/ws"
mkdir -p "$WORKSPACE_DIR/inside" "$WORKSPACE_DIR/nested" "$AUTO_WS_DIR/outside"
ln -s "$AUTO_WS_DIR/outside"  "$WORKSPACE_DIR/link-out"
ln -s "$WORKSPACE_DIR/inside" "$WORKSPACE_DIR/link-in"
ln -s "$AUTO_WS_DIR/outside"  "$WORKSPACE_DIR/nested/link-deep"

reset_auto_mounts
SANDBOX_AUTO_SYMLINKS_DEPTH=1
configure_auto_mounts
assert_eq "auto ws: external target mounted ro" "$AUTO_WS_DIR/outside:$AUTO_WS_DIR/outside:ro" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
assert_eq "auto ws: internal + beyond-depth links skipped" "2" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# workspace scan honors the global target mode
reset_auto_mounts
SANDBOX_AUTO_SYMLINKS_DEPTH=1
SANDBOX_AUTO_SYMLINKS_MODE=rw
configure_auto_mounts
assert_eq "auto ws: mode rw mounts external target rw" "$AUTO_WS_DIR/outside:$AUTO_WS_DIR/outside:rw" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# workspace depth 0 disables the workspace scan
reset_auto_mounts
SANDBOX_AUTO_SYMLINKS_DEPTH=0
configure_auto_mounts
assert_eq "auto ws: depth 0 scans nothing" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
unset SANDBOX_AUTO_SYMLINKS_DEPTH

# workspace symlink whose target does not exist is skipped (no crash)
AUTO_WS_BROKEN="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_WS_BROKEN")
WORKSPACE_DIR="$AUTO_WS_BROKEN/ws"
mkdir -p "$WORKSPACE_DIR"
ln -s "$AUTO_WS_BROKEN/does-not-exist" "$WORKSPACE_DIR/broken-link"
reset_auto_mounts
configure_auto_mounts
assert_eq "auto ws: dangling target skipped" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# extra mounts get the same symlink scan as the workspace: a link inside a
# mounts.extra host dir pointing outside every mounted root is mounted ro;
# links to another extra root or beyond the depth stay untouched.
AUTO_X_DIR="$(mktemp -d)"
AUTO_X_SIB="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_X_DIR" "$AUTO_X_SIB")
EXTRA_ROOT="$AUTO_X_DIR/extra"
mkdir -p "$EXTRA_ROOT/a/b/c" "$AUTO_X_DIR/out1" "$AUTO_X_DIR/out2" "$AUTO_X_DIR/out4" "$AUTO_X_SIB/target"
mkdir -p "$AUTO_X_DIR/ws"
WORKSPACE_DIR="$AUTO_X_DIR/ws"
ln -s "$AUTO_X_DIR/out1"        "$EXTRA_ROOT/link1"        # depth 1
ln -s "$AUTO_X_DIR/out2"        "$EXTRA_ROOT/a/b/link2"    # depth 3
ln -s "$AUTO_X_DIR/out4"        "$EXTRA_ROOT/a/b/c/link4"  # depth 4
ln -s "$AUTO_X_SIB/target"      "$EXTRA_ROOT/to-sibling"   # already-mounted extra root
reset_auto_mounts
SANDBOX_EXTRA_MOUNTS="$EXTRA_ROOT:rw"$'\n'"$AUTO_X_SIB:rw"
configure_extra_mounts
SANDBOX_AUTO_SYMLINKS_DEPTH=3
configure_auto_mounts
AUTO_X_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$AUTO_X_JOINED" == *"<-v><$AUTO_X_DIR/out1:$AUTO_X_DIR/out1:ro>"* ]] &&
  ok "auto extra: depth-1 external target mounted ro" ||
  bad "auto extra: depth-1 external target mounted ro ($AUTO_X_JOINED)"
[[ "$AUTO_X_JOINED" == *"<-v><$AUTO_X_DIR/out2:$AUTO_X_DIR/out2:ro>"* ]] &&
  ok "auto extra: depth-3 external target mounted ro" ||
  bad "auto extra: depth-3 external target mounted ro ($AUTO_X_JOINED)"
[[ "$AUTO_X_JOINED" != *"out4"* ]] &&
  ok "auto extra: beyond-depth target skipped" ||
  bad "auto extra: beyond-depth target skipped ($AUTO_X_JOINED)"
[[ "$AUTO_X_JOINED" != *"to-sibling"* && "$AUTO_X_JOINED" != *"$AUTO_X_SIB/target"* ]] &&
  ok "auto extra: target inside another extra root skipped" ||
  bad "auto extra: target inside another extra root skipped ($AUTO_X_JOINED)"
assert_eq "auto extra: two extra mounts + two detected links" "8" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
unset SANDBOX_AUTO_SYMLINKS_DEPTH SANDBOX_EXTRA_MOUNTS

# Each extra mount can override the shared scan depth; 0 disables that root.
AUTO_PD_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_PD_DIR")
mkdir -p "$AUTO_PD_DIR/a/sub" "$AUTO_PD_DIR/b/sub" "$AUTO_PD_DIR/c" \
         "$AUTO_PD_DIR/targets/out-a" "$AUTO_PD_DIR/targets/out-b" \
         "$AUTO_PD_DIR/targets/out-c" "$AUTO_PD_DIR/ws"
WORKSPACE_DIR="$AUTO_PD_DIR/ws"
ln -s "$AUTO_PD_DIR/targets/out-a" "$AUTO_PD_DIR/a/sub/link-a"   # depth 2
ln -s "$AUTO_PD_DIR/targets/out-b" "$AUTO_PD_DIR/b/sub/link-b"   # depth 2
ln -s "$AUTO_PD_DIR/targets/out-c" "$AUTO_PD_DIR/c/link-c"       # depth 1
reset_auto_mounts
SANDBOX_EXTRA_MOUNTS="$AUTO_PD_DIR/a:rw,symlinks=2"$'\n'"$AUTO_PD_DIR/b:rw"$'\n'"$AUTO_PD_DIR/c:rw,symlinks=0"
configure_extra_mounts
SANDBOX_AUTO_SYMLINKS_DEPTH=1
configure_auto_mounts
AUTO_PD_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$AUTO_PD_JOINED" == *"<-v><$AUTO_PD_DIR/targets/out-a:$AUTO_PD_DIR/targets/out-a:ro>"* ]] &&
  ok "auto extra depth: per-mount depth overrides the global depth" ||
  bad "auto extra depth: per-mount depth overrides the global depth ($AUTO_PD_JOINED)"
[[ "$AUTO_PD_JOINED" != *"out-b"* ]] &&
  ok "auto extra depth: omitted depth inherits the global depth" ||
  bad "auto extra depth: omitted depth inherits the global depth ($AUTO_PD_JOINED)"
[[ "$AUTO_PD_JOINED" != *"out-c"* ]] &&
  ok "auto extra depth: explicit 0 disables that root" ||
  bad "auto extra depth: explicit 0 disables that root ($AUTO_PD_JOINED)"
unset SANDBOX_AUTO_SYMLINKS_DEPTH SANDBOX_EXTRA_MOUNTS

# Per-extra-mount symlinks_mode overrides the global target mode in both
# directions; roots without it inherit the global mode.
AUTO_SM_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_SM_DIR")
mkdir -p "$AUTO_SM_DIR/a" "$AUTO_SM_DIR/b" \
         "$AUTO_SM_DIR/targets/out-a" "$AUTO_SM_DIR/targets/out-b" "$AUTO_SM_DIR/ws"
WORKSPACE_DIR="$AUTO_SM_DIR/ws"
ln -s "$AUTO_SM_DIR/targets/out-a" "$AUTO_SM_DIR/a/link-a"
ln -s "$AUTO_SM_DIR/targets/out-b" "$AUTO_SM_DIR/b/link-b"
reset_auto_mounts
SANDBOX_EXTRA_MOUNTS="$AUTO_SM_DIR/a:rw,symlinks=1,symlinks_mode=rw"$'\n'"$AUTO_SM_DIR/b:rw,symlinks=1"
configure_extra_mounts
SANDBOX_AUTO_SYMLINKS_MODE=ro
configure_auto_mounts
AUTO_SM_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$AUTO_SM_JOINED" == *"<-v><$AUTO_SM_DIR/targets/out-a:$AUTO_SM_DIR/targets/out-a:rw>"* ]] &&
  ok "auto extra mode: per-mount rw overrides the global ro default" ||
  bad "auto extra mode: per-mount rw overrides the global ro default ($AUTO_SM_JOINED)"
[[ "$AUTO_SM_JOINED" == *"<-v><$AUTO_SM_DIR/targets/out-b:$AUTO_SM_DIR/targets/out-b:ro>"* ]] &&
  ok "auto extra mode: omitted mode inherits the global ro default" ||
  bad "auto extra mode: omitted mode inherits the global ro default ($AUTO_SM_JOINED)"

reset_auto_mounts
SANDBOX_EXTRA_MOUNTS="$AUTO_SM_DIR/b:rw,symlinks=1,symlinks_mode=ro"
configure_extra_mounts
SANDBOX_AUTO_SYMLINKS_MODE=rw
configure_auto_mounts
AUTO_SM_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$AUTO_SM_JOINED" == *"<-v><$AUTO_SM_DIR/targets/out-b:$AUTO_SM_DIR/targets/out-b:ro>"* ]] &&
  ok "auto extra mode: per-mount ro overrides global rw" ||
  bad "auto extra mode: per-mount ro overrides global rw ($AUTO_SM_JOINED)"
unset SANDBOX_AUTO_SYMLINKS_DEPTH SANDBOX_AUTO_SYMLINKS_MODE SANDBOX_EXTRA_MOUNTS

# Explicit mounts are replayed after auto-detected ones, so they win on overlap
# (and a broad auto ro bind cannot shadow an explicitly mounted rw child).
AUTO_ORDER_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_ORDER_DIR")
mkdir -p "$AUTO_ORDER_DIR/common-git" "$AUTO_ORDER_DIR/wt" "$AUTO_ORDER_DIR/extra"
printf 'gitdir: %s\n' "$AUTO_ORDER_DIR/common-git" > "$AUTO_ORDER_DIR/wt/.git"
WORKSPACE_DIR="$AUTO_ORDER_DIR/wt"
reset_auto_mounts
SANDBOX_EXTRA_MOUNTS="$AUTO_ORDER_DIR/extra:rw"
configure_extra_mounts
configure_auto_mounts
assert_eq "auto order: explicit extra mount comes last" "$AUTO_ORDER_DIR/extra:$AUTO_ORDER_DIR/extra:rw" "${EXTRA_MOUNT_VOLUME_ARGS[${#EXTRA_MOUNT_VOLUME_ARGS[@]}-1]}"
assert_eq "auto order: auto git-dir comes first" "$AUTO_ORDER_DIR/common-git:$AUTO_ORDER_DIR/common-git" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
unset SANDBOX_EXTRA_MOUNTS

# auto disabled entirely via global switch
AUTO_OFF_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_OFF_DIR")
WORKSPACE_DIR="$AUTO_OFF_DIR/wt"
mkdir -p "$WORKSPACE_DIR" "$AUTO_OFF_DIR/git"
printf 'gitdir: %s\n' "$AUTO_OFF_DIR/git" > "$WORKSPACE_DIR/.git"
reset_auto_mounts
SANDBOX_EXTRA_MOUNTS_ENABLED=false
configure_auto_mounts
assert_eq "auto: global mounted.enabled=false disables all" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
unset SELECTED_TOOL CLAUDE_CONFIG_DIR CLAUDE_CONFIG_PASSTHROUGH SANDBOX_AUTO_GIT_WORKTREE SANDBOX_AUTO_SYMLINKS SANDBOX_AUTO_SYMLINKS_CONFIG SANDBOX_AUTO_SYMLINKS_DEPTH SANDBOX_AUTO_SYMLINKS_MODE SANDBOX_EXTRA_MOUNTS_ENABLED

# --- Language cache passthrough (mounts.language_caches) tests ---
CACHE_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CACHE_DIR")
mkdir -p "$CACHE_DIR/.npm" "$CACHE_DIR/.cache/pip" "$CACHE_DIR/.cargo/registry" \
         "$CACHE_DIR/go/pkg/mod" "$CACHE_DIR/ws"
HOME="$CACHE_DIR"
WORKSPACE_DIR="$CACHE_DIR/ws"
SANDBOX_HOME=/home/tester
RUNTIME=docker
WORKSPACE_CONFIG_VALID=false
USER_CONFIG_VALID=false
unset SANDBOX_LANGUAGE_CACHES_ENABLED SANDBOX_LANGUAGE_CACHES_MODE
unset SANDBOX_XDG_CACHE_ENABLED SANDBOX_XDG_CACHE_MODE XDG_CACHE_HOME

# Enabled by default: a fresh launch mounts the existing catalog caches.
reset_auto_mounts
configure_auto_mounts
assert_eq "lang cache: enabled by default" "8" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# Explicitly disabled: no cache mounts even when the dirs exist.
reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=false
configure_auto_mounts
assert_eq "lang cache: disabled with enabled=false" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# Enabled: every existing catalog dir is mounted rw at the sandbox-home
# equivalent; missing dirs are skipped (uv/deno/etc. were not created).
reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=true
configure_auto_mounts
CACHE_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$CACHE_JOINED" == *"<-v><$CACHE_DIR/.npm:/home/tester/.npm:rw>"* ]] &&
  ok "lang cache: npm cache mounted rw at the sandbox home" ||
  bad "lang cache: npm cache mounted rw at the sandbox home ($CACHE_JOINED)"
[[ "$CACHE_JOINED" == *"<-v><$CACHE_DIR/.cache/pip:/home/tester/.cache/pip:rw>"* ]] &&
  ok "lang cache: pip cache mounted rw" ||
  bad "lang cache: pip cache mounted rw ($CACHE_JOINED)"
[[ "$CACHE_JOINED" == *"<-v><$CACHE_DIR/.cargo/registry:/home/tester/.cargo/registry:rw>"* ]] &&
  ok "lang cache: cargo registry mounted rw" ||
  bad "lang cache: cargo registry mounted rw ($CACHE_JOINED)"
[[ "$CACHE_JOINED" == *"<-v><$CACHE_DIR/go/pkg/mod:/home/tester/go/pkg/mod:rw>"* ]] &&
  ok "lang cache: Go module cache mounted rw" ||
  bad "lang cache: Go module cache mounted rw ($CACHE_JOINED)"
assert_eq "lang cache: only the four existing catalog dirs" "8" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
[[ "$CACHE_JOINED" != *".cache/uv"* ]] &&
  ok "lang cache: missing host dirs are not mounted" ||
  bad "lang cache: missing host dirs are not mounted ($CACHE_JOINED)"

# Read-only mode reuses host caches without letting the sandbox write them.
reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=true
SANDBOX_LANGUAGE_CACHES_MODE=ro
configure_auto_mounts
CACHE_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$CACHE_JOINED" == *"<-v><$CACHE_DIR/.npm:/home/tester/.npm:ro>"* ]] &&
  ok "lang cache: mode ro mounts read-only" ||
  bad "lang cache: mode ro mounts read-only ($CACHE_JOINED)"

# An unknown mode warns and falls back to the safe read-only default.
CACHE_WARN="$(SANDBOX_LANGUAGE_CACHES_ENABLED=true SANDBOX_LANGUAGE_CACHES_MODE=banana bash -c '
  source "$1" >/dev/null 2>&1 || true
  LANGUAGE_CACHES_MODE=""
  resolve_language_caches
  printf '%s' "$LANGUAGE_CACHES_MODE"
' _ "$LAUNCHER" 2>&1)"
[[ "$CACHE_WARN" == *"invalid mounts.language_caches.mode"* && "$CACHE_WARN" == *"ro"* ]] &&
  ok "lang cache: invalid mode warns and falls back to ro" ||
  bad "lang cache: invalid mode warns and falls back to ro ($CACHE_WARN)"

# The mounts master switch disables caches too.
reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=true
SANDBOX_LANGUAGE_CACHES_MODE=rw
SANDBOX_EXTRA_MOUNTS_ENABLED=false
configure_auto_mounts
assert_eq "lang cache: mounts.enabled=false disables caches" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
SANDBOX_EXTRA_MOUNTS_ENABLED=true

# Seatbelt uses the macOS cache locations (Library/Caches, Library/pnpm), except
# for uv, which is XDG-style on macOS and lives under ~/.cache/uv.
mkdir -p "$CACHE_DIR/Library/Caches/pip" "$CACHE_DIR/Library/pnpm/store" "$CACHE_DIR/.cache/uv"
reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=true
RUNTIME=seatbelt
configure_auto_mounts
CACHE_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$CACHE_JOINED" == *"<-v><$CACHE_DIR/Library/Caches/pip:/home/tester/.cache/pip:rw>"* ]] &&
  ok "lang cache: seatbelt uses the macOS pip cache" ||
  bad "lang cache: seatbelt uses the macOS pip cache ($CACHE_JOINED)"
[[ "$CACHE_JOINED" == *"<-v><$CACHE_DIR/Library/pnpm/store:/home/tester/.local/share/pnpm/store:rw>"* ]] &&
  ok "lang cache: seatbelt uses the macOS pnpm store" ||
  bad "lang cache: seatbelt uses the macOS pnpm store ($CACHE_JOINED)"
[[ "$CACHE_JOINED" == *"<-v><$CACHE_DIR/.cache/uv:/home/tester/.cache/uv:rw>"* ]] &&
  ok "lang cache: seatbelt uses the XDG uv cache" ||
  bad "lang cache: seatbelt uses the XDG uv cache ($CACHE_JOINED)"
[[ "$CACHE_JOINED" != *"Library/Caches/uv"* ]] &&
  ok "lang cache: seatbelt does not expect a Library/Caches uv cache" ||
  bad "lang cache: seatbelt does not expect a Library/Caches uv cache ($CACHE_JOINED)"

# A workspace symlink into an auto-mounted cache is already visible: it is not
# re-mounted read-only over the writable cache.
reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=true
RUNTIME=docker
SANDBOX_AUTO_SYMLINKS_DEPTH=1
ln -s "$CACHE_DIR/.npm" "$WORKSPACE_DIR/npm-link"
configure_auto_mounts
CACHE_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$CACHE_JOINED" != *"$CACHE_DIR/.npm:$CACHE_DIR/.npm:ro"* ]] &&
  ok "lang cache: cache-internal symlink not shadowed read-only" ||
  bad "lang cache: cache-internal symlink not shadowed read-only ($CACHE_JOINED)"
rm -f "$WORKSPACE_DIR/npm-link"

# --- Android development passthrough (mounts.android) tests ---
# Android needs the SDK plus a few tooling dirs that are not generic language
# caches. The SDK follows ANDROID_HOME/ANDROID_SDK_ROOT, else the platform
# default; the others use their conventional sandbox-home locations.
ANDROID_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$ANDROID_DIR")
mkdir -p "$ANDROID_DIR/home/Android/Sdk" "$ANDROID_DIR/home/.android" \
         "$ANDROID_DIR/home/.gradle/caches" "$ANDROID_DIR/home/.konan" \
         "$ANDROID_DIR/ws"
HOME="$ANDROID_DIR/home"
WORKSPACE_DIR="$ANDROID_DIR/ws"
SANDBOX_HOME=/home/tester
RUNTIME=docker
SANDBOX_LANGUAGE_CACHES_ENABLED=false
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/Android/Sdk:$ANDROID_DIR/home/Android/Sdk:rw>"* ]] &&
  ok "android: default Linux SDK mounted rw at its host path" ||
  bad "android: default Linux SDK mount ($ANDROID_JOINED)"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/.android:/home/tester/.android:rw>"* ]] &&
  ok "android: ~/.android mounted rw at the sandbox home" ||
  bad "android: ~/.android mount ($ANDROID_JOINED)"
# The entire Gradle user home is shared: wrapper distributions, artifact
# caches, native libs, daemon/worker state, toolchain JDKs, notifications, and
# temp files all live under it.
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/.gradle:/home/tester/.gradle:rw>"* ]] &&
  ok "android: whole Gradle user home mounted rw" ||
  bad "android: whole Gradle user home mount ($ANDROID_JOINED)"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/.konan:/home/tester/.konan:rw>"* ]] &&
  ok "android: Kotlin/Native cache mounted rw" ||
  bad "android: Kotlin/Native cache mount ($ANDROID_JOINED)"
assert_eq "android: four directories mounted" "8" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
ANDROID_ENV_JOINED="$(printf '<%s>' "${AUTO_ENV_ARGS[@]}")"
assert_eq "android: ANDROID_HOME/ANDROID_SDK_ROOT exported" \
  "<-e><ANDROID_HOME=$ANDROID_DIR/home/Android/Sdk><-e><ANDROID_SDK_ROOT=$ANDROID_DIR/home/Android/Sdk>" \
  "$ANDROID_ENV_JOINED"

# The whole Gradle home is mounted before the language catalog, so the nested
# ~/.gradle/caches mount wins and keeps its own (here: rw vs android ro) mode.
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=ro
SANDBOX_LANGUAGE_CACHES_ENABLED=true
SANDBOX_LANGUAGE_CACHES_MODE=rw
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/.gradle:/home/tester/.gradle:ro>"*"<-v><$ANDROID_DIR/home/.gradle/caches:/home/tester/.gradle/caches:rw>"* ]] &&
  ok "android: nested Gradle caches keep their language-cache mode" ||
  bad "android: Gradle/nested cache mount order ($ANDROID_JOINED)"
SANDBOX_ANDROID_MODE=rw
SANDBOX_LANGUAGE_CACHES_ENABLED=false
unset SANDBOX_LANGUAGE_CACHES_MODE

# ANDROID_HOME wins over the default and ANDROID_SDK_ROOT; the custom path is
# mounted at its own host path so local.properties/ANDROID_HOME stay valid.
mkdir -p "$ANDROID_DIR/custom-sdk"
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
export ANDROID_HOME="$ANDROID_DIR/custom-sdk"
export ANDROID_SDK_ROOT="$ANDROID_DIR/ignored-sdk"
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/custom-sdk:$ANDROID_DIR/custom-sdk:rw>"* ]] &&
  ok "android: ANDROID_HOME overrides the default SDK" ||
  bad "android: ANDROID_HOME override ($ANDROID_JOINED)"
[[ "$ANDROID_JOINED" != *"$ANDROID_DIR/ignored-sdk"* && "$ANDROID_JOINED" != *"$ANDROID_DIR/home/Android/Sdk"* ]] &&
  ok "android: only the selected SDK is mounted" ||
  bad "android: selected SDK exclusivity ($ANDROID_JOINED)"
ANDROID_ENV_JOINED="$(printf '<%s>' "${AUTO_ENV_ARGS[@]}")"
[[ "$ANDROID_ENV_JOINED" == *"<ANDROID_HOME=$ANDROID_DIR/custom-sdk>"* &&
   "$ANDROID_ENV_JOINED" == *"<ANDROID_SDK_ROOT=$ANDROID_DIR/custom-sdk>"* ]] &&
  ok "android: both env vars point at the selected SDK" ||
  bad "android: env var selection ($ANDROID_ENV_JOINED)"
unset ANDROID_HOME ANDROID_SDK_ROOT

# ANDROID_SDK_ROOT is the fallback when ANDROID_HOME is unset.
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
export ANDROID_SDK_ROOT="$ANDROID_DIR/custom-sdk"
configure_auto_mounts
ANDROID_ENV_JOINED="$(printf '<%s>' "${AUTO_ENV_ARGS[@]}")"
[[ "$ANDROID_ENV_JOINED" == *"<ANDROID_SDK_ROOT=$ANDROID_DIR/custom-sdk>"* ]] &&
  ok "android: ANDROID_SDK_ROOT is honored" ||
  bad "android: ANDROID_SDK_ROOT fallback ($ANDROID_ENV_JOINED)"
unset ANDROID_SDK_ROOT

# A system/separate NDK is mounted and exported too.
mkdir -p "$ANDROID_DIR/android-ndk"
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
export ANDROID_NDK_HOME="$ANDROID_DIR/android-ndk"
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
ANDROID_ENV_JOINED="$(printf '<%s>' "${AUTO_ENV_ARGS[@]}")"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/android-ndk:$ANDROID_DIR/android-ndk:rw>"* &&
   "$ANDROID_ENV_JOINED" == *"<ANDROID_NDK_HOME=$ANDROID_DIR/android-ndk>"* ]] &&
  ok "android: NDK is mounted and exported" ||
  bad "android: NDK passthrough ($ANDROID_JOINED / $ANDROID_ENV_JOINED)"
unset ANDROID_NDK_HOME

# With no Android dirs nothing is mounted or exported. Explicit env paths
# suppress the built-in system candidates, keeping this independent of the host.
mkdir -p "$ANDROID_DIR/empty-home" "$ANDROID_DIR/empty-ws"
HOME="$ANDROID_DIR/empty-home"
WORKSPACE_DIR="$ANDROID_DIR/empty-ws"
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
export ANDROID_HOME="$ANDROID_DIR/missing-sdk"
export ANDROID_NDK_HOME="$ANDROID_DIR/missing-ndk"
configure_auto_mounts
assert_eq "android: missing dirs mount nothing" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
assert_eq "android: missing SDK exports no env" "0" "${#AUTO_ENV_ARGS[@]}"
unset ANDROID_HOME ANDROID_NDK_HOME

# Read-only mode reuses the SDK/tooling without allowing writes.
HOME="$ANDROID_DIR/home"
mkdir -p "$ANDROID_DIR/home/Android/Sdk"
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=ro
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/Android/Sdk:$ANDROID_DIR/home/Android/Sdk:ro>"* ]] &&
  ok "android: mode ro mounts read-only" ||
  bad "android: mode ro ($ANDROID_JOINED)"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/.gradle:/home/tester/.gradle:ro>"* ]] &&
  ok "android: mode ro applies to the Gradle home too" ||
  bad "android: mode ro Gradle home ($ANDROID_JOINED)"

# The emulator console auth token is a *file* the emulator reads from the host
# home while a sandboxed `adb emu ...` reads it from the sandbox home. It is
# mounted at the conventional sandbox-home path when it exists, and is not
# invented on the host when it does not (a host that never ran the emulator has
# nothing to share).
HOME="$ANDROID_DIR/home"
rm -f "$HOME/.emulator_console_auth_token"
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=rw
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" != *".emulator_console_auth_token"* ]] &&
  ok "android: missing console token is not mounted or created" ||
  bad "android: missing console token handled ($ANDROID_JOINED)"
[[ ! -e "$HOME/.emulator_console_auth_token" ]] &&
  ok "android: missing console token is not created on the host" ||
  bad "android: missing console token created on the host"

printf 'host-token-value' > "$HOME/.emulator_console_auth_token"
chmod 600 "$HOME/.emulator_console_auth_token"
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=rw
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/.emulator_console_auth_token:/home/tester/.emulator_console_auth_token:rw>"* ]] &&
  ok "android: console token mounted rw at the sandbox home" ||
  bad "android: console token mount ($ANDROID_JOINED)"
[[ "$ANDROID_JOINED" != *"$ANDROID_DIR/home:$ANDROID_DIR/home"* ]] &&
  ok "android: console token does not widen to the whole host home" ||
  bad "android: console token widened the host home ($ANDROID_JOINED)"
assert_eq "android: token makes five mounts" "10" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

# One spec serves all three backends: Docker mounts it at the sandbox home, and
# bwrap rewrites that path to the real host home (so the sandboxed `adb` and the
# host emulator read the same file); Seatbelt derives its write grant from the
# host side.
reset_auto_mounts
RUNTIME=bwrap
BWRAP_HOME="$HOME"
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=rw
configure_auto_mounts
bwrap_translate_mounts "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
BWRAP_JOINED="$(printf '<%s>' "${BWRAP_MOUNT_ARGS[@]}")"
[[ "$BWRAP_JOINED" == *"<--bind><$HOME/.emulator_console_auth_token><$HOME/.emulator_console_auth_token>"* ]] &&
  ok "android: bwrap binds the token at the real home path" ||
  bad "android: bwrap console token path ($BWRAP_JOINED)"
unset BWRAP_HOME
RUNTIME=docker

# Read-only mode shares the token read-only as well, matching every other
# Android leaf in that mode.
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=ro
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/.emulator_console_auth_token:/home/tester/.emulator_console_auth_token:ro>"* ]] &&
  ok "android: console token follows mode ro" ||
  bad "android: console token mode ro ($ANDROID_JOINED)"
SANDBOX_ANDROID_MODE=rw
rm -f "$HOME/.emulator_console_auth_token"

# Under bwrap --read-home HOME is the real home, so the token is already visible
# and a second bind would be redundant (and would target a symlink destination).
printf 'host-token-value' > "$HOME/.emulator_console_auth_token"
reset_auto_mounts
RUNTIME=bwrap
READ_HOME=true
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=rw
configure_auto_mounts
BWRAP_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$BWRAP_JOINED" != *".emulator_console_auth_token"* ]] &&
  ok "android: read-home bwrap does not duplicate the visible token bind" ||
  bad "android: read-home token duplicate ($BWRAP_JOINED)"
READ_HOME=false
RUNTIME=docker

# A symlinked token (a dotfiles manager keeping it outside the home) still gets
# one bind: bwrap resolves the source to its physical file.
mv "$HOME/.emulator_console_auth_token" "$ANDROID_DIR/dotfiles-token"
ln -s "$ANDROID_DIR/dotfiles-token" "$HOME/.emulator_console_auth_token"
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=rw
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" == *"<-v><$HOME/.emulator_console_auth_token:/home/tester/.emulator_console_auth_token:rw>"* ]] &&
  ok "android: a symlinked console token still gets one bind" ||
  bad "android: symlinked console token ($ANDROID_JOINED)"
rm -f "$HOME/.emulator_console_auth_token"

# A bind of a missing source makes Docker create a root-owned *directory* stub on
# the host (which would then silently break the emulator console for good), so a
# token path that is not a regular file is reported and never mounted.
rm -f "$HOME/.emulator_console_auth_token"
mkdir -p "$HOME/.emulator_console_auth_token"
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=rw
configure_auto_mounts 2>"$ANDROID_DIR/stub.err"
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" != *".emulator_console_auth_token"* ]] &&
  ok "android: a directory in place of the token is not mounted" ||
  bad "android: token directory stub mounted ($ANDROID_JOINED)"
grep -q "not a regular file" "$ANDROID_DIR/stub.err" &&
  ok "android: a directory in place of the token warns" ||
  bad "android: token directory stub warning missing"
rm -rf "$HOME/.emulator_console_auth_token"

# Enabled=off and the mounts master switch both disable it.
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=false
configure_auto_mounts
assert_eq "android: enabled=false mounts nothing" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
reset_auto_mounts
SANDBOX_ANDROID_ENABLED=true
SANDBOX_EXTRA_MOUNTS_ENABLED=false
configure_auto_mounts
assert_eq "android: mounts.enabled=false disables it" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
SANDBOX_EXTRA_MOUNTS_ENABLED=true

# Seatbelt uses the macOS Android Studio SDK location.
mkdir -p "$ANDROID_DIR/home/Library/Android/sdk"
reset_auto_mounts
RUNTIME=seatbelt
SANDBOX_ANDROID_ENABLED=true
configure_auto_mounts
ANDROID_JOINED="$(printf '<%s>' "${EXTRA_MOUNT_VOLUME_ARGS[@]}")"
[[ "$ANDROID_JOINED" == *"<-v><$ANDROID_DIR/home/Library/Android/sdk:$ANDROID_DIR/home/Library/Android/sdk:rw>"* ]] &&
  ok "android: seatbelt uses the macOS SDK default" ||
  bad "android: seatbelt SDK default ($ANDROID_JOINED)"

# Restore the shared fixture for the following cache tests.
HOME="$CACHE_DIR"
WORKSPACE_DIR="$CACHE_DIR/ws"
RUNTIME=docker
unset SANDBOX_ANDROID_ENABLED SANDBOX_ANDROID_MODE ANDROID_HOME ANDROID_SDK_ROOT
SANDBOX_LANGUAGE_CACHES_ENABLED=true
reset_auto_mounts

# --- Whole XDG cache root (mounts.xdg_cache) tests ---
# Separate switch, off by default; mounting it shares every tool's cache.
reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=false
SANDBOX_XDG_CACHE_ENABLED=false
configure_auto_mounts
assert_eq "xdg cache: disabled by default" "0" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"

reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=false
SANDBOX_XDG_CACHE_ENABLED=true
configure_auto_mounts
assert_eq "xdg cache: mounts the whole ~/.cache" "2" "${#EXTRA_MOUNT_VOLUME_ARGS[@]}"
assert_eq "xdg cache: whole ~/.cache rw" "$CACHE_DIR/.cache:/home/tester/.cache:rw" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# A non-default XDG_CACHE_HOME is mounted at the sandbox-home cache path.
mkdir -p "$CACHE_DIR/xdg-custom"
reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=false
SANDBOX_XDG_CACHE_ENABLED=true
XDG_CACHE_HOME="$CACHE_DIR/xdg-custom"
configure_auto_mounts
assert_eq "xdg cache: custom XDG_CACHE_HOME mounted" "$CACHE_DIR/xdg-custom:/home/tester/.cache:rw" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"
unset XDG_CACHE_HOME

# Read-only mode for the general cache.
reset_auto_mounts
SANDBOX_LANGUAGE_CACHES_ENABLED=false
SANDBOX_XDG_CACHE_ENABLED=true
SANDBOX_XDG_CACHE_MODE=ro
configure_auto_mounts
assert_eq "xdg cache: mode ro mounts read-only" "$CACHE_DIR/.cache:/home/tester/.cache:ro" "${EXTRA_MOUNT_VOLUME_ARGS[1]}"

# The general cache is mounted before the language catalog, so a nested
# language cache keeps its own mode.
reset_auto_mounts
SANDBOX_XDG_CACHE_ENABLED=true
SANDBOX_XDG_CACHE_MODE=rw
SANDBOX_LANGUAGE_CACHES_ENABLED=true
SANDBOX_LANGUAGE_CACHES_MODE=ro
configure_auto_mounts
XDG_LINE="$(printf '%s\n' "${EXTRA_MOUNT_VOLUME_ARGS[@]}" | grep -n -x -F "$CACHE_DIR/.cache:/home/tester/.cache:rw" | cut -d: -f1)"
PIP_LINE="$(printf '%s\n' "${EXTRA_MOUNT_VOLUME_ARGS[@]}" | grep -n -x -F "$CACHE_DIR/.cache/pip:/home/tester/.cache/pip:ro" | cut -d: -f1)"
[[ -n "$XDG_LINE" && -n "$PIP_LINE" && "$XDG_LINE" -lt "$PIP_LINE" ]] &&
  ok "xdg cache: mounted before nested language caches (their mode wins)" ||
  bad "xdg cache: ordering with language caches ($XDG_LINE/$PIP_LINE)"

unset SANDBOX_LANGUAGE_CACHES_ENABLED SANDBOX_LANGUAGE_CACHES_MODE
unset SANDBOX_XDG_CACHE_ENABLED SANDBOX_XDG_CACHE_MODE XDG_CACHE_HOME

unset SANDBOX_LANGUAGE_CACHES_ENABLED SANDBOX_LANGUAGE_CACHES_MODE
unset SANDBOX_XDG_CACHE_ENABLED SANDBOX_XDG_CACHE_MODE XDG_CACHE_HOME
unset SANDBOX_AUTO_SYMLINKS_DEPTH
unset HOME WORKSPACE_DIR SANDBOX_HOME RUNTIME

# Auto-detected mounts reach docker compose run (default tool = claude)
AUTO_INT="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_INT")
mkdir -p "$AUTO_INT/common-git" "$AUTO_INT/wt"
printf 'gitdir: %s\n' "$AUTO_INT/common-git" > "$AUTO_INT/wt/.git"
run_captured_launcher "$AUTO_INT/int" "$AUTO_INT/wt"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-v><$AUTO_INT/common-git:$AUTO_INT/common-git>"* ]] &&
  ok "auto integration: worktree common git dir reaches docker" ||
  bad "auto integration: worktree common git dir reaches docker ($CAPTURED_JOINED)"

run_captured_launcher "$AUTO_INT/int-no-cli" --no-git-worktree "$AUTO_INT/wt"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" != *"<-v><$AUTO_INT/common-git:$AUTO_INT/common-git>"* ]] &&
  ok "auto integration: --no-git-worktree skips git worktree mount" ||
  bad "auto integration: --no-git-worktree ($CAPTURED_JOINED)"

# Auto-detected symlink targets honor the rw mode end-to-end.
AUTO_SYM_INT="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$AUTO_SYM_INT")
mkdir -p "$AUTO_SYM_INT/ws" "$AUTO_SYM_INT/target"
ln -s "$AUTO_SYM_INT/target" "$AUTO_SYM_INT/ws/link-out"
SANDBOX_AUTO_SYMLINKS_DEPTH=1 \
SANDBOX_AUTO_SYMLINKS_MODE=rw \
run_captured_launcher "$AUTO_SYM_INT/run" "$AUTO_SYM_INT/ws"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-v><$AUTO_SYM_INT/target:$AUTO_SYM_INT/target:rw>"* ]] &&
  ok "auto integration: rw symlink target reaches docker" ||
  bad "auto integration: rw symlink target reaches docker ($CAPTURED_JOINED)"

# The CLI flag sets the same target mode without an env var or config file.
SANDBOX_AUTO_SYMLINKS_DEPTH=1 \
run_captured_launcher "$AUTO_SYM_INT/run-cli" --auto-symlinks-mode rw "$AUTO_SYM_INT/ws"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-v><$AUTO_SYM_INT/target:$AUTO_SYM_INT/target:rw>"* ]] &&
  ok "auto integration: --auto-symlinks-mode rw reaches docker" ||
  bad "auto integration: --auto-symlinks-mode rw reaches docker ($CAPTURED_JOINED)"

SANDBOX_AUTO_SYMLINKS_DEPTH=1 \
run_captured_launcher "$AUTO_SYM_INT/run-no-cli" --no-auto-symlinks "$AUTO_SYM_INT/ws"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" != *"<-v><$AUTO_SYM_INT/target:$AUTO_SYM_INT/target"* ]] &&
  ok "auto integration: --no-auto-symlinks skips symlink mounts" ||
  bad "auto integration: --no-auto-symlinks ($CAPTURED_JOINED)"

# Cache passthrough reaches docker compose run when enabled.
CACHE_INT="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CACHE_INT")
mkdir -p "$CACHE_INT/home/.npm" "$CACHE_INT/home/.cache/pip" "$CACHE_INT/home/.cache" "$CACHE_INT/ws"
SANDBOX_LANGUAGE_CACHES_ENABLED=true \
SANDBOX_XDG_CACHE_ENABLED=true \
run_captured_launcher "$CACHE_INT" "$CACHE_INT/ws"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-v><$CACHE_INT/home/.npm:/home/tester/.npm:rw>"* ]] &&
  ok "lang cache integration: npm cache reaches docker" ||
  bad "lang cache integration: npm cache reaches docker ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<-v><$CACHE_INT/home/.cache:/home/tester/.cache:rw>"* ]] &&
  ok "xdg cache integration: ~/.cache reaches docker" ||
  bad "xdg cache integration: ~/.cache reaches docker ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<-v><$CACHE_INT/home/.cache/pip:/home/tester/.cache/pip:rw>"* ]] &&
  ok "lang cache integration: pip cache reaches docker" ||
  bad "lang cache integration: pip cache reaches docker ($CAPTURED_JOINED)"

CACHE_CLI="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CACHE_CLI")
mkdir -p "$CACHE_CLI/home/.npm" "$CACHE_CLI/home/.cache" "$CACHE_CLI/ws"
run_captured_launcher "$CACHE_CLI" --no-language-caches --xdg-cache "$CACHE_CLI/ws"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" != *"<-v><$CACHE_CLI/home/.npm:/home/tester/.npm:rw>"* &&
   "$CAPTURED_JOINED" == *"<-v><$CACHE_CLI/home/.cache:/home/tester/.cache:rw>"* ]] &&
  ok "cache integration: --no-language-caches + --xdg-cache flags" ||
  bad "cache integration: CLI cache flags ($CAPTURED_JOINED)"

CACHE_NO_XDG="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CACHE_NO_XDG")
mkdir -p "$CACHE_NO_XDG/home/.cache" "$CACHE_NO_XDG/ws"
SANDBOX_XDG_CACHE_ENABLED=true \
run_captured_launcher "$CACHE_NO_XDG" --no-xdg-cache "$CACHE_NO_XDG/ws"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" != *"<-v><$CACHE_NO_XDG/home/.cache:/home/tester/.cache:rw>"* ]] &&
  ok "cache integration: --no-xdg-cache overrides env" ||
  bad "cache integration: --no-xdg-cache ($CAPTURED_JOINED)"

NO_MOUNTS_INT="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$NO_MOUNTS_INT")
mkdir -p "$NO_MOUNTS_INT/home/extra" "$NO_MOUNTS_INT/ws"
run_captured_launcher "$NO_MOUNTS_INT" --no-mounts --mount "$NO_MOUNTS_INT/home/extra:rw" "$NO_MOUNTS_INT/ws"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" != *"$NO_MOUNTS_INT/home/extra"* ]] &&
  ok "mount integration: --no-mounts disables --mount too" ||
  bad "mount integration: --no-mounts ($CAPTURED_JOINED)"

# Android passthrough reaches docker compose run, including the SDK env vars.
ANDROID_INT="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$ANDROID_INT")
mkdir -p "$ANDROID_INT/home/Android/Sdk" "$ANDROID_INT/home/.android" "$ANDROID_INT/ws"
unset ANDROID_HOME ANDROID_SDK_ROOT
SANDBOX_LANGUAGE_CACHES_ENABLED=false \
  run_captured_launcher "$ANDROID_INT" "$ANDROID_INT/ws"
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><ANDROID_HOME=$ANDROID_INT/home/Android/Sdk><-e><ANDROID_SDK_ROOT=$ANDROID_INT/home/Android/Sdk>"* ]] &&
  ok "android integration: SDK env reaches docker" ||
  bad "android integration: SDK env reaches docker ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<-v><$ANDROID_INT/home/Android/Sdk:$ANDROID_INT/home/Android/Sdk:rw>"* &&
   "$CAPTURED_JOINED" == *"<-v><$ANDROID_INT/home/.android:/home/tester/.android:rw>"* ]] &&
  ok "android integration: SDK and ~/.android mounts reach docker" ||
  bad "android integration: Android mounts reach docker ($CAPTURED_JOINED)"

# --- Browser (Playwright MCP) integration tests ---
CAPTURE_DIR_BROWSER_CLI="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_BROWSER_CLI")
run_captured_launcher "$CAPTURE_DIR_BROWSER_CLI" --browser --browser-url http://localhost:9123/mcp "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><PLAYWRIGHT_MCP_URL=http://localhost:9123/mcp>"* &&
   "$CAPTURED_JOINED" == *":/etc/ai-sandbox/mcp-config.json:ro>"* ]] &&
  ok "browser: --browser/--browser-url enable the MCP config" ||
  bad "browser: --browser/--browser-url ($CAPTURED_JOINED)"

CAPTURE_DIR_BROWSER_NO_CLI="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_BROWSER_NO_CLI")
SANDBOX_BROWSER_ENABLED=true \
run_captured_launcher "$CAPTURE_DIR_BROWSER_NO_CLI" --no-browser "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" != *"<PLAYWRIGHT_MCP_URL="* &&
   "$CAPTURED_JOINED" != *":/etc/ai-sandbox/mcp-config.json:ro>"* ]] &&
  ok "browser: --no-browser overrides SANDBOX_BROWSER_ENABLED" ||
  bad "browser: --no-browser override ($CAPTURED_JOINED)"

CAPTURE_DIR_BROWSER="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_BROWSER")
SANDBOX_BROWSER_ENABLED=true \
SANDBOX_BROWSER_MCP_URL='http://127.0.0.1:8931/mcp' \
run_captured_launcher "$CAPTURE_DIR_BROWSER" "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><PLAYWRIGHT_MCP_URL=http://127.0.0.1:8931/mcp>"* ]] &&
  ok "browser: PLAYWRIGHT_MCP_URL reaches Docker" ||
  bad "browser: PLAYWRIGHT_MCP_URL reaches Docker ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *":/etc/ai-sandbox/mcp-config.json:ro>"* ]] &&
  ok "browser: mcp-config mounted read-only" ||
  bad "browser: mcp-config mounted read-only ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" == *"<--mcp-config></etc/ai-sandbox/mcp-config.json>"* ]] &&
  ok "browser: Claude gets --mcp-config" ||
  bad "browser: Claude gets --mcp-config ($CAPTURED_JOINED)"

CAPTURE_DIR_BROWSER_CODEX="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_BROWSER_CODEX")
SANDBOX_BROWSER_ENABLED=true \
run_captured_launcher "$CAPTURE_DIR_BROWSER_CODEX" --tool codex "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><PLAYWRIGHT_MCP_URL=http://localhost:8931/mcp>"* ]] &&
  ok "browser: PLAYWRIGHT_MCP_URL passed for codex too" ||
  bad "browser: PLAYWRIGHT_MCP_URL passed for codex too ($CAPTURED_JOINED)"
[[ "$CAPTURED_JOINED" != *"<--mcp-config>"* ]] &&
  ok "browser: no --mcp-config for non-Claude tools" ||
  bad "browser: no --mcp-config for non-Claude tools ($CAPTURED_JOINED)"

CAPTURE_DIR_BROWSER_URL="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_BROWSER_URL")
SANDBOX_BROWSER_ENABLED=true \
SANDBOX_BROWSER_MCP_URL='http://127.0.0.1:9999/mcp' \
run_captured_launcher "$CAPTURE_DIR_BROWSER_URL" "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<-e><PLAYWRIGHT_MCP_URL=http://127.0.0.1:9999/mcp>"* ]] &&
  ok "browser: custom mcp_url honored" ||
  bad "browser: custom mcp_url honored ($CAPTURED_JOINED)"

CAPTURE_DIR_NOBROWSER="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_NOBROWSER")
run_captured_launcher "$CAPTURE_DIR_NOBROWSER" "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" != *"<PLAYWRIGHT_MCP_URL"* && "$CAPTURED_JOINED" != *"<mcp-config>"* ]] &&
  ok "browser: disabled by default, no injection" ||
  bad "browser: disabled by default, no injection ($CAPTURED_JOINED)"

# --- Conflicting config warning tests ---
# Runs the launcher as a subprocess and captures stderr to check for the warning.
run_launcher_stderr() {
    local capture_dir="$1"
    shift
    mkdir -p "$capture_dir/bin" "$capture_dir/home"
    printf '#!/bin/sh\nexit 0\n' > "$capture_dir/bin/docker"
    chmod +x "$capture_dir/bin/docker"
    HOME="$capture_dir/home" \
    XDG_CONFIG_HOME="$capture_dir/home/.config" \
    SANDBOX_RUNTIME=docker \
    SANDBOX_UID=1234 \
    SANDBOX_GID=1234 \
    SANDBOX_USERNAME=tester \
    SANDBOX_HOME=/home/tester \
    SANDBOX_CLEANUP=false \
    CLAUDE_VERSION=integration-test \
    AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" \
    PATH="$capture_dir/bin:$PATH" \
      bash "$LAUNCHER" "$@" 2>&1 >/dev/null
}

WARN_DIR_1="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$WARN_DIR_1")
output=$(run_launcher_stderr "$WARN_DIR_1" --allow-local-git "$SCRIPT_DIR/../..")
if [[ "$output" == *"git.allow_local_operations is enabled"* && "$output" == *"git.policy.allow/block rules will be ignored"* ]]; then
    bad "warn: no policy set, no warning expected (got warning)"
else
    ok "warn: no policy set, no warning"
fi

WARN_DIR_2="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$WARN_DIR_2")
output=$(SANDBOX_GIT_POLICY_BLOCK="^stash pop" run_launcher_stderr "$WARN_DIR_2" --allow-local-git "$SCRIPT_DIR/../..")
if [[ "$output" == *"git.allow_local_operations is enabled; git.policy.allow/block rules will be ignored."* ]]; then
    ok "warn: override + policy.block emits warning"
else
    bad "warn: override + policy.block emits warning (got '$output')"
fi

WARN_DIR_3="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$WARN_DIR_3")
output=$(SANDBOX_GIT_POLICY_ALLOW="^reset" run_launcher_stderr "$WARN_DIR_3" --allow-local-git "$SCRIPT_DIR/../..")
if [[ "$output" == *"git.allow_local_operations is enabled; git.policy.allow/block rules will be ignored."* ]]; then
    ok "warn: override + policy.allow emits warning"
else
    bad "warn: override + policy.allow emits warning (got '$output')"
fi

WARN_DIR_4="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$WARN_DIR_4")
output=$(SANDBOX_GIT_POLICY_BLOCK="^stash pop" run_launcher_stderr "$WARN_DIR_4" "$SCRIPT_DIR/../..")
if [[ "$output" == *"git.allow_local_operations is enabled"* ]]; then
    bad "warn: no override, no warning expected (got warning)"
else
    ok "warn: no override, no warning"
fi

# Browser hint: when the browser MCP endpoint is not reachable, the launcher
# tells the user how to start the systemd unit.
HINT_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$HINT_DIR")
hint_out=$(SANDBOX_BROWSER_ENABLED=true SANDBOX_BROWSER_MCP_URL='http://127.0.0.1:59999/mcp' run_launcher_stderr "$HINT_DIR" "$SCRIPT_DIR/../..")
if [[ "$hint_out" == *"systemctl --user enable --now ai-sandbox-playwright"* ]]; then
    ok "browser: unreachable endpoint emits systemd start hint"
else
    bad "browser: unreachable endpoint emits systemd start hint (got '$hint_out')"
fi

# --- Entrypoint symlink auto-detection ---
# asb-claude / asb-codex / asb-opencode select the tool from the invoked name;
# asb and ai-sandbox use normal precedence. An explicit --tool still wins.
run_entrypoint() {
    local name="$1"; shift
    local edir; edir="$(mktemp -d)"
    PROFILE_TMP_DIRS+=("$edir")
    mkdir -p "$edir/bin" "$edir/home"
    printf '#!/bin/sh\nif [ "$1" = "info" ]; then exit 0; fi\nprintf "%%s\\0" "$@" > "$DOCKER_CAPTURE"\n' > "$edir/bin/docker"
    chmod +x "$edir/bin/docker"
    ln -s "$LAUNCHER" "$edir/$name"
    DOCKER_CAPTURE="$edir/docker.args" \
    HOME="$edir/home" \
    XDG_CONFIG_HOME="$edir/home/.config" \
    SANDBOX_RUNTIME=docker \
    SANDBOX_UID=1234 SANDBOX_GID=1234 SANDBOX_USERNAME=tester SANDBOX_HOME=/home/tester \
    SANDBOX_CLEANUP=false \
    CLAUDE_VERSION=entry-test CODEX_VERSION=entry-test OPENCODE_VERSION=entry-test \
    SANDBOX_PROXY_ENV_PASSTHROUGH=false \
    AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox" \
    PATH="$edir/bin:$edir:$PATH" \
      bash "$edir/$name" "$@"
    mapfile -d '' -t CAPTURED_DOCKER_ARGS < "$edir/docker.args"
}

run_entrypoint asb-codex "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<@openai/codex@entry-test>"* ]] &&
  ok "entrypoint: asb-codex selects codex" ||
  bad "entrypoint: asb-codex selects codex ($CAPTURED_JOINED)"

run_entrypoint asb-opencode "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<@opencode/cli@entry-test>"* ]] &&
  ok "entrypoint: asb-opencode selects opencode" ||
  bad "entrypoint: asb-opencode selects opencode ($CAPTURED_JOINED)"

run_entrypoint asb-claude "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<@anthropic-ai/claude-code@entry-test>"* ]] &&
  ok "entrypoint: asb-claude selects claude" ||
  bad "entrypoint: asb-claude selects claude ($CAPTURED_JOINED)"

run_entrypoint asb "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<@anthropic-ai/claude-code@entry-test>"* ]] &&
  ok "entrypoint: asb defaults to claude" ||
  bad "entrypoint: asb defaults to claude ($CAPTURED_JOINED)"

run_entrypoint asb-claude --tool codex "$SCRIPT_DIR/../.."
CAPTURED_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$CAPTURED_JOINED" == *"<@openai/codex@entry-test>"* ]] &&
  ok "entrypoint: explicit --tool beats asb-claude" ||
  bad "entrypoint: explicit --tool beats asb-claude ($CAPTURED_JOINED)"

assert_rejected_before_docker() {
    local name="$1" expected_error="$2"
    shift 2
    local reject_dir
    reject_dir="$(mktemp -d)"
    PROFILE_TMP_DIRS+=("$reject_dir")
    mkdir -p "$reject_dir/bin" "$reject_dir/home"
    printf '#!/bin/sh\n: > "$DOCKER_CAPTURE"\n' > "$reject_dir/bin/docker"
    chmod +x "$reject_dir/bin/docker"
    local output code
    output=$(DOCKER_CAPTURE="$reject_dir/called" HOME="$reject_dir/home" \
      PATH="$reject_dir/bin:$PATH" bash "$LAUNCHER" "$@" 2>&1) && code=0 || code=$?
    if [[ $code -ne 0 && "$output" == *"$expected_error"* && ! -e "$reject_dir/called" ]]; then
      ok "$name"
    else
      bad "$name (code=$code, output='$output', docker_called=$([[ -e "$reject_dir/called" ]] && echo yes || echo no))"
    fi
}

assert_rejected_before_docker "integration: unknown tool rejected" "supported tools: claude, codex, opencode" --tool unknown
assert_rejected_before_docker "integration: missing tool rejected" "--tool requires" --tool
assert_rejected_before_docker "integration: unknown option rejected" "unsupported option" --bad
assert_rejected_before_docker "integration: multiple workspaces rejected" "at most one workspace" one two
assert_rejected_before_docker "integration: missing workspace rejected" "workspace does not exist" /definitely/not/a/workspace

# --- Startup progress (spinner + cache warm-up) tests ---

# progress_* and warn_msg must stay defined outside the main guard so tests can
# source the launcher and call them directly (same contract as resolve()).
if declare -F progress_start >/dev/null && \
   declare -F progress_stop >/dev/null && \
   declare -F warn_msg >/dev/null; then
    ok "progress: functions exist outside main guard"
else
    bad "progress: functions exist outside main guard"
fi

PROGRESS_CAP="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$PROGRESS_CAP")

SANDBOX_PROGRESS=false
out=$(progress_start "Preparing sandbox" 2>&1)
assert_eq "progress: disabled start prints nothing" "" "$out"
out=$(progress_stop 2>&1)
assert_eq "progress: disabled stop prints nothing" "" "$out"
assert_eq "progress: disabled start is not active" "" "${PROGRESS_ACTIVE:-}"

SANDBOX_PROGRESS=true
out=$(progress_start "Preparing sandbox" 2>&1)
assert_eq "progress: non-TTY start prints static line" "ai-sandbox: Preparing sandbox..." "$out"
assert_eq "progress: non-TTY start is not active" "" "${PROGRESS_ACTIVE:-}"
if [[ "$out" != *$'\033'* ]]; then
    ok "progress: non-TTY output has no ANSI escapes"
else
    bad "progress: non-TTY output has no ANSI escapes ($out)"
fi
out=$(progress_stop 2>&1)
assert_eq "progress: non-TTY stop prints nothing" "" "$out"

out=$(progress_stop 2>&1)
assert_eq "progress: stop without start is silent" "" "$out"

SANDBOX_PROGRESS=false
out=$(warn_msg "something is off" 2>&1)
assert_eq "warn: prints even when progress disabled" "ai-sandbox: warning: something is off" "$out"
SANDBOX_PROGRESS=true
out=$(warn_msg "something is off" 2>&1)
assert_eq "warn: non-TTY passthrough with prefix" "ai-sandbox: warning: something is off" "$out"
out=$(launcher_error "something broke" 2>&1)
assert_eq "error: prefix" "ai-sandbox: error: something broke" "$out"
unset SANDBOX_PROGRESS

# Step counters: the phase line names its position and the planned total.
PROGRESS_STEP=0
PROGRESS_TOTAL=4
progress_next "Checking tool and version" >"$PROGRESS_CAP/step1" 2>&1
assert_eq "progress: first step shows counter" \
    "ai-sandbox: [1/4] Checking tool and version..." \
    "$(cat "$PROGRESS_CAP/step1")"
progress_next "Preparing host mounts" >"$PROGRESS_CAP/step2" 2>&1
assert_eq "progress: next step advances counter" \
    "ai-sandbox: [2/4] Preparing host mounts..." \
    "$(cat "$PROGRESS_CAP/step2")"
PROGRESS_STEP=""
PROGRESS_TOTAL=""
assert_eq "progress: total docker/browser/enabled" "5" "$(progress_total_steps docker true true)"
assert_eq "progress: total docker/no-browser/enabled" "4" "$(progress_total_steps docker false true)"
assert_eq "progress: total bwrap/browser/enabled" "4" "$(progress_total_steps bwrap true true)"
assert_eq "progress: total bwrap/no-browser/disabled" "3" "$(progress_total_steps bwrap false false)"

# TTY branch: the spinner redraws one line, hides the cursor at start and
# restores it at stop. Verified through a real pty via script(1) when present.
if command -v script >/dev/null 2>&1; then
    cat > "$PROGRESS_CAP/pty.sh" <<EOF
source "$LAUNCHER"
SANDBOX_PROGRESS=true
PROGRESS_STEP=1
PROGRESS_TOTAL=4
progress_start "Checking tool and version"
sleep 0.4
progress_stop
printf 'DONE\n'
EOF
    if script -qec true /dev/null >/dev/null 2>&1; then
        pty_out=$(script -qec "bash $PROGRESS_CAP/pty.sh" /dev/null 2>&1)
    else
        pty_out=$(script -q /dev/null bash "$PROGRESS_CAP/pty.sh" 2>&1)
    fi
    [[ "$pty_out" == *$'\033[?25l'* ]] &&
        ok "progress: TTY hides cursor at start" ||
        bad "progress: TTY hides cursor at start"
    [[ "$pty_out" == *"[1/4] Checking tool and version"* ]] &&
        ok "progress: TTY shows phase message and counter" ||
        bad "progress: TTY shows phase message and counter"
    [[ "$pty_out" == *$'\033[K'* ]] &&
        ok "progress: TTY clears line at stop" ||
        bad "progress: TTY clears line at stop"
    [[ "$pty_out" == *$'\033[?25h'* ]] &&
        ok "progress: TTY restores cursor at stop" ||
        bad "progress: TTY restores cursor at stop"
    [[ "$pty_out" == *DONE* ]] &&
        ok "progress: TTY snippet completes cleanly" ||
        bad "progress: TTY snippet completes cleanly"

    # Regression: consecutive progress_start calls (phase transitions) must
    # restart the spinner, never stack a second one that survives progress_stop.
    cat > "$PROGRESS_CAP/pty2.sh" <<EOF
source "$LAUNCHER"
SANDBOX_PROGRESS=true
progress_start "Phase one"
pid1="\$PROGRESS_PID"
sleep 0.2
progress_start "Phase two"
pid2="\$PROGRESS_PID"
if [ "\$pid1" = "\$pid2" ]; then echo "PID-REUSED"; fi
if kill -0 "\$pid1" 2>/dev/null; then echo "STALE-FIRST"; else echo "FIRST-STOPPED"; fi
sleep 0.2
progress_stop
if kill -0 "\$pid2" 2>/dev/null; then echo "STALE-SECOND"; else echo "SECOND-STOPPED"; fi
printf 'DONE2\n'
EOF
    if script -qec true /dev/null >/dev/null 2>&1; then
        pty2_out=$(script -qec "bash $PROGRESS_CAP/pty2.sh" /dev/null 2>&1)
    else
        pty2_out=$(script -q /dev/null bash "$PROGRESS_CAP/pty2.sh" 2>&1)
    fi
    [[ "$pty2_out" != *PID-REUSED* ]] &&
        ok "progress: TTY restart spawns a new spinner process" ||
        bad "progress: TTY restart spawns a new spinner process"
    [[ "$pty2_out" == *FIRST-STOPPED* ]] &&
        ok "progress: TTY restart stops the previous spinner" ||
        bad "progress: TTY restart stops the previous spinner"
    [[ "$pty2_out" == *SECOND-STOPPED* ]] &&
        ok "progress: TTY stop kills the active spinner" ||
        bad "progress: TTY stop kills the active spinner"
    [[ "$pty2_out" != *STALE* && "$pty2_out" == *DONE2* ]] &&
        ok "progress: TTY no stale spinner survives" ||
        bad "progress: TTY no stale spinner survives"
else
    echo "SKIP: script(1) not available; skipping TTY spinner tests"
fi

# --- Cache warm-up integration ---
# With progress enabled (the default) the launcher performs one non-interactive
# warm-up invocation (npx <pkg> --version) before the interactive run so the
# tool download reports its activity before the interactive TUI starts.

CAPTURE_DIR_WARM="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_WARM")
run_captured_launcher "$CAPTURE_DIR_WARM" --tool codex "$SCRIPT_DIR/../.."
assert_eq "warm-up: two docker invocations by default" "2" "$(cat "$CAPTURE_DIR_WARM/docker.args.count")"
mapfile -d '' -t WARMUP_ARGS < "$CAPTURE_DIR_WARM/docker.args.1"
WARMUP_JOINED="$(printf '<%s>' "${WARMUP_ARGS[@]}")"
INTERACTIVE_JOINED="$(printf '<%s>' "${CAPTURED_DOCKER_ARGS[@]}")"
[[ "$WARMUP_JOINED" == *"<run>"* && "$WARMUP_JOINED" == *"<-T>"* ]] &&
    ok "warm-up: run with -T (no TTY allocation)" ||
    bad "warm-up: run with -T (no TTY allocation) ($WARMUP_JOINED)"
[[ "$WARMUP_JOINED" == *"<npx><--yes><@openai/codex@integration-test><--version>"* ]] &&
    ok "warm-up: fetches package with --version" ||
    bad "warm-up: fetches package with --version ($WARMUP_JOINED)"
[[ "$WARMUP_JOINED" == *"<-e><HOME=/home/tester>"* ]] &&
    ok "warm-up: HOME points at persistent home volume" ||
    bad "warm-up: HOME points at persistent home volume ($WARMUP_JOINED)"
[[ "$WARMUP_JOINED" == *"<-p><ai-sandbox-1234>"* ]] &&
    ok "warm-up: same compose project namespace" ||
    bad "warm-up: same compose project namespace ($WARMUP_JOINED)"
[[ "$WARMUP_JOINED" == *"<-f>"*"/share/ai-sandbox/docker-compose.yml>"* ]] &&
    ok "warm-up: same compose file" ||
    bad "warm-up: same compose file ($WARMUP_JOINED)"
[[ "$INTERACTIVE_JOINED" != *"<--version>"* ]] &&
    ok "warm-up: interactive run unaffected" ||
    bad "warm-up: interactive run unaffected ($INTERACTIVE_JOINED)"
[[ "$INTERACTIVE_JOINED" == *"<--dangerously-bypass-approvals-and-sandbox>"* ]] &&
    ok "warm-up: interactive args preserved" ||
    bad "warm-up: interactive args preserved ($INTERACTIVE_JOINED)"
[[ "$WARMUP_JOINED" == *"<--remove-orphans>"* ]] &&
    ok "orphans: warm-up run reclaims stopped one-off containers" ||
    bad "orphans: warm-up run missing --remove-orphans ($WARMUP_JOINED)"
[[ "$INTERACTIVE_JOINED" == *"<--remove-orphans>"* ]] &&
    ok "orphans: interactive run reclaims stopped one-off containers" ||
    bad "orphans: interactive run missing --remove-orphans ($INTERACTIVE_JOINED)"

# Warm-up diagnostics must reach the user, and a failing warm-up must not
# abort the launcher.
CAPTURE_DIR_WARMFAIL="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_WARMFAIL")
mkdir -p "$CAPTURE_DIR_WARMFAIL/bin"
cat > "$CAPTURE_DIR_WARMFAIL/bin/docker" <<'EOF'
#!/bin/sh
if [ "$1" = "info" ]; then exit 0; fi
n=$(($(cat "$DOCKER_CAPTURE.count" 2>/dev/null || echo 0) + 1))
printf '%s\0' "$@" > "$DOCKER_CAPTURE.$n"
echo "$n" > "$DOCKER_CAPTURE.count"
cp "$DOCKER_CAPTURE.$n" "$DOCKER_CAPTURE"
warmup=0
for a in "$@"; do
    if [ "$a" = "--version" ]; then warmup=1; fi
done
if [ "$warmup" = "1" ]; then
    echo "WARMUP_STDERR_MARKER" >&2
    echo "WARMUP_STDOUT_MARKER"
    exit 1
fi
exit 0
EOF
chmod +x "$CAPTURE_DIR_WARMFAIL/bin/docker"
warmfail_code=0
run_captured_launcher "$CAPTURE_DIR_WARMFAIL" --tool codex "$SCRIPT_DIR/../.." || warmfail_code=$?
assert_eq "warm-up: failure does not abort launcher" "0" "$warmfail_code"
assert_eq "warm-up: interactive still invoked after failure" "2" "$(cat "$CAPTURE_DIR_WARMFAIL/docker.args.count")"
if grep -q "WARMUP_STDERR_MARKER" "$CAPTURE_DIR_WARMFAIL/launcher.stderr"; then
    ok "warm-up: stderr diagnostics are visible"
else
    bad "warm-up: stderr diagnostics are visible"
fi
if grep -q "@openai/codex@integration-test" "$CAPTURE_DIR_WARMFAIL/launcher.stderr"; then
    ok "warm-up: selected package is visible"
else
    bad "warm-up: selected package is visible"
fi
if grep -q "could not prepare .* (exit 1)" "$CAPTURE_DIR_WARMFAIL/launcher.stderr"; then
    ok "warm-up: failure and retry are explained"
else
    bad "warm-up: failure and retry are explained"
fi
if grep -q "interactive launch will retry" "$CAPTURE_DIR_WARMFAIL/launcher.stderr"; then
    ok "warm-up: failure says the interactive launch retries"
else
    bad "warm-up: failure says the interactive launch retries"
fi
[[ "$WARMUP_JOINED" == *"<-e><NPM_CONFIG_LOGLEVEL=info>"* ]] &&
    ok "warm-up: npm reports fetch activity" ||
    bad "warm-up: npm reports fetch activity ($WARMUP_JOINED)"

# The warm-up runs behind a short, single-line status header so a slow first
# download stays visually "alive" (the spinner shows elapsed seconds), while
# its noisy Docker/npm diagnostics are captured and shown only on failure.
CAPTURE_DIR_WARM_QUIET="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_WARM_QUIET")
mkdir -p "$CAPTURE_DIR_WARM_QUIET/bin"
cat > "$CAPTURE_DIR_WARM_QUIET/bin/docker" <<'EOF'
#!/bin/sh
if [ "$1" = "info" ]; then exit 0; fi
n=$(($(cat "$DOCKER_CAPTURE.count" 2>/dev/null || echo 0) + 1))
printf '%s\0' "$@" > "$DOCKER_CAPTURE.$n"
echo "$n" > "$DOCKER_CAPTURE.count"
cp "$DOCKER_CAPTURE.$n" "$DOCKER_CAPTURE"
warmup=0
for a in "$@"; do
    if [ "$a" = "--version" ]; then warmup=1; fi
done
if [ "$warmup" = "1" ]; then
    echo "WARMUP_QUIET_STDERR_MARKER" >&2
    echo "WARMUP_QUIET_STDOUT_MARKER"
fi
exit 0
EOF
chmod +x "$CAPTURE_DIR_WARM_QUIET/bin/docker"
run_captured_launcher "$CAPTURE_DIR_WARM_QUIET" --tool codex "$SCRIPT_DIR/../.." || true
if grep -q "WARMUP_QUIET_" "$CAPTURE_DIR_WARM_QUIET/launcher.stderr" || \
   grep -q "WARMUP_QUIET_" "$CAPTURE_DIR_WARM_QUIET/launcher.stdout"; then
    bad "warm-up: success output leaked to the terminal"
else
    ok "warm-up: success output is captured quietly"
fi
if grep -qF "[4/4] Preparing Codex CLI (first launch may download it)" "$CAPTURE_DIR_WARM_QUIET/launcher.stderr"; then
    ok "warm-up: short step header is visible"
else
    bad "warm-up: step header missing or too long"
fi

# A SIGINT during the warm-up (docker compose reports exit code 130) must
# abort the launcher, not fall through to the interactive session.
CAPTURE_DIR_WARMSIG="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_WARMSIG")
mkdir -p "$CAPTURE_DIR_WARMSIG/bin"
cat > "$CAPTURE_DIR_WARMSIG/bin/docker" <<'EOF'
#!/bin/sh
if [ "$1" = "info" ]; then exit 0; fi
n=$(($(cat "$DOCKER_CAPTURE.count" 2>/dev/null || echo 0) + 1))
printf '%s\0' "$@" > "$DOCKER_CAPTURE.$n"
echo "$n" > "$DOCKER_CAPTURE.count"
cp "$DOCKER_CAPTURE.$n" "$DOCKER_CAPTURE"
warmup=0
for a in "$@"; do
    if [ "$a" = "--version" ]; then warmup=1; fi
done
if [ "$warmup" = "1" ]; then exit 130; fi
exit 0
EOF
chmod +x "$CAPTURE_DIR_WARMSIG/bin/docker"
warmsig_code=0
run_captured_launcher "$CAPTURE_DIR_WARMSIG" --tool codex "$SCRIPT_DIR/../.." || warmsig_code=$?
assert_eq "warm-up: SIGINT aborts launcher" "130" "$warmsig_code"
assert_eq "warm-up: SIGINT skips interactive run" "1" "$(cat "$CAPTURE_DIR_WARMSIG/docker.args.count")"

# With progress disabled the launcher behaves exactly as before: no warm-up
# invocation, no progress lines.
CAPTURE_DIR_NOWARM="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_NOWARM")
SANDBOX_PROGRESS=false run_captured_launcher "$CAPTURE_DIR_NOWARM" "$SCRIPT_DIR/../.."
assert_eq "progress: disabled skips warm-up" "1" "$(cat "$CAPTURE_DIR_NOWARM/docker.args.count")"

# Runtime dispatch: bwrap must not invoke docker.
CAPTURE_DIR_BWRAP_DISPATCH="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_BWRAP_DISPATCH")
# Stub bwrap and the selected tool so the dispatch test never runs a real
# sandbox or the host agent.
mkdir -p "$CAPTURE_DIR_BWRAP_DISPATCH/bin"
printf '#!/bin/sh\nexit 0\n' > "$CAPTURE_DIR_BWRAP_DISPATCH/bin/bwrap"
printf '#!/bin/sh\nexit 0\n' > "$CAPTURE_DIR_BWRAP_DISPATCH/bin/claude"
chmod +x "$CAPTURE_DIR_BWRAP_DISPATCH/bin/bwrap" "$CAPTURE_DIR_BWRAP_DISPATCH/bin/claude"
run_captured_launcher "$CAPTURE_DIR_BWRAP_DISPATCH" --runtime bwrap "$SCRIPT_DIR/../.." || true
[[ ! -e "$CAPTURE_DIR_BWRAP_DISPATCH/docker.args" ]] &&
  ok "dispatch: bwrap runtime does not call docker" ||
  bad "dispatch: bwrap runtime does not call docker"
bwrap_err="$(cat "$CAPTURE_DIR_BWRAP_DISPATCH/launcher.stderr" 2>/dev/null)"
[[ "$bwrap_err" == *"ai-sandbox: Launching Claude Code"* && \
   "$bwrap_err" == *"Sandbox:   bwrap (host binary, private home layer)"* && \
   "$bwrap_err" == *"Workspace: $(cd "$SCRIPT_DIR/../.." && pwd)"* ]] &&
  ok "dispatch: bwrap launch block explains the host binary and workspace" ||
  bad "dispatch: bwrap launch block (got '$bwrap_err')"

# bwrap detection: a stub bwrap that succeeds is available; a missing bwrap is not.
DETECT_DIR="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$DETECT_DIR")
mkdir -p "$DETECT_DIR/bin"
printf '#!/bin/sh\nexit 0\n' > "$DETECT_DIR/bin/bwrap"
chmod +x "$DETECT_DIR/bin/bwrap"
OLD_PATH="$PATH"
PATH="$DETECT_DIR/bin:$PATH"
if bwrap_available; then ok "bwrap: available when bwrap probe succeeds"; else bad "bwrap: available when bwrap probe succeeds"; fi

PATH="$DETECT_DIR/empty"
mkdir -p "$PATH"
detect_out="$(bwrap_available 2>&1)" && detect_code=0 || detect_code=$?
[[ $detect_code -ne 0 && "$detect_out" == *"bwrap"* ]] &&
  ok "bwrap: missing bwrap is reported with a message" ||
  bad "bwrap: missing bwrap is reported with a message (code=$detect_code, out='$detect_out')"
PATH="$OLD_PATH"

# bwrap mount translation: -v HOST:CONT[:FLAGS] -> --ro-bind/--bind.
SANDBOX_HOME="/home/tester"
BWRAP_HOME="/host/tester"
bwrap_translate_mounts -v "/host/tester/.claude:/home/tester/.claude:rw" -v "/etc/localtime:/etc/localtime:ro" -v "/opt/x:/opt/x"
JOINED="$(printf '<%s>' "${BWRAP_MOUNT_ARGS[@]}")"
assert_eq "bwrap mounts: rewritten cont path" "<--bind></host/tester/.claude></host/tester/.claude>" \
  "$(printf '<%s>' "${BWRAP_MOUNT_ARGS[0]}" "${BWRAP_MOUNT_ARGS[1]}" "${BWRAP_MOUNT_ARGS[2]}")"
[[ "$JOINED" == *"<--ro-bind></etc/localtime></etc/localtime>"* ]] &&
  ok "bwrap mounts: ro flag maps to --ro-bind" || bad "bwrap mounts: ro flag ($JOINED)"
[[ "$JOINED" == *"<--bind></opt/x></opt/x>"* ]] &&
  ok "bwrap mounts: default (no flag) is read-write" || bad "bwrap mounts: default rw ($JOINED)"
assert_eq "bwrap rewrite: exact home" "/host/tester" "$(bwrap_rewrite_cont_path /home/tester)"
assert_eq "bwrap rewrite: under home" "/host/tester/.codex" "$(bwrap_rewrite_cont_path /home/tester/.codex)"
assert_eq "bwrap rewrite: unrelated path" "/etc/hosts" "$(bwrap_rewrite_cont_path /etc/hosts)"

# A CLI --mount spec renders to a bwrap bind like a config entry.
CLI_MOUNTS=('/host/tester/.cache/opencode:rw')
SANDBOX_EXTRA_MOUNTS_ENABLED=true
EXTRA_MOUNT_VOLUME_ARGS=()
configure_cli_mounts
bwrap_translate_mounts "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
JOINED="$(printf '<%s>' "${BWRAP_MOUNT_ARGS[@]}")"
[[ "$JOINED" == *"<--bind></host/tester/.cache/opencode></host/tester/.cache/opencode>"* ]] &&
  ok "cli mount: --mount renders an rw bwrap bind" ||
  bad "cli mount: --mount renders an rw bwrap bind ($JOINED)"
unset CLI_MOUNTS
unset SANDBOX_HOME BWRAP_HOME

# bwrap env translation: -e K=V -> --setenv K V, preserving '=' in values.
if declare -F bwrap_translate_env >/dev/null; then
  bwrap_translate_env -e "ANTHROPIC_API_KEY=sk-a=b" -e "TZ=Pacific/Auckland"
  assert_eq "bwrap env: count" "6" "${#BWRAP_TRANSLATED_ENV[@]}"
  assert_eq "bwrap env: key" "--setenv" "${BWRAP_TRANSLATED_ENV[0]}"
  assert_eq "bwrap env: value keeps equals" "sk-a=b" "${BWRAP_TRANSLATED_ENV[2]}"
  assert_eq "bwrap env: second value" "Pacific/Auckland" "${BWRAP_TRANSLATED_ENV[5]}"
else
  bad "bwrap env: bwrap_translate_env exists"
fi

# bwrap base view: namespaces, system allowlist, home layer, deny list.
if declare -F bwrap_prepare_base >/dev/null; then
  BASE_DIR="$(mktemp -d)"
  PROFILE_TMP_DIRS+=("$BASE_DIR")
  mkdir -p "$BASE_DIR/state" "$BASE_DIR/home"
  OLD_HOME="${HOME:-}"
  OLD_STATE="${XDG_STATE_HOME:-}"
  WORKSPACE_DIR="/ws/proj"
  XDG_STATE_HOME="$BASE_DIR/state"
  HOME="$BASE_DIR/home"
  READ_HOME=false
  SANDBOX_BWRAP_PASSTHROUGH=""
  SANDBOX_BWRAP_DENY=""
  bwrap_prepare_base
  BASE_JOINED="$(printf '<%s>' "${BWRAP_BASE_ARGS[@]}")"
  [[ "$BASE_JOINED" == *"<--unshare-all><--share-net>"* ]] &&
    ok "bwrap base: namespaces unshared with host net" || bad "bwrap base: namespaces ($BASE_JOINED)"
  [[ "$BASE_JOINED" == *"<--die-with-parent>"* ]] &&
    ok "bwrap base: die-with-parent reaps the agent" || bad "bwrap base: die-with-parent ($BASE_JOINED)"
  [[ "$BASE_JOINED" != *"<--new-session>"* ]] &&
    ok "bwrap base: no --new-session (terminal resize/signals reach the agent)" ||
    bad "bwrap base: --new-session detaches the terminal ($BASE_JOINED)"
  [[ "$BASE_JOINED" == *"<--proc></proc>"* && "$BASE_JOINED" == *"<--dev></dev>"* && "$BASE_JOINED" == *"<--tmpfs></tmp>"* ]] &&
    ok "bwrap base: proc/dev/tmp mounted" || bad "bwrap base: runtime dirs ($BASE_JOINED)"
  [[ "$BASE_JOINED" == *"<--bind><$BWRAP_LAYER_DIR><$HOME>"* ]] &&
    ok "bwrap base: home layer bound at real home" || bad "bwrap base: home layer ($BASE_JOINED)"
  [[ "$BWRAP_LAYER_DIR" == "$BASE_DIR/state/ai-sandbox/runtime/bwrap/"*"/home" ]] &&
    ok "bwrap base: layer path is workspace-scoped under XDG state" || bad "bwrap base: layer path ($BWRAP_LAYER_DIR)"
  # A symlinked host /etc/resolv.conf (systemd-resolved) points into /run, so
  # its target must be bound too or DNS fails inside the sandbox. Assert only
  # when the host uses such a symlink; static or missing resolv.conf is a no-op.
  RESOLV_REAL="$(readlink -f /etc/resolv.conf 2>/dev/null)" || RESOLV_REAL=""
  if [[ -n "$RESOLV_REAL" && -f "$RESOLV_REAL" && "$RESOLV_REAL" != "/etc/resolv.conf" ]]; then
    # The directory is bound (not the file) because a file bind over a
    # destination that does not exist yet fails inside the namespace.
    RESOLV_DIR="$(dirname "$RESOLV_REAL")"
    [[ "$BASE_JOINED" == *"<--ro-bind><$RESOLV_DIR><$RESOLV_DIR>"* ]] &&
      ok "bwrap base: symlinked resolv.conf directory is bound" ||
      bad "bwrap base: resolv.conf target not bound ($BASE_JOINED)"
  fi

  READ_HOME=true
  bwrap_prepare_base
  BASE_JOINED="$(printf '<%s>' "${BWRAP_BASE_ARGS[@]}")"
  SESSION_ONE="${BWRAP_SESSION_DIR:-}"
  [[ -n "$SESSION_ONE" && "$SESSION_ONE" == "$(bwrap_sessions_base)/"* ]] &&
    ok "bwrap base: read-home upper is a per-session layer" ||
    bad "bwrap base: read-home session dir ($SESSION_ONE)"
  [[ -n "$SESSION_ONE" && "$SESSION_ONE" == "$(dirname "$BWRAP_LAYER_DIR")/sessions/"* ]] &&
    ok "bwrap base: the session layer is disk-backed under the workspace state dir" ||
    bad "bwrap base: session layer location ($SESSION_ONE)"
  [[ "$BASE_JOINED" == *"<--overlay-src><$HOME><--overlay><$SESSION_ONE/home><$SESSION_ONE/work><$HOME>"* ]] &&
    ok "bwrap base: read-home overlays the real home with the session layer" ||
    bad "bwrap base: read-home overlay ($BASE_JOINED)"
  [[ "$BASE_JOINED" != *"<--overlay-src><$BWRAP_LAYER_DIR>"* ]] &&
    ok "bwrap base: the nested persistent layer is not a second lower" ||
    bad "bwrap base: nested persistent layer used as lower ($BASE_JOINED)"
  [[ "$BASE_JOINED" != *"<--overlay><$BWRAP_LAYER_DIR>"* ]] &&
    ok "bwrap base: the shared layer is not the overlay upper" ||
    bad "bwrap base: shared layer used as overlay upper ($BASE_JOINED)"
  [[ -f "$SESSION_ONE/meta" && "$(cat "$SESSION_ONE/meta")" == *"workspace=/ws/proj"* ]] &&
    ok "bwrap base: the session layer records inspection metadata" ||
    bad "bwrap base: session metadata ($(cat "$SESSION_ONE/meta" 2>/dev/null))"
  bwrap_prepare_base
  [[ "${BWRAP_SESSION_DIR:-}" != "$SESSION_ONE" ]] &&
    ok "bwrap base: every read-home run gets a distinct session layer" ||
    bad "bwrap base: session layers collide ($BWRAP_SESSION_DIR)"
  bwrap_cleanup_session "$SESSION_ONE"
  [[ ! -e "$SESSION_ONE" ]] &&
    ok "bwrap cleanup: a failed session layer is removed" ||
    bad "bwrap cleanup: failed session layer kept ($SESSION_ONE)"

  SANDBOX_BWRAP_DENY=$"$HOME/.ssh
/definitely/missing"
  mkdir -p "$HOME/.ssh"
  : > "$HOME/.netrc"
  bwrap_prepare_base
  BASE_JOINED="$(printf '<%s>' "${BWRAP_BASE_ARGS[@]}")"
  [[ "$BASE_JOINED" == *"<--tmpfs><$HOME/.ssh>"* ]] &&
    ok "bwrap base: existing deny directory is shadowed" || bad "bwrap base: deny dir shadow ($BASE_JOINED)"
  [[ "$BASE_JOINED" == *"<--ro-bind></dev/null><$HOME/.netrc>"* ]] &&
    ok "bwrap base: existing deny file is masked with /dev/null" || bad "bwrap base: deny file mask ($BASE_JOINED)"
  [[ "$BASE_JOINED" != *"/definitely/missing"* ]] &&
    ok "bwrap base: missing deny path is skipped" || bad "bwrap base: missing deny skipped ($BASE_JOINED)"
  bwrap_cleanup_session
  HOME="${OLD_HOME:-}"
  XDG_STATE_HOME="${OLD_STATE:-}"
  unset READ_HOME SANDBOX_BWRAP_PASSTHROUGH SANDBOX_BWRAP_DENY
else
  bad "bwrap base: bwrap_prepare_base exists"
fi

# bwrap base: the per-user toolchain allowlist must expose ~/.local/bin without
# shadowing ~/.local/state (the default XDG_STATE_HOME), which has to stay on
# the writable home layer so agents can create locks/state there.
if declare -F bwrap_prepare_base >/dev/null; then
  LOCAL_DIR="$(mktemp -d)"
  PROFILE_TMP_DIRS+=("$LOCAL_DIR")
  mkdir -p "$LOCAL_DIR/home/.local/bin" "$LOCAL_DIR/home/.local/state" "$LOCAL_DIR/state"
  OLD_HOME="${HOME:-}"
  OLD_STATE="${XDG_STATE_HOME:-}"
  WORKSPACE_DIR="/ws/proj"
  XDG_STATE_HOME="$LOCAL_DIR/state"
  HOME="$LOCAL_DIR/home"
  READ_HOME=false
  SANDBOX_BWRAP_PASSTHROUGH=""
  SANDBOX_BWRAP_DENY=""
  bwrap_prepare_base
  BASE_JOINED="$(printf '<%s>' "${BWRAP_BASE_ARGS[@]}")"
  [[ "$BASE_JOINED" == *"<--ro-bind><$HOME/.local/bin><$HOME/.local/bin>"* ]] &&
    ok "bwrap base: .local/bin toolchain is exposed read-only" ||
    bad "bwrap base: .local/bin toolchain exposed ($BASE_JOINED)"
  [[ "$BASE_JOINED" != *"<--ro-bind><$HOME/.local><$HOME/.local>"* ]] &&
    ok "bwrap base: .local is not bound wholesale" ||
    bad "bwrap base: .local bound wholesale ($BASE_JOINED)"
  [[ "$BASE_JOINED" != *"$HOME/.local/state"* ]] &&
    ok "bwrap base: .local/state is not shadowed read-only" ||
    bad "bwrap base: .local/state shadowed ($BASE_JOINED)"
  HOME="${OLD_HOME:-}"
  XDG_STATE_HOME="${OLD_STATE:-}"
  unset READ_HOME SANDBOX_BWRAP_PASSTHROUGH SANDBOX_BWRAP_DENY
else
  bad "bwrap base: bwrap_prepare_base exists"
fi

# bwrap base: a symlinked toolchain entry must not be a bind destination.
# Under --read-home the link lives in the read-only lower layer, so binding over
# it fails with "Can't mount on symlink destination"; bind the physical target
# instead, and skip it when the target is already visible (system root/home).
if declare -F bwrap_prepare_base >/dev/null; then
  SYM_DIR="$(mktemp -d)"
  PROFILE_TMP_DIRS+=("$SYM_DIR")
  mkdir -p "$SYM_DIR/home/.local/state" "$SYM_DIR/state" "$SYM_DIR/toolchain/bin"
  ln -s "$SYM_DIR/toolchain/bin" "$SYM_DIR/home/.local/bin"
  OLD_HOME="${HOME:-}"
  OLD_STATE="${XDG_STATE_HOME:-}"
  OLD_RUNTIME="${RUNTIME:-}"
  WORKSPACE_DIR="/ws/proj"
  XDG_STATE_HOME="$SYM_DIR/state"
  HOME="$SYM_DIR/home"
  RUNTIME=bwrap
  READ_HOME=true
  SANDBOX_BWRAP_PASSTHROUGH=""
  SANDBOX_BWRAP_DENY=""
  bwrap_prepare_base
  SYM_JOINED="$(printf '<%s>' "${BWRAP_BASE_ARGS[@]}")"
  [[ "$SYM_JOINED" == *"<--ro-bind><$SYM_DIR/toolchain/bin><$SYM_DIR/toolchain/bin>"* ]] &&
    ok "bwrap base: symlinked .local/bin binds its physical target" ||
    bad "bwrap base: symlinked .local/bin target ($SYM_JOINED)"
  [[ "$SYM_JOINED" != *"<--ro-bind><$HOME/.local/bin>"* ]] &&
    ok "bwrap base: symlinked .local/bin is not a bind destination" ||
    bad "bwrap base: .local/bin bound over the symlink ($SYM_JOINED)"
  bwrap_cleanup_session

  # A symlink into an already-bound system root is hidden there already.
  rm -f "$HOME/.local/bin"
  ln -s /usr/bin "$HOME/.local/bin"
  bwrap_prepare_base
  SYM_JOINED="$(printf '<%s>' "${BWRAP_BASE_ARGS[@]}")"
  [[ "$SYM_JOINED" != *"<--ro-bind></usr/bin>"* && "$SYM_JOINED" != *"<--ro-bind><$HOME/.local/bin>"* ]] &&
    ok "bwrap base: symlinked toolchain into a system root is skipped" ||
    bad "bwrap base: system-root symlink target was bound ($SYM_JOINED)"
  bwrap_cleanup_session
  HOME="${OLD_HOME:-}"
  XDG_STATE_HOME="${OLD_STATE:-}"
  RUNTIME="${OLD_RUNTIME:-}"
  unset READ_HOME SANDBOX_BWRAP_PASSTHROUGH SANDBOX_BWRAP_DENY
else
  bad "bwrap base: bwrap_prepare_base exists"
fi

# bwrap git: wrapper rebound at /usr/local/bin/git; generated system config.
if declare -F bwrap_prepare_git >/dev/null; then
  GITPREP_DIR="$(mktemp -d)"
  PROFILE_TMP_DIRS+=("$GITPREP_DIR")
  SANDBOX_COMPOSE_DIR="$GITPREP_DIR/data"
  mkdir -p "$SANDBOX_COMPOSE_DIR"
  printf '#!/bin/sh\n' > "$SANDBOX_COMPOSE_DIR/git-wrapper"
  printf '#!/bin/sh\n' > "$SANDBOX_COMPOSE_DIR/git-ssh-wrapper"
  SANDBOX_HOME="/home/tester"
  BWRAP_HOME="/host/tester"
  BWRAP_GITCONFIG=""
  bwrap_prepare_git
  GIT_JOINED="$(printf '<%s>' "${BWRAP_GIT_ARGS[@]}")"
  [[ "$GIT_JOINED" == *"<--ro-bind><$SANDBOX_COMPOSE_DIR/git-wrapper></run/ai-sandbox/bin/git>"* ]] &&
    ok "bwrap git: wrapper rebound under /run/ai-sandbox/bin" || bad "bwrap git: wrapper rebind ($GIT_JOINED)"
  [[ "$GIT_JOINED" == *"<--ro-bind><$SANDBOX_COMPOSE_DIR/git-ssh-wrapper></run/ai-sandbox/bin/ai-sandbox-ssh>"* ]] &&
    ok "bwrap git: ssh wrapper rebound under /run/ai-sandbox/bin" || bad "bwrap git: ssh wrapper rebind ($GIT_JOINED)"
  [[ "$GIT_JOINED" == *"<$BWRAP_GITCONFIG></run/ai-sandbox/gitconfig>"* ]] &&
    ok "bwrap git: generated system config bound" || bad "bwrap git: generated config ($GIT_JOINED)"
  [[ -n "$BWRAP_GITCONFIG" && -f "$BWRAP_GITCONFIG" ]] &&
    ok "bwrap git: generated config file exists" || bad "bwrap git: generated config file"
  grep -q "sshCommand = /run/ai-sandbox/bin/ai-sandbox-ssh" "$BWRAP_GITCONFIG" &&
    ok "bwrap git: config routes ssh through the push-rejecting wrapper" ||
    bad "bwrap git: config sshCommand"
  grep -q "pushInsteadOf = https://github.com/" "$BWRAP_GITCONFIG" &&
    ok "bwrap git: config rewrites GitHub push URLs" || bad "bwrap git: config push rewrite"
  grep -q "^[[:space:]]*insteadOf" "$BWRAP_GITCONFIG" &&
    bad "bwrap git: config rewrites fetch URLs too (insteadOf is push-breaking)" ||
    ok "bwrap git: config leaves fetch URLs alone"
  rm -f "$BWRAP_GITCONFIG"
  unset SANDBOX_COMPOSE_DIR BWRAP_HOME BWRAP_GITCONFIG
else
  bad "bwrap git: bwrap_prepare_git exists"
fi

# bwrap run assembly: a stub bwrap captures the full argv.
if declare -F bwrap_prepare_env >/dev/null; then
  RUN_DIR="$(mktemp -d)"
  PROFILE_TMP_DIRS+=("$RUN_DIR")
  mkdir -p "$RUN_DIR/bin" "$RUN_DIR/state" "$RUN_DIR/home" "$RUN_DIR/ws"
  printf '#!/bin/sh\nprintf "%%s\\0" "$@" > "$BWRAP_CAPTURE"\n' > "$RUN_DIR/bin/bwrap"
  chmod +x "$RUN_DIR/bin/bwrap"
  printf '#!/bin/sh\necho "claude 9.9.9"\n' > "$RUN_DIR/bin/claude"
  chmod +x "$RUN_DIR/bin/claude"
  OLD_HOME="${HOME:-}"; OLD_PATH="${PATH:-}"
  SELECTED_TOOL=claude
  TOOL_DEFAULT_ARGS=(--dangerously-skip-permissions)
  TOOL_USER_ARGS=(--resume)
  WORKSPACE_DIR="$RUN_DIR/ws"
  SANDBOX_HOME="/home/tester"
  SANDBOX_COMPOSE_DIR="$SCRIPT_DIR/../../share/ai-sandbox"
  XDG_STATE_HOME="$RUN_DIR/state"
  HOME="$RUN_DIR/home"
  READ_HOME=false
  TOOL_VOLUME_ARGS=(); TOOL_ENV_ARGS=(); PROXY_ENV_ARGS=(); HOST_SETTINGS_ENV_ARGS=()
  HOST_SETTINGS_VOLUME_ARGS=(); GIT_ENV_ARGS=(); GIT_MODE_ENV_ARGS=(); GIT_VOLUME_ARGS=()
  GIT_POLICY_VOLUME_ARGS=(); BROWSER_ENV_ARGS=(); BROWSER_VOLUME_ARGS=(); EXTRA_MOUNT_VOLUME_ARGS=()
  TOOL_INSTRUCTION_ARGS=()
  AUTO_ENV_ARGS=(-e ANDROID_HOME=/opt/android-sdk)
  BWRAP_GITCONFIG=""
  export BWRAP_CAPTURE="$RUN_DIR/bwrap.args"
  PATH="$RUN_DIR/bin:$PATH" run_bwrap_agent
  mapfile -d '' -t CAPTURED_BWRAP < "$RUN_DIR/bwrap.args"
  JOINED="$(printf '<%s>' "${CAPTURED_BWRAP[@]}")"
  [[ "$JOINED" == *"<--unshare-all><--share-net>"* ]] &&
    ok "bwrap run: namespaces present" || bad "bwrap run: namespaces ($JOINED)"
  [[ "$JOINED" == *"<--setenv><IS_SANDBOX><1>"* ]] &&
    ok "bwrap run: IS_SANDBOX set" || bad "bwrap run: IS_SANDBOX ($JOINED)"
  [[ "$JOINED" == *"<--setenv><ANDROID_HOME></opt/android-sdk>"* ]] &&
    ok "bwrap run: Android SDK env reaches the sandbox" ||
    bad "bwrap run: Android SDK env ($JOINED)"
  [[ "$JOINED" == *"<--chdir><$WORKSPACE_DIR>"* ]] &&
    ok "bwrap run: chdir to workspace" || bad "bwrap run: chdir ($JOINED)"
  [[ "$JOINED" == *"<$RUN_DIR/bin/claude><--dangerously-skip-permissions><--resume>"* ]] &&
    ok "bwrap run: host tool with defaults then user args" || bad "bwrap run: command ($JOINED)"

  PATH="$RUN_DIR/bin:$PATH" SELECTED_TOOL=nonexistent \
    bwrap_resolve_host_tool nonexistent >/dev/null 2>&1 && code=0 || code=$?
  [[ $code -ne 0 ]] && ok "bwrap run: missing host tool is rejected" || bad "bwrap run: missing host tool"
  HOME="${OLD_HOME:-}"; PATH="$OLD_PATH"
  unset BWRAP_CAPTURE
  rm -f "$BWRAP_GITCONFIG"; unset BWRAP_GITCONFIG
else
  bad "bwrap run: bwrap_prepare_env exists"
fi

# --- sandbox environment note and tool instruction injection ---------------
if declare -F sandbox_info_prepare >/dev/null; then
  INFO_TMP="$(mktemp -d)"
  PROFILE_TMP_DIRS+=("$INFO_TMP")
  OLD_HOME_INFO="${HOME:-}"; OLD_STATE_INFO="${XDG_STATE_HOME:-}"; OLD_CODEX_HOME_INFO="${CODEX_HOME:-}"
  unset CODEX_HOME
  mkdir -p "$INFO_TMP/home" "$INFO_TMP/ws" "$INFO_TMP/gen"
  HOME="$INFO_TMP/home"; XDG_STATE_HOME="$INFO_TMP/state"
  WORKSPACE_DIR="$INFO_TMP/ws"; SANDBOX_HOME="/home/tester"
  SANDBOX_GIT_PRESET=daily; READ_HOME=false
  SANDBOX_BROWSER_ENABLED=false; SANDBOX_BROWSER_MCP_URL="http://localhost:8931/mcp"
  GENERATED_DIR="$INFO_TMP/gen"
  TOOL_VOLUME_ARGS=(-v "/host/tool:/home/tester/tool")
  EXTRA_MOUNT_VOLUME_ARGS=(); TOOL_ENV_ARGS=(); TOOL_INSTRUCTION_ARGS=()
  RUNTIME=docker; SELECTED_TOOL=claude
  sandbox_info_prepare && ok "sandbox info: prepare (docker/claude)" ||
    bad "sandbox info: prepare (docker/claude)"
  [[ -f "$SANDBOX_INFO_FILE" && "$SANDBOX_INFO_PATH" == "/etc/ai-sandbox/environment.md" &&
     -f "$SANDBOX_INFO_BRIEF_FILE" && "$SANDBOX_INFO_BRIEF_PATH" == "/etc/ai-sandbox/environment-brief.md" ]] &&
    ok "sandbox info: Docker note and brief use the fixed /etc paths" ||
    bad "sandbox info: Docker paths ($SANDBOX_INFO_PATH; $SANDBOX_INFO_BRIEF_PATH)"
  [[ "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" == *"backend: **docker**"* &&
     "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" == *"Workspace: $WORKSPACE_DIR"* &&
     "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" == *"- /host/tool:/home/tester/tool"* &&
     "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" == *"Remote pushes are blocked"* &&
     "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" == *"policy preset: daily"* ]] &&
    ok "sandbox info: note names the backend, workspace, mounts, and git policy" ||
    bad "sandbox info: note content"
  [[ "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" == *"/tmp and the rest of the container filesystem (writable; discarded when the container exits)"* &&
     "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" == *"The real host home is not mounted."* &&
     "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" != *"container root filesystem"* ]] &&
    ok "sandbox info: Docker note puts the ephemeral filesystem under Writable paths" ||
    bad "sandbox info: Docker note wording"
  [[ "$(cat "$SANDBOX_INFO_BRIEF_FILE" 2>/dev/null)" == *"$SANDBOX_INFO_PATH"* &&
     "$(cat "$SANDBOX_INFO_BRIEF_FILE" 2>/dev/null)" == *"Read /etc/ai-sandbox/environment.md when needed"* ]] &&
    ok "sandbox info: the brief embeds the note path" ||
    bad "sandbox info: brief content ($(cat "$SANDBOX_INFO_BRIEF_FILE" 2>/dev/null))"
  [[ " ${SANDBOX_INFO_VOLUME_ARGS[*]} " == *":/etc/ai-sandbox/environment.md:ro"* &&
     " ${SANDBOX_INFO_VOLUME_ARGS[*]} " != *":/etc/ai-sandbox/environment-brief.md:ro"* ]] &&
    ok "sandbox info: Docker binds the note" ||
    bad "sandbox info: Docker volumes (${SANDBOX_INFO_VOLUME_ARGS[*]})"
  [[ "${TOOL_INSTRUCTION_ARGS[0]:-}" == "--append-system-prompt" &&
     "${TOOL_INSTRUCTION_ARGS[1]:-}" == *"$SANDBOX_INFO_PATH"* ]] &&
    ok "sandbox info: Claude gets a brief append-system-prompt" ||
    bad "sandbox info: Claude instruction (${TOOL_INSTRUCTION_ARGS[*]})"

  RUNTIME=docker; SELECTED_TOOL=opencode; TOOL_ENV_ARGS=(); TOOL_INSTRUCTION_ARGS=()
  sandbox_info_prepare
  [[ " ${SANDBOX_INFO_VOLUME_ARGS[*]} " == *":/etc/ai-sandbox/environment.md:ro"* &&
     " ${SANDBOX_INFO_VOLUME_ARGS[*]} " == *":/etc/ai-sandbox/environment-brief.md:ro"* ]] &&
    ok "sandbox info: OpenCode binds the note and brief" ||
    bad "sandbox info: OpenCode volumes (${SANDBOX_INFO_VOLUME_ARGS[*]})"
  [[ " ${TOOL_ENV_ARGS[*]} " == *'OPENCODE_CONFIG_CONTENT={"instructions":["/etc/ai-sandbox/environment-brief.md"]}'* ]] &&
    ok "sandbox info: OpenCode loads the brief, not the full note" ||
    bad "sandbox info: OpenCode config (${TOOL_ENV_ARGS[*]})"

  RUNTIME=docker; SELECTED_TOOL=codex; TOOL_ENV_ARGS=(); TOOL_INSTRUCTION_ARGS=()
  sandbox_info_prepare
  [[ "${TOOL_INSTRUCTION_ARGS[0]:-}" == "-c" &&
     "${TOOL_INSTRUCTION_ARGS[1]:-}" == developer_instructions=* &&
     "${TOOL_INSTRUCTION_ARGS[1]:-}" == *"$SANDBOX_INFO_PATH"* ]] &&
    ok "sandbox info: Codex gets a brief developer_instructions" ||
    bad "sandbox info: Codex instruction (${TOOL_INSTRUCTION_ARGS[*]})"
  mkdir -p "$HOME/.codex"
  printf 'developer_instructions = "existing"\n' > "$HOME/.codex/config.toml"
  TOOL_INSTRUCTION_ARGS=()
  sandbox_info_prepare
  [[ "${#TOOL_INSTRUCTION_ARGS[@]}" -eq 0 ]] &&
    ok "sandbox info: existing Codex developer_instructions is not overridden" ||
    bad "sandbox info: Codex conflict not handled (${TOOL_INSTRUCTION_ARGS[*]})"
  rm -f "$HOME/.codex/config.toml"

  RUNTIME=bwrap; SELECTED_TOOL=claude; TOOL_INSTRUCTION_ARGS=()
  sandbox_info_prepare
  [[ "$SANDBOX_INFO_PATH" == "/run/ai-sandbox/environment.md" &&
     "$SANDBOX_INFO_BRIEF_PATH" == "/run/ai-sandbox/environment-brief.md" ]] &&
    ok "sandbox info: bwrap note and brief use the fixed /run paths" ||
    bad "sandbox info: bwrap paths ($SANDBOX_INFO_PATH; $SANDBOX_INFO_BRIEF_PATH)"
  RUNTIME=seatbelt; SELECTED_TOOL=claude; TOOL_INSTRUCTION_ARGS=()
  sandbox_info_prepare
  [[ -n "$SANDBOX_INFO_PATH" && "$SANDBOX_INFO_PATH" == "$SANDBOX_INFO_FILE" &&
     -n "$SANDBOX_INFO_BRIEF_PATH" && "$SANDBOX_INFO_BRIEF_PATH" == "$SANDBOX_INFO_BRIEF_FILE" &&
     "$SANDBOX_INFO_BRIEF_FILE" != "$SANDBOX_INFO_FILE" ]] &&
    ok "sandbox info: Seatbelt uses the real generated note and brief paths" ||
    bad "sandbox info: Seatbelt paths ($SANDBOX_INFO_PATH; $SANDBOX_INFO_BRIEF_PATH)"
  [[ "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" == *"Reads are open except the denied secrets below"* &&
     "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" != *"real home is not readable"* ]] &&
    ok "sandbox info: Seatbelt note does not claim the home is unreadable" ||
    bad "sandbox info: Seatbelt note wording"
  RUNTIME=bwrap; READ_HOME=true; SELECTED_TOOL=claude; TOOL_INSTRUCTION_ARGS=()
  sandbox_info_prepare
  [[ "$(cat "$SANDBOX_INFO_FILE" 2>/dev/null)" == *"per-session writable overlay"* ]] &&
    ok "sandbox info: read-home note explains the scratch overlay" ||
    bad "sandbox info: read-home note"
  # Seatbelt OpenCode loads the brief file, not the full note.
  RUNTIME=seatbelt; SELECTED_TOOL=opencode; TOOL_ENV_ARGS=(); TOOL_INSTRUCTION_ARGS=()
  sandbox_info_prepare
  [[ " ${TOOL_ENV_ARGS[*]} " == *'OPENCODE_CONFIG_CONTENT={"instructions":["'"$SANDBOX_INFO_BRIEF_FILE"'"]}'* ]] &&
    ok "sandbox info: Seatbelt OpenCode loads the brief file" ||
    bad "sandbox info: Seatbelt OpenCode config (${TOOL_ENV_ARGS[*]})"
  # Seatbelt inherits OPENCODE_CONFIG_CONTENT from the host; do not clobber it.
  OPENCODE_CONFIG_CONTENT='{"model":"x"}'
  TOOL_ENV_ARGS=(); TOOL_INSTRUCTION_ARGS=()
  sandbox_info_prepare
  [[ "${#TOOL_ENV_ARGS[@]}" -eq 0 ]] &&
    ok "sandbox info: existing OPENCODE_CONFIG_CONTENT is not overridden" ||
    bad "sandbox info: OpenCode config conflict not handled (${TOOL_ENV_ARGS[*]})"
  unset OPENCODE_CONFIG_CONTENT

  HOME="${OLD_HOME_INFO:-}"; XDG_STATE_HOME="${OLD_STATE_INFO:-}"; CODEX_HOME="${OLD_CODEX_HOME_INFO:-}"
  unset READ_HOME RUNTIME SELECTED_TOOL WORKSPACE_DIR SANDBOX_HOME SANDBOX_GIT_PRESET
  unset SANDBOX_BROWSER_ENABLED SANDBOX_BROWSER_MCP_URL GENERATED_DIR
  unset TOOL_VOLUME_ARGS EXTRA_MOUNT_VOLUME_ARGS TOOL_ENV_ARGS TOOL_INSTRUCTION_ARGS
  unset SANDBOX_INFO_FILE SANDBOX_INFO_PATH SANDBOX_INFO_BRIEF_FILE SANDBOX_INFO_BRIEF_PATH SANDBOX_INFO_BRIEF
  unset SANDBOX_INFO_VOLUME_ARGS
else
  bad "sandbox info: sandbox_info_prepare exists"
fi

# Static per-phase lines appear on stderr in non-TTY mode.
CAPTURE_DIR_STATIC="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_STATIC")
static_err=$(SANDBOX_PROGRESS=true run_launcher_stderr "$CAPTURE_DIR_STATIC" "$SCRIPT_DIR/../..")
[[ "$static_err" == *"ai-sandbox: [1/4] Checking tool and version..."* ]] &&
    ok "progress: static step 1 line on stderr" ||
    bad "progress: static step 1 line on stderr (got '$static_err')"
[[ "$static_err" == *"ai-sandbox: [2/4] Preparing host mounts..."* ]] &&
    ok "progress: static step 2 line on stderr" ||
    bad "progress: static step 2 line on stderr (got '$static_err')"
[[ "$static_err" == *"ai-sandbox: [3/4] Preparing git protection..."* ]] &&
    ok "progress: static step 3 line on stderr" ||
    bad "progress: static step 3 line on stderr (got '$static_err')"
[[ "$static_err" == *"ai-sandbox: [4/4] Preparing Claude Code (first launch may download it)"* ]] &&
    ok "progress: static warm-up step line on stderr" ||
    bad "progress: static warm-up step line on stderr (got '$static_err')"
[[ "$static_err" == *"ai-sandbox: Launching Claude Code"* && \
   "$static_err" == *"Sandbox:   Docker"* && \
   "$static_err" == *"Workspace: $(cd "$SCRIPT_DIR/../.." && pwd)"* ]] &&
    ok "progress: launch block explains Docker and the workspace" ||
    bad "progress: launch block on stderr (got '$static_err')"

# --- Post-exit cleanup ---
# The cleanup container runs after the agent exits when the workspace is under
# SANDBOX_HOME. Its Compose output is captured on success; failures are warned.
CAPTURE_DIR_CLEANUP="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_CLEANUP")
mkdir -p "$CAPTURE_DIR_CLEANUP/bin" "$CAPTURE_DIR_CLEANUP/home/tester/project"
cat > "$CAPTURE_DIR_CLEANUP/bin/docker" <<'EOF'
#!/bin/sh
if [ "$1" = "info" ]; then exit 0; fi
n=$(($(cat "$DOCKER_CAPTURE.count" 2>/dev/null || echo 0) + 1))
printf '%s\0' "$@" > "$DOCKER_CAPTURE.$n"
echo "$n" > "$DOCKER_CAPTURE.count"
cp "$DOCKER_CAPTURE.$n" "$DOCKER_CAPTURE"
if [[ " $* " == *" cleanup "* ]]; then
    echo "CLEANUP_NOISE_MARKER" >&2
    echo "CLEANUP_NOISE_STDOUT"
fi
exit 0
EOF
chmod +x "$CAPTURE_DIR_CLEANUP/bin/docker"
TEST_SANDBOX_HOME="$CAPTURE_DIR_CLEANUP/home/tester" \
TEST_SANDBOX_CLEANUP=true SANDBOX_PROGRESS=true \
    run_captured_launcher "$CAPTURE_DIR_CLEANUP" --tool codex "$CAPTURE_DIR_CLEANUP/home/tester/project" || true
mapfile -d '' -t CLEANUP_ARGS < "$CAPTURE_DIR_CLEANUP/docker.args"
CLEANUP_JOINED="$(printf '<%s>' "${CLEANUP_ARGS[@]}")"
[[ "$CLEANUP_JOINED" == *"<cleanup>"* ]] &&
    ok "cleanup: cleanup container runs after the agent exits" ||
    bad "cleanup: cleanup container missing ($CLEANUP_JOINED)"
[[ "$(cat "$CAPTURE_DIR_CLEANUP/launcher.stderr")" == *"ai-sandbox: Cleaning up sandbox..."* ]] &&
    ok "cleanup: shows a dedicated status line" ||
    bad "cleanup: missing status line"
if grep -q "CLEANUP_NOISE_" "$CAPTURE_DIR_CLEANUP/launcher.stderr" || \
   grep -q "CLEANUP_NOISE_" "$CAPTURE_DIR_CLEANUP/launcher.stdout"; then
    bad "cleanup: success output leaked to the terminal"
else
    ok "cleanup: success output is captured quietly"
fi

CAPTURE_DIR_CLEANUP_FAIL="$(mktemp -d)"
PROFILE_TMP_DIRS+=("$CAPTURE_DIR_CLEANUP_FAIL")
mkdir -p "$CAPTURE_DIR_CLEANUP_FAIL/bin" "$CAPTURE_DIR_CLEANUP_FAIL/home/tester/project"
cat > "$CAPTURE_DIR_CLEANUP_FAIL/bin/docker" <<'EOF'
#!/bin/sh
if [ "$1" = "info" ]; then exit 0; fi
n=$(($(cat "$DOCKER_CAPTURE.count" 2>/dev/null || echo 0) + 1))
printf '%s\0' "$@" > "$DOCKER_CAPTURE.$n"
echo "$n" > "$DOCKER_CAPTURE.count"
cp "$DOCKER_CAPTURE.$n" "$DOCKER_CAPTURE"
if [[ " $* " == *" cleanup "* ]]; then
    echo "CLEANUP_FAIL_MARKER" >&2
    exit 1
fi
exit 0
EOF
chmod +x "$CAPTURE_DIR_CLEANUP_FAIL/bin/docker"
cleanup_fail_code=0
TEST_SANDBOX_HOME="$CAPTURE_DIR_CLEANUP_FAIL/home/tester" \
TEST_SANDBOX_CLEANUP=true SANDBOX_PROGRESS=true \
    run_captured_launcher "$CAPTURE_DIR_CLEANUP_FAIL" --tool codex "$CAPTURE_DIR_CLEANUP_FAIL/home/tester/project" || cleanup_fail_code=$?
assert_eq "cleanup: failure does not fail the agent session" "0" "$cleanup_fail_code"
if grep -q "warning: sandbox cleanup failed (exit 1)" "$CAPTURE_DIR_CLEANUP_FAIL/launcher.stderr" && \
   grep -q "CLEANUP_FAIL_MARKER" "$CAPTURE_DIR_CLEANUP_FAIL/launcher.stderr"; then
    ok "cleanup: failure warns and shows the captured detail"
else
    bad "cleanup: failure diagnostics (got '$(cat "$CAPTURE_DIR_CLEANUP_FAIL/launcher.stderr")')"
fi

# --- Shell completion (bash) test ---
COMPLETION_FILE="$SCRIPT_DIR/../../share/ai-sandbox/completions/ai-sandbox.bash"
if [[ -s "$COMPLETION_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$COMPLETION_FILE" 2>/dev/null
    if declare -F _ai_sandbox >/dev/null; then
        COMP_WORDS=("ai-sandbox" "--tool" ""); COMP_CWORD=2
        _ai_sandbox
        COMPLETION_JOINED="$(printf '%s' "${COMPREPLY[@]}")"
        [[ "$COMPLETION_JOINED" == *claude* && "$COMPLETION_JOINED" == *codex* && "$COMPLETION_JOINED" == *opencode* ]] &&
          ok "completion: --tool completes tool names" ||
          bad "completion: --tool completes tool names ($COMPLETION_JOINED)"

        COMP_WORDS=("ai-sandbox" "--"); COMP_CWORD=1
        _ai_sandbox
        COMPLETION_JOINED="$(printf '%s' "${COMPREPLY[@]}")"
        [[ "$COMPLETION_JOINED" == *"--tool"* && "$COMPLETION_JOINED" == *"--allow-local-git"* && "$COMPLETION_JOINED" == *"--git-preset"* && "$COMPLETION_JOINED" == *"--help"* ]] &&
          ok "completion: options included in flag completion" ||
          bad "completion: options included in flag completion ($COMPLETION_JOINED)"
        [[ "$COMPLETION_JOINED" == *"--git-allow"* && "$COMPLETION_JOINED" == *"--browser"* && "$COMPLETION_JOINED" == *"--deny"* &&
           "$COMPLETION_JOINED" == *"--no-mounts"* && "$COMPLETION_JOINED" == *"--no-opencode-state"* ]] &&
          ok "completion: one-off override options included" ||
          bad "completion: one-off override options included ($COMPLETION_JOINED)"
        [[ "$COMPLETION_JOINED" == *"--runtime"* && "$COMPLETION_JOINED" == *"--read-home"* && "$COMPLETION_JOINED" == *"--auto-symlinks-mode"* ]] &&
          ok "completion: runtime options included" ||
          bad "completion: runtime options included ($COMPLETION_JOINED)"
        [[ "$COMPLETION_JOINED" == *"--mount"* ]] &&
          ok "completion: --mount included in flag completion" ||
          bad "completion: --mount included in flag completion ($COMPLETION_JOINED)"

        COMP_WORDS=("ai-sandbox" "--auto-symlinks-mode" ""); COMP_CWORD=2
        _ai_sandbox
        COMPLETION_JOINED="$(printf '%s' "${COMPREPLY[@]}")"
        [[ "$COMPLETION_JOINED" == *ro* && "$COMPLETION_JOINED" == *rw* ]] &&
          ok "completion: --auto-symlinks-mode completes ro/rw" ||
          bad "completion: --auto-symlinks-mode completes ro/rw ($COMPLETION_JOINED)"

        COMP_WORDS=("ai-sandbox" ""); COMP_CWORD=1
        _ai_sandbox
        COMPLETION_JOINED="$(printf '<%s>' "${COMPREPLY[@]}")"
        [[ "$COMPLETION_JOINED" == *"<oc>"* && "$COMPLETION_JOINED" != *"<serve>"* && "$COMPLETION_JOINED" != *"<openchamber>"* ]] &&
          ok "completion: oc alias offered, serve/openchamber are not" ||
          bad "completion: oc alias offered ($COMPLETION_JOINED)"
        [[ "$COMPLETION_JOINED" == *"<overlays>"* ]] &&
          ok "completion: overlays subcommand offered" ||
          bad "completion: overlays subcommand offered ($COMPLETION_JOINED)"

        COMP_WORDS=("ai-sandbox" "overlays" ""); COMP_CWORD=2
        _ai_sandbox
        COMPLETION_JOINED="$(printf '<%s>' "${COMPREPLY[@]}")"
        [[ "$COMPLETION_JOINED" == *"<list>"* && "$COMPLETION_JOINED" == *"<ls>"* && "$COMPLETION_JOINED" == *"<rm>"* && "$COMPLETION_JOINED" == *"<prune>"* ]] &&
          ok "completion: overlays actions offered" ||
          bad "completion: overlays actions offered ($COMPLETION_JOINED)"

        COMP_WORDS=("ai-sandbox" "overlays" "prune" "--ol"); COMP_CWORD=3
        _ai_sandbox
        COMPLETION_JOINED="$(printf '<%s>' "${COMPREPLY[@]}")"
        [[ "$COMPLETION_JOINED" == *"<--older-than>"* ]] &&
          ok "completion: overlays prune offers --older-than" ||
          bad "completion: overlays prune offers --older-than ($COMPLETION_JOINED)"

        COMP_WORDS=("ai-sandbox" "overlays" "rm" "--le"); COMP_CWORD=3
        _ai_sandbox
        COMPLETION_JOINED="$(printf '<%s>' "${COMPREPLY[@]}")"
        [[ "$COMPLETION_JOINED" == *"<--legacy>"* ]] &&
          ok "completion: overlays rm offers --legacy" ||
          bad "completion: overlays rm offers --legacy ($COMPLETION_JOINED)"
    else
        bad "completion: _ai_sandbox function exists"
    fi
else
    bad "completion: bash completion file exists"
fi

# --- Runtime selection: platform-aware auto and explicit validation ---
# Probe stubs: a directory whose bwrap/docker behave as requested.
make_probe_path() {  # DIR BWRAP_RC DOCKER_RC
    local dir="$1" brc="$2" drc="$3"
    mkdir -p "$dir"
    printf '#!/bin/sh\nexit %s\n' "$brc" > "$dir/bwrap"
    printf '#!/bin/sh\nexit %s\n' "$drc" > "$dir/docker"
    chmod +x "$dir/bwrap" "$dir/docker"
}

OLD_PATH="$PATH"
TMP_PROBE_OK="$(mktemp -d)"; PROFILE_TMP_DIRS+=("$TMP_PROBE_OK")
TMP_PROBE_FALLBACK="$(mktemp -d)"; PROFILE_TMP_DIRS+=("$TMP_PROBE_FALLBACK")
TMP_PROBE_NONE="$(mktemp -d)"; PROFILE_TMP_DIRS+=("$TMP_PROBE_NONE")
TMP_PROBE_OTHER="$(mktemp -d)"; PROFILE_TMP_DIRS+=("$TMP_PROBE_OTHER")

PLATFORM=linux
RUNTIME=""
make_probe_path "$TMP_PROBE_OK" 0 0
PATH="$TMP_PROBE_OK:$OLD_PATH"
select_runtime auto >/dev/null 2>&1 && code=0 || code=$?
assert_eq "runtime: linux auto prefers bwrap" "0:${RUNTIME}" "$code:bwrap"

make_probe_path "$TMP_PROBE_FALLBACK" 1 0
PATH="$TMP_PROBE_FALLBACK:$OLD_PATH"
FALLBACK_ERR_FILE="$(mktemp)"; PROFILE_TMP_DIRS+=("$FALLBACK_ERR_FILE")
select_runtime auto >/dev/null 2>"$FALLBACK_ERR_FILE" && code=0 || code=$?
fallback_err="$(cat "$FALLBACK_ERR_FILE")"
assert_eq "runtime: linux auto falls back to docker" "0:docker" "$code:$RUNTIME"
[[ "$fallback_err" == *"bwrap is not installed"* || "$fallback_err" == *"cannot create a sandbox"* ]] &&
  ok "runtime: fallback names the skipped backend" ||
  bad "runtime: fallback warning ($fallback_err)"

make_probe_path "$TMP_PROBE_NONE" 1 1
PATH="$TMP_PROBE_NONE:$OLD_PATH"
none_err="$(select_runtime auto 2>&1)" && code=0 || code=$?
assert_eq "runtime: auto with no backend fails closed" "2" "$code"
[[ "$none_err" == *"bwrap"* && "$none_err" == *"docker"* ]] &&
  ok "runtime: fail-closed error lists every candidate" ||
  bad "runtime: fail-closed error ($none_err)"

PLATFORM=linux
cross_err="$(select_runtime seatbelt 2>&1)" && code=0 || code=$?
assert_eq "runtime: seatbelt is rejected on linux" "2" "$code"
[[ "$cross_err" == *"macOS"* ]] && ok "runtime: cross-platform error names macOS" ||
  bad "runtime: cross-platform error ($cross_err)"

PLATFORM=other
make_probe_path "$TMP_PROBE_OTHER" 0 0
PATH="$TMP_PROBE_OTHER:$OLD_PATH"
select_runtime auto >/dev/null 2>&1 && code=0 || code=$?
assert_eq "runtime: other platforms use docker" "0:docker" "$code:$RUNTIME"
PATH="$OLD_PATH"

# --- CLI surface: help and completions document auto/seatbelt ---
ai_help="$(bash "$LAUNCHER" --help 2>&1)"
[[ "$ai_help" == *"auto|docker|bwrap|seatbelt"* ]] &&
  ok "help: ai-sandbox lists every runtime" || bad "help: ai-sandbox runtime list"
for comp in "$SCRIPT_DIR/../../share/ai-sandbox/completions/ai-sandbox.bash" \
            "$SCRIPT_DIR/../../share/ai-sandbox/completions/_ai-sandbox"; do
  grep -q 'seatbelt' "$comp" && grep -q 'auto' "$comp" &&
    ok "completion: $(basename "$comp") lists every runtime" ||
    bad "completion: $(basename "$comp") runtime list"
done

echo "$pass passed, $fail failed"
[[ $fail -eq 0 ]]
