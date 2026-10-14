#!/usr/bin/env bash
# Shared launcher engine, sourced by bin/ai-sandbox and bin/oc-sandbox.
# Define-only: no top-level side effects, no main. See docs/development.md.

# Message prefix for progress/warnings/errors. Each entry script sets PROG
# before sourcing (ai-sandbox or oc-sandbox); the default keeps source-level
# tests and standalone use working.
PROG="${PROG:-ai-sandbox}"


# --- Config resolution helpers (defined outside main guard for testability) ---

# Validate one config file: must exist, yq must be on PATH, YAML must parse.
# Returns 0 (valid) or 1 (skip this file). Emits warnings to stderr on failure.
check_config() {  # FILE
  local f="$1"
  [[ -f "$f" ]] || return 1
  if ! command -v yq >/dev/null 2>&1; then
    echo "$PROG: yq not found; ignoring $f" >&2
    return 1
  fi
  if ! yq '.' "$f" >/dev/null 2>&1; then
    echo "$PROG: malformed YAML in $f; ignoring" >&2
    return 1
  fi
  return 0
}

# Resolve one knob. Env var > validated workspace config > validated user config > default.
# Consults the *_VALID flags set by the up-front check_config calls in main.
resolve() {  # ENV_NAME YQ_PATH DEFAULT
  local env_name="$1" yq_path="$2" default="$3"
  if [[ -n "${!env_name:-}" ]]; then echo "${!env_name}"; return; fi
  if [[ "$WORKSPACE_CONFIG_VALID" == "true" ]]; then
    local v; v=$(yq -r "$yq_path" "$WORKSPACE_CONFIG" 2>/dev/null) || v=""
    [[ "$v" != "null" && -n "$v" ]] && { echo "$v"; return; }
  fi
  if [[ "$USER_CONFIG_VALID" == "true" ]]; then
    local v; v=$(yq -r "$yq_path" "$USER_CONFIG" 2>/dev/null) || v=""
    [[ "$v" != "null" && -n "$v" ]] && { echo "$v"; return; }
  fi
  echo "$default"
}

# Resolve a list knob. Returns newline-joined values from a YAML array.
# Env var (newline-separated) > workspace config > user config.
# Returns empty string if nothing set. Consults the *_VALID flags.
resolve_list() {  # ENV_NAME YQ_PATH
  local env_name="$1" yq_path="$2"
  if [[ -n "${!env_name:-}" ]]; then echo "${!env_name}"; return; fi
  if [[ "$WORKSPACE_CONFIG_VALID" == "true" ]]; then
    local v; v=$(yq -r "$yq_path[]" "$WORKSPACE_CONFIG" 2>/dev/null) || v=""
    [[ -n "$v" ]] && { echo "$v"; return; }
  fi
  if [[ "$USER_CONFIG_VALID" == "true" ]]; then
    local v; v=$(yq -r "$yq_path[]" "$USER_CONFIG" 2>/dev/null) || v=""
    [[ -n "$v" ]] && { echo "$v"; return; }
  fi
  echo ""
}

# Resolve a pinned tool version, giving an @version bundled into the tool spec
# highest precedence, before env > workspace > user > default.
resolve_version() {  # ENV_NAME YQ_PATH DEFAULT
  local env_name="$1" yq_path="$2" default="$3"
  if [[ -n "${CLI_TOOL_VERSION:-}" ]]; then echo "$CLI_TOOL_VERSION"; return; fi
  resolve "$env_name" "$yq_path" "$default"
}

launcher_error() {
  if [[ -n "$PROGRESS_ACTIVE" ]]; then
    progress_stop
  fi
  echo "$PROG: $*" >&2
  return 2
}

# --- Startup progress ---
# One-line progress display on stderr covering the whole "prepare" phase
# (config resolution, host version detection, mount detection, tool package
# warm-up). On a TTY the line is redrawn in place and fully erased before
# warm-up diagnostics stream; without a TTY (scripts, CI) it degrades to a
# static line. Disabled via SANDBOX_PROGRESS=false / progress.enabled: false.
# These functions must stay outside the main guard (source-level tests).
PROGRESS_MSG=""
PROGRESS_ACTIVE=""
PROGRESS_PID=""

# Start (or restart with a new message) the progress line for one phase.
# Idempotent: calling it while a spinner runs stops the previous one first
# (phase transitions and warn_msg resumes never stack spinner processes).
# Safe without a TTY: a static line is printed once and nothing runs in the
# background (PROGRESS_ACTIVE stays empty).
progress_start() {  # MESSAGE
  [[ "${SANDBOX_PROGRESS:-true}" == "true" ]] || return 0
  if [[ -n "$PROGRESS_ACTIVE" ]]; then
    progress_stop
  fi
  PROGRESS_MSG="$1"
  if [[ -t 2 ]]; then
    PROGRESS_ACTIVE=true
    printf '\033[?25l' >&2
    (
      case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
        *UTF-8*|*utf8*) frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏') ;;
        *) frames=('-' '\' '|' '/') ;;
      esac
      i=0
      start=$SECONDS
      while :; do
        printf '\r\033[K%s %s: %s... %ss' "${frames[i]}" "$PROG" "$PROGRESS_MSG" "$((SECONDS - start))" >&2
        i=$(( (i + 1) % ${#frames[@]} ))
        sleep 0.1
      done
    ) &
    PROGRESS_PID=$!
  else
    printf '%s: %s...\n' "$PROG" "$PROGRESS_MSG" >&2
  fi
  return 0
}

# Stop the progress line and restore the terminal (clears the line, shows the
# cursor). No-op when nothing is running or progress is disabled.
progress_stop() {
  [[ -n "$PROGRESS_ACTIVE" ]] || return 0
  PROGRESS_ACTIVE=""
  kill "$PROGRESS_PID" 2>/dev/null || true
  wait "$PROGRESS_PID" 2>/dev/null || true
  PROGRESS_PID=""
  printf '\r\033[K\033[?25h' >&2
  return 0
}

# Print a warning without garbling an active spinner: suspend the progress
# line, print, then resume with the same phase message. Warnings print even
# when progress is disabled.
warn_msg() {  # MESSAGE...
  local active="$PROGRESS_ACTIVE"
  if [[ -n "$active" ]]; then
    progress_stop
  fi
  printf '%s: %s\n' "$PROG" "$*" >&2
  if [[ -n "$active" ]]; then
    progress_start "$PROGRESS_MSG"
  fi
  return 0
}

# Best-effort reachability check for the host-side Playwright MCP endpoint.
# Returns 0 when a TCP connection to the URL's authority succeeds. Portable
# (bash /dev/tcp, no external `timeout`), with a short deadline so dropped
# packets don't hang the launcher. Always returns 1 for malformed/non-http URLs.
browser_endpoint_reachable() {  # URL
  local url="$1"
  [[ "$url" == http://* || "$url" == https://* ]] || return 1
  local hostport="${url#*://}"; hostport="${hostport%%/*}"
  local host="${hostport%:*}" port="${hostport##*:}"
  [[ -n "$port" && "$host" != "$port" ]] || return 1
  local pid i rc
  ( exec 3<>"/dev/tcp/$host/$port" ) 2>/dev/null &
  pid=$!
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" 2>/dev/null; return $?
    fi
    sleep 0.1
  done
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  return 1
}

resolve_tool() {
  local cli_tool="$1" selected
  if [[ -n "$cli_tool" ]]; then
    selected="$cli_tool"
  else
    selected="$(resolve SANDBOX_TOOL .tool claude)"
  fi
  # An optional trailing "@<version>" pins the tool version; it takes
  # precedence during configure_tool. Tolerated in the CLI --tool value and in
  # SANDBOX_TOOL/.tool alike. Recorded in globals so main can read them WITHOUT
  # a subshell (a command-substitution call would lose the assignment).
  case "$selected" in
    *@*) CLI_TOOL_VERSION="${selected#*@}"; selected="${selected%%@*}" ;;
    *)   CLI_TOOL_VERSION="" ;;
  esac
  case "$selected" in
    claude|codex|opencode)
      CLI_RESOLVED_TOOL="$selected"
      printf '%s\n' "$selected"
      ;;
    *) launcher_error "unsupported tool '$selected'; supported tools: claude, codex, opencode" ;;
  esac
}

resolve_allow_local() {
  local cli_value="$1" selected
  if [[ -n "$cli_value" ]]; then
    selected="$cli_value"
  else
    selected="$(resolve SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS .git.allow_local_operations false)"
  fi
  echo "$selected"
}

# Resolve the git-policy preset name. CLI --git-preset wins, else
# resolve() from env/config; default "daily". The launcher stays ignorant of
# the wrapper's preset catalog — the wrapper maps unknown names to strict.
resolve_git_preset() {
  local cli_value="$1" selected
  if [[ -n "$cli_value" ]]; then
    selected="$cli_value"
  else
    selected="$(resolve SANDBOX_GIT_PRESET .git.policy.preset daily)"
  fi
  echo "$selected"
}

# Resolve the runtime backend name. CLI --runtime wins, else env > workspace >
# user > default (docker). Validation against the supported set happens in main.
resolve_runtime() {  # CLI_VALUE
  local cli_value="$1" selected
  if [[ -n "$cli_value" ]]; then
    selected="$cli_value"
  else
    selected="$(resolve SANDBOX_RUNTIME .runtime docker)"
  fi
  echo "$selected"
}

# Resolve whether the whole real $HOME is readable under bwrap. CLI --read-home
# wins, else env > workspace > user > default (false). Follows resolve_allow_local.
resolve_read_home() {  # CLI_VALUE
  local cli_value="$1" selected
  if [[ -n "$cli_value" ]]; then
    selected="$cli_value"
  else
    selected="$(resolve SANDBOX_BWRAP_READ_HOME .bwrap.read_home false)"
  fi
  echo "$selected"
}

detect_host_version() {
  local command_name="$1"
  command -v "$command_name" >/dev/null 2>&1 || return 0
  "$command_name" --version 2>/dev/null |
    grep -oE '[0-9]+\.[0-9]+\.[0-9]+' |
    head -1
}

configure_tool() {
  local tool="$1" version
  TOOL_PACKAGE=""
  TOOL_DEFAULT_ARGS=()
  TOOL_ENV_ARGS=()
  TOOL_VOLUME_ARGS=()

  case "$tool" in
    claude)
      version="$(resolve_version CLAUDE_VERSION .claude.version "$(detect_host_version claude)")"
      TOOL_PACKAGE="@anthropic-ai/claude-code${version:+@${version}}"
      TOOL_DEFAULT_ARGS=(--dangerously-skip-permissions)

      CLAUDE_CONFIG_PASSTHROUGH="$(resolve CLAUDE_CONFIG_PASSTHROUGH .claude.config_passthrough true)"
      CLAUDE_CONFIG_DIR="$(resolve CLAUDE_CONFIG_DIR .claude.config_dir "$HOME/.claude")"
      CLAUDE_CONFIG_FILE="$(resolve CLAUDE_CONFIG_FILE .claude.config_file "$HOME/.claude.json")"
      if [[ "$CLAUDE_CONFIG_PASSTHROUGH" == "true" ]]; then
        [[ -d "$CLAUDE_CONFIG_DIR" ]] &&
          TOOL_VOLUME_ARGS+=(-v "$CLAUDE_CONFIG_DIR:${SANDBOX_HOME}/.claude")
        [[ -f "$CLAUDE_CONFIG_FILE" ]] &&
          TOOL_VOLUME_ARGS+=(-v "$CLAUDE_CONFIG_FILE:${SANDBOX_HOME}/.claude.json")
      fi
      [[ -n "${ANTHROPIC_API_KEY:-}" ]] &&
        TOOL_ENV_ARGS+=(-e ANTHROPIC_API_KEY="$ANTHROPIC_API_KEY")
      return 0
      ;;
    codex)
      version="$(resolve_version CODEX_VERSION .codex.version "$(detect_host_version codex)")"
      TOOL_PACKAGE="@openai/codex${version:+@${version}}"
      TOOL_DEFAULT_ARGS=(--dangerously-bypass-approvals-and-sandbox)

      CODEX_CONFIG_PASSTHROUGH="$(resolve CODEX_CONFIG_PASSTHROUGH .codex.config_passthrough true)"
      CODEX_CONFIG_DIR="$(resolve CODEX_CONFIG_DIR .codex.config_dir "$HOME/.codex")"
      if [[ "$CODEX_CONFIG_PASSTHROUGH" == "true" && -d "$CODEX_CONFIG_DIR" ]]; then
        TOOL_VOLUME_ARGS+=(-v "$CODEX_CONFIG_DIR:${SANDBOX_HOME}/.codex")
      fi
      [[ -n "${OPENAI_API_KEY:-}" ]] &&
        TOOL_ENV_ARGS+=(-e OPENAI_API_KEY="$OPENAI_API_KEY")
      return 0
      ;;
    opencode)
      host_version="$(detect_host_version opencode)"
      version="$(resolve_version OPENCODE_VERSION .opencode.version "$host_version")"
      # opencode v1 and v2 are separate npm packages. 1.x keeps the legacy
      # opencode-ai package; 2.x runs @opencode/cli with --standalone so each
      # TUI gets a private server instead of using the managed background
      # service on the shared host network.
      case "${version#v}" in
        ''|1|1.*)
          TOOL_PACKAGE="opencode-ai${version:+@${version}}"
          TOOL_DEFAULT_ARGS=(--auto)
          ;;
        *)
          TOOL_PACKAGE="@opencode/cli${version:+@${version}}"
          TOOL_DEFAULT_ARGS=(--auto --standalone)
          ;;
      esac

      OPENCODE_CONFIG_PASSTHROUGH="$(resolve OPENCODE_CONFIG_PASSTHROUGH .opencode.config_passthrough true)"
      OPENCODE_DATA_PASSTHROUGH="$(resolve OPENCODE_DATA_PASSTHROUGH .opencode.data_passthrough true)"
      OPENCODE_CACHE_PASSTHROUGH="$(resolve OPENCODE_CACHE_PASSTHROUGH .opencode.cache_passthrough true)"
      OPENCODE_CONFIG_DIR="$(resolve OPENCODE_CONFIG_DIR .opencode.config_dir "$HOME/.config/opencode")"
      OPENCODE_DATA_DIR="$(resolve OPENCODE_DATA_DIR .opencode.data_dir "$HOME/.local/share/opencode")"
      OPENCODE_CACHE_DIR="$(resolve OPENCODE_CACHE_DIR .opencode.cache_dir "$HOME/.cache/opencode")"
      if [[ "$OPENCODE_CONFIG_PASSTHROUGH" == "true" && -d "$OPENCODE_CONFIG_DIR" ]]; then
        TOOL_VOLUME_ARGS+=(-v "$OPENCODE_CONFIG_DIR:${SANDBOX_HOME}/.config/opencode")
      fi
      if [[ "$OPENCODE_DATA_PASSTHROUGH" == "true" && -d "$OPENCODE_DATA_DIR" ]]; then
        TOOL_VOLUME_ARGS+=(-v "$OPENCODE_DATA_DIR:${SANDBOX_HOME}/.local/share/opencode")
      fi
      # The cache dir holds git-plugins npm-installed from the host (e.g. a
      # "superpowers@git+https://..." plugin). Expose it so the agent reuses the
      # already-installed plugin instead of re-cloning it — which the git policy
      # (GitHub URL rewrite) would otherwise block.
      if [[ "$OPENCODE_CACHE_PASSTHROUGH" == "true" && -d "$OPENCODE_CACHE_DIR" ]]; then
        TOOL_VOLUME_ARGS+=(-v "$OPENCODE_CACHE_DIR:${SANDBOX_HOME}/.cache/opencode")
      fi
      [[ -n "${ANTHROPIC_API_KEY:-}" ]] &&
        TOOL_ENV_ARGS+=(-e ANTHROPIC_API_KEY="$ANTHROPIC_API_KEY")
      [[ -n "${OPENAI_API_KEY:-}" ]] &&
        TOOL_ENV_ARGS+=(-e OPENAI_API_KEY="$OPENAI_API_KEY")
      return 0
      ;;
    *)
      launcher_error "unsupported tool '$tool'; supported tools: claude, codex, opencode"
      ;;
  esac
}

# Build Docker environment arguments for conventional proxy variables.
# Each non-empty uppercase/lowercase host variable is forwarded independently.
configure_proxy_env() {
  PROXY_ENV_ARGS=()
  [[ "$SANDBOX_PROXY_ENV_PASSTHROUGH" == "true" ]] || return 0

  local proxy_name
  for proxy_name in \
    HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY \
    http_proxy https_proxy all_proxy no_proxy; do
    [[ -n "${!proxy_name:-}" ]] &&
      PROXY_ENV_ARGS+=(-e "$proxy_name=${!proxy_name}")
  done
  return 0
}

# Mirror the host's time and locale settings for every agent container.
# /etc/localtime covers the system timezone when the host has no TZ override.
configure_host_settings() {
  HOST_SETTINGS_ENV_ARGS=()
  HOST_SETTINGS_VOLUME_ARGS=()

  local setting_name
  for setting_name in \
    TZ LANG LANGUAGE LC_ALL LC_CTYPE LC_COLLATE LC_MESSAGES LC_MONETARY \
    LC_NUMERIC LC_TIME LC_PAPER LC_NAME LC_ADDRESS LC_TELEPHONE \
    LC_MEASUREMENT LC_IDENTIFICATION; do
    [[ -n "${!setting_name:-}" ]] &&
      HOST_SETTINGS_ENV_ARGS+=(-e "$setting_name=${!setting_name}")
  done
  [[ -f /etc/localtime ]] &&
    HOST_SETTINGS_VOLUME_ARGS+=(-v /etc/localtime:/etc/localtime:ro)
  [[ -f /etc/timezone ]] &&
    HOST_SETTINGS_VOLUME_ARGS+=(-v /etc/timezone:/etc/timezone:ro)
  return 0
}

# Expand a leading "~" or "~/" in a path to $HOME (the host home). Leaves
# absolute and relative paths unchanged. Paths referencing other users
# ("~user") are not expanded.
expand_home() {
  local p="$1"
  case "$p" in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s/%s' "$HOME" "${p#\~/}" ;;
    *) printf '%s' "$p" ;;
  esac
}

# Canonicalize an existing path's parent directory (resolves symlinks and ".."
# via `pwd -P`), then append the final component. Portable: does not rely on
# `readlink -f` (absent on macOS). Existence of the final component is not
# required.
canonicalize() {
  local p="$1" dir
  dir="$(cd "$(dirname "$p")" 2>/dev/null && pwd -P)" || { echo "$p"; return 0; }
  printf '%s/%s' "$dir" "$(basename "$p")"
}
