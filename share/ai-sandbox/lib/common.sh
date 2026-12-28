#!/usr/bin/env bash
# Shared launcher engine, sourced by bin/ai-sandbox and bin/oc-sandbox.
# Define-only: no top-level side effects, no main. See docs/development.md.

# Message prefix for progress/warnings/errors. Each entry script sets PROG
# before sourcing (ai-sandbox or oc-sandbox); the default keeps source-level
# tests and standalone use working.
PROG="${PROG:-ai-sandbox}"

# Package version. Single source in code; packaging/PKGBUILD holds pkgver.
VERSION="0.12.0"

# Field separator for the records yq emits when a list-shaped config value is
# resolved (mounts.extra). It must be a real byte: yq supports \n, \t and \\
# in expression strings but not \uXXXX/\xXX, so writing the escape in the
# filter yields literal text instead of a separator.
EXTRA_MOUNT_FS=$'\x1f'

# Record separator used by the one-shot config dump (each key and value is
# terminated by this byte, so values may contain newlines and EXTRA_MOUNT_FS).
CONFIG_RS=$'\x1e'

# Config paths resolved through resolve()/resolve_list(). They are dumped in a
# single yq invocation per config file; add new scalar/list knobs here so they
# stay on the batched path (unknown keys still fall back to a direct yq call).
_CONFIG_SCALAR_PATHS=(
  .tool
  .runtime
  .progress.enabled
  .browser.enabled
  .browser.mcp_url
  .sandbox.uid
  .sandbox.gid
  .sandbox.username
  .sandbox.home
  .sandbox.cleanup
  .bwrap.read_home
  .proxy.env_passthrough
  .mounts.enabled
  .mounts.auto.git_worktree
  .mounts.language_caches.enabled
  .mounts.language_caches.mode
  .mounts.android.enabled
  .mounts.android.mode
  .mounts.xdg_cache.enabled
  .mounts.xdg_cache.mode
  .git.identity.name
  .git.identity.email
  .git.host_config_passthrough
  .git.allow_local_operations
  .git.policy.preset
  .claude.version
  .claude.config_passthrough
  .claude.config_dir
  .claude.config_file
  .codex.version
  .codex.config_passthrough
  .codex.config_dir
  .opencode.version
  .opencode.config_passthrough
  .opencode.data_passthrough
  .opencode.cache_passthrough
  .opencode.state_passthrough
  .opencode.config_dir
  .opencode.data_dir
  .opencode.cache_dir
  .opencode.state_dir
  .openchamber.ui_host
  .openchamber.ui_port
  .openchamber.data_dir
  .openchamber.bin
  .openchamber.mode
  .openchamber.app
)
_CONFIG_LIST_PATHS=(
  .git.policy.allow
  .git.policy.block
  .bwrap.passthrough
  .bwrap.deny
  .seatbelt.deny
)

# Build the single yq filter that dumps every known config value as
# key<RS>value<RS>. Values are emitted as yq -r text (null when absent); list
# values are newline-joined, matching resolve_list's output. mounts.extra uses
# EXTRA_MOUNT_FS inside its records, matching _serialize_extra_mounts.
_config_dump_filter() {
  local rs="$CONFIG_RS" us="$EXTRA_MOUNT_FS" sep="" path key
  for path in "${_CONFIG_SCALAR_PATHS[@]}"; do
    key="${path#.}"; key="${key%[]}"; key="${key//./_}"
    printf '%s("%s%s" + (%s | tostring) + "%s")' "$sep" "$key" "$rs" "$path" "$rs"
    sep=$',\n'
  done
  for path in "${_CONFIG_LIST_PATHS[@]}"; do
    key="${path#.}"; key="${key%[]}"; key="${key//./_}"
    printf '%s("%s%s" + ((%s // []) | if type == "array" or type == "!!seq" or type == "seq" then join("\\n") else "" end) + "%s")' \
      "$sep" "$key" "$rs" "$path" "$rs"
    sep=$',\n'
  done
  printf '%s' "$sep"
  cat <<EOF
("mounts_auto_symlinks${rs}" + (.mounts.auto.symlinks | tostring) + "${rs}"),
("mounts_auto_symlinks_config${rs}" + (if ((.mounts.auto.symlinks | type) == "object" or (.mounts.auto.symlinks | type) == "!!map" or (.mounts.auto.symlinks | type) == "map") then (if (.mounts.auto.symlinks.config) == null then "" else (.mounts.auto.symlinks.config | tostring) end) else "" end) + "${rs}"),
("mounts_auto_symlinks_workspace${rs}" + (if ((.mounts.auto.symlinks | type) == "object" or (.mounts.auto.symlinks | type) == "!!map" or (.mounts.auto.symlinks | type) == "map") then (if (.mounts.auto.symlinks.workspace) == null then "" else (.mounts.auto.symlinks.workspace | tostring) end) else "" end) + "${rs}"),
("mounts_auto_symlinks_mode${rs}" + (if ((.mounts.auto.symlinks | type) == "object" or (.mounts.auto.symlinks | type) == "!!map" or (.mounts.auto.symlinks | type) == "map") then (if (.mounts.auto.symlinks.mode) == null then "" else (.mounts.auto.symlinks.mode | tostring) end) else "" end) + "${rs}"),
("mounts_extra_serialized${rs}" + ([((.mounts.extra // [])[]) | if (type == "string" or type == "!!str") then ["s", .] else ["m", (.path // ""), (.sandbox_path // ""), (.mode // ""), (if .symlinks == null then "" elif .symlinks == true then "true" elif .symlinks == false then "false" else (.symlinks | tostring) end), (.symlinks_mode // "")] end | join("${us}")] | join("\n")) + "${rs}")
EOF
}

_config_batch_keys() {
  local path key out=""
  for path in "${_CONFIG_SCALAR_PATHS[@]}" "${_CONFIG_LIST_PATHS[@]}"; do
    key="${path#.}"; key="${key%[]}"; key="${key//./_}"
    out="$out $key"
  done
  printf '%s' "$out mounts_auto_symlinks mounts_auto_symlinks_config mounts_auto_symlinks_workspace mounts_auto_symlinks_mode mounts_extra_serialized"
}

# Load every known value from one config file with a single yq call into
# CFG_<PREFIX>_<key> shell variables. A failed yq (e.g. schema-invalid section)
# marks the file failed so resolve falls back to per-key yq calls, preserving
# the old error-tolerant behavior.
_config_load_file() {  # FILE PREFIX
  local file="$1" prefix="$2" filter out key val
  filter="$(_config_dump_filter)"
  _CONFIG_KNOWN_KEYS="$(_config_batch_keys)"
  if out="$(yq -r "$filter" "$file" 2>/dev/null)"; then
    printf -v "_CFG_${prefix}_STATUS" '%s' ok
    while IFS= read -r -d "$CONFIG_RS" key; do
      key="${key#$'\n'}"
      IFS= read -r -d "$CONFIG_RS" val || val=""
      case "$key" in
        ''|*[!a-zA-Z0-9_]*) continue ;;
      esac
      printf -v "CFG_${prefix}_${key}" '%s' "$val"
    done <<< "$out"
  else
    printf -v "_CFG_${prefix}_STATUS" '%s' failed
  fi
  printf -v "_CFG_${prefix}_PATH" '%s' "$file"
}

_config_ensure_loaded() {  # SCOPE FILE VALID
  local scope="$1" file="$2" valid="$3"
  [[ "$valid" == "true" && -n "$file" ]] || return 0
  if [[ "$scope" == WS ]]; then
    [[ "${_CFG_WS_PATH:-}" == "$file" ]] && return 0
  else
    [[ "${_CFG_US_PATH:-}" == "$file" ]] && return 0
  fi
  _config_load_file "$file" "$scope"
}

_config_preload() {
  _config_ensure_loaded WS "${WORKSPACE_CONFIG:-}" "${WORKSPACE_CONFIG_VALID:-false}"
  _config_ensure_loaded US "${USER_CONFIG:-}" "${USER_CONFIG_VALID:-false}"
  return 0
}

# Look up one cached value into _CFG_LOOKUP_VALUE. Returns 1 when the cache is
# unavailable or the key is not part of the batched schema, so callers fall
# back to a direct yq query.
_config_lookup() {  # SCOPE KEY
  local scope="$1" key="$2" status var
  _CFG_LOOKUP_VALUE=""
  case "$key" in
    ''|*[!a-zA-Z0-9_]*) return 1 ;;
  esac
  case " ${_CONFIG_KNOWN_KEYS:-} " in
    *" $key "*) ;;
    *) return 1 ;;
  esac
  if [[ "$scope" == WS ]]; then status="${_CFG_WS_STATUS:-}"; else status="${_CFG_US_STATUS:-}"; fi
  [[ "$status" == ok ]] || return 1
  var="CFG_${scope}_${key}"
  eval "_CFG_LOOKUP_VALUE=\${$var-}"
  return 0
}

# Read KEY from FILE using the batch cache when possible, falling back to one
# direct yq query with YQ_EXPR. Result lands in _CFG_LOOKUP_VALUE.
_config_read_file() {  # FILE KEY YQ_EXPR
  local file="$1" key="$2" expr="$3" v
  _CFG_LOOKUP_VALUE=""
  if [[ -n "${WORKSPACE_CONFIG:-}" && "$file" == "$WORKSPACE_CONFIG" && "${WORKSPACE_CONFIG_VALID:-false}" == "true" ]]; then
    _config_ensure_loaded WS "$file" true
    _config_lookup WS "$key" && return 0
  elif [[ -n "${USER_CONFIG:-}" && "$file" == "$USER_CONFIG" && "${USER_CONFIG_VALID:-false}" == "true" ]]; then
    _config_ensure_loaded US "$file" true
    _config_lookup US "$key" && return 0
  fi
  v=$(yq -r "$expr" "$file" 2>/dev/null) || v=""
  _CFG_LOOKUP_VALUE="$v"
  return 0
}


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
  local env_name="$1" yq_path="$2" default="$3" key v
  if [[ -n "${!env_name:-}" ]]; then echo "${!env_name}"; return; fi
  key="${yq_path#.}"
  key="${key%[]}"
  key="${key//./_}"
  if [[ "$WORKSPACE_CONFIG_VALID" == "true" ]]; then
    _config_read_file "$WORKSPACE_CONFIG" "$key" "$yq_path"
    v="$_CFG_LOOKUP_VALUE"
    [[ "$v" != "null" && -n "$v" ]] && { echo "$v"; return; }
  fi
  if [[ "$USER_CONFIG_VALID" == "true" ]]; then
    _config_read_file "$USER_CONFIG" "$key" "$yq_path"
    v="$_CFG_LOOKUP_VALUE"
    [[ "$v" != "null" && -n "$v" ]] && { echo "$v"; return; }
  fi
  echo "$default"
}

# Resolve a list knob. Returns newline-joined values from a YAML array.
# Env var (newline-separated) > workspace config > user config.
# Returns empty string if nothing set. Consults the *_VALID flags.
resolve_list() {  # ENV_NAME YQ_PATH
  local env_name="$1" yq_path="$2" key v
  if [[ -n "${!env_name:-}" ]]; then echo "${!env_name}"; return; fi
  key="${yq_path#.}"
  key="${key%[]}"
  key="${key//./_}"
  if [[ "$WORKSPACE_CONFIG_VALID" == "true" ]]; then
    _config_read_file "$WORKSPACE_CONFIG" "$key" "$yq_path[]"
    v="$_CFG_LOOKUP_VALUE"
    [[ -n "$v" ]] && { echo "$v"; return; }
  fi
  if [[ "$USER_CONFIG_VALID" == "true" ]]; then
    _config_read_file "$USER_CONFIG" "$key" "$yq_path[]"
    v="$_CFG_LOOKUP_VALUE"
    [[ -n "$v" ]] && { echo "$v"; return; }
  fi
  echo ""
}

# Resolve an extra secret deny list for a host-native backend: env/config list
# plus any repeatable CLI --deny paths. Used for both bwrap.deny and
# seatbelt.deny so one --deny applies whichever backend is selected.
resolve_deny_list() {  # ENV_NAME YQ_PATH
  local result entry
  result="$(resolve_list "$1" "$2")"
  if [[ -n "${CLI_DENY[*]:-}" ]]; then
    for entry in "${CLI_DENY[@]}"; do
      [[ -n "$entry" ]] || continue
      [[ -n "$result" ]] && result="$result"$'\n'
      result="$result$entry"
    done
  fi
  printf '%s' "$result"
}

# Serialize the unit-separator-delimited lines emitted by resolve_extra_mounts
# into spec lines. A scalar entry passes through unchanged; a map entry is
# assembled as HOST[:SANDBOX_PATH[:MODE]][,symlinks=N][,symlinks_mode=ro|rw].
# The pseudo-flags are parsed (and stripped) by _add_extra_mount_spec, so
# env/CLI specs share the syntax.
_serialize_extra_mounts() {  # FS_LINES
  local kind path sandbox_path mode symlinks symlinks_mode spec
  while IFS=$EXTRA_MOUNT_FS read -r kind path sandbox_path mode symlinks symlinks_mode; do
    case "$kind" in
      s) printf '%s\n' "$path" ;;
      m)
        if [[ -z "$path" ]]; then
          warn_msg "ignoring mounts.extra entry with missing path"
          continue
        fi
        spec="$path:${sandbox_path:-$path}:${mode:-ro}"
        case "$symlinks" in
          ''|true) ;;
          false|off) spec="$spec,symlinks=0" ;;
          *) spec="$spec,symlinks=$symlinks" ;;
        esac
        [[ -n "$symlinks_mode" ]] && spec="$spec,symlinks_mode=$symlinks_mode"
        printf '%s\n' "$spec"
        ;;
    esac
  done <<< "$1"
}

# Resolve mounts.extra, whose YAML node is a list of either scalar specs
# (HOST[:SANDBOX_PATH[:MODE]]) or map entries {path, sandbox_path, mode,
# symlinks, symlinks_mode}. Env var (newline-separated specs) > workspace
# config > user config, matching resolve_list. Output is normalized to scalar
# spec lines.
resolve_extra_mounts() {
  if [[ -n "${SANDBOX_EXTRA_MOUNTS:-}" ]]; then printf '%s\n' "$SANDBOX_EXTRA_MOUNTS"; return; fi
  local raw filter
  # Field separator for the records yq emits. It must be embedded as a real
  # byte: yq supports \n, \t and \\ in expression strings but NOT \uXXXX or
  # \xXX, so join("\u001f") yields the literal text `\u001f` and every entry
  # would be dropped as a single unknown field.
  filter='
      .mounts.extra[] |
      if (type == "string" or type == "!!str") then ["s", .]
      else ["m", (.path // ""), (.sandbox_path // ""), (.mode // ""),
            (if .symlinks == null then ""
             elif .symlinks == true then "true"
             elif .symlinks == false then "false"
             else (.symlinks | tostring) end),
            (.symlinks_mode // "")]
      end | join("'"$EXTRA_MOUNT_FS"'")'
  if [[ "$WORKSPACE_CONFIG_VALID" == "true" ]]; then
    _config_read_file "$WORKSPACE_CONFIG" mounts_extra_serialized "$filter"
    raw="$_CFG_LOOKUP_VALUE"
    [[ -n "$raw" ]] && { _serialize_extra_mounts "$raw"; return; }
  fi
  if [[ "$USER_CONFIG_VALID" == "true" ]]; then
    _config_read_file "$USER_CONFIG" mounts_extra_serialized "$filter"
    raw="$_CFG_LOOKUP_VALUE"
    [[ -n "$raw" ]] && { _serialize_extra_mounts "$raw"; return; }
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

# Return 0 when VERSION is at least MINIMUM (numeric dotted comparison). Accepts
# an optional leading "v" and ignores a pre-release/build suffix. A value that
# does not start with a digit (empty, or a dist-tag such as "latest") is treated
# as a current/newest release, so feature probes default to "supported".
version_ge() {  # VERSION MINIMUM
  local have="${1#v}" need="${2#v}" i h n
  case "$have" in
    [0-9]*) ;;
    *) return 0 ;;
  esac
  local IFS=.
  local -a have_parts need_parts
  have_parts=($have)
  need_parts=($need)
  for i in 0 1 2; do
    h="${have_parts[$i]:-0}"
    n="${need_parts[$i]:-0}"
    h="${h%%[!0-9]*}"
    n="${n%%[!0-9]*}"
    h="${h:-0}"
    n="${n:-0}"
    h=$((10#$h))
    n=$((10#$n))
    if ((h > n)); then return 0; fi
    if ((h < n)); then return 1; fi
  done
  return 0
}

launcher_error() {
  if [[ -n "$PROGRESS_ACTIVE" ]]; then
    progress_stop
  fi
  echo "$PROG: error: $*" >&2
  return 2
}

# Human-facing tool names for status messages.
tool_display_name() {  # TOOL
  case "$1" in
    claude)   printf '%s\n' "Claude Code" ;;
    codex)    printf '%s\n' "Codex CLI" ;;
    opencode) printf '%s\n' "OpenCode" ;;
    *)        printf '%s\n' "$1" ;;
  esac
}

# Print a short status headline followed by indented detail lines. Callers
# choose the stream: diagnostics/launch notices go to stderr, command results
# (e.g. a server URL) go to stdout.
info_block() {  # HEADLINE DETAIL...
  printf '%s: %s\n' "$PROG" "$1"
  shift
  local line
  for line in "$@"; do
    printf '  %s\n' "$line"
  done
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
PROGRESS_STEP=""
PROGRESS_TOTAL=""

# Number of progress phases for this launch. Three phases always run: tool and
# version, host mounts, git protection. A browser probe and the Docker package
# warm-up are conditional, so the count stays honest for bwrap and for launches
# with the browser disabled.
progress_total_steps() {  # RUNTIME BROWSER_ENABLED PROGRESS_ENABLED
  local total=3
  [[ "$2" == "true" ]] && total=$((total + 1))
  [[ "$1" == "docker" && "$3" == "true" ]] && total=$((total + 1))
  printf '%s\n' "$total"
}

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
  local label="$PROGRESS_MSG"
  if [[ -n "$PROGRESS_TOTAL" && -n "$PROGRESS_STEP" ]]; then
    label="[$PROGRESS_STEP/$PROGRESS_TOTAL] $label"
  fi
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
        printf '\r\033[K%s %s: %s... %ss' "${frames[i]}" "$PROG" "$label" "$((SECONDS - start))" >&2
        i=$(( (i + 1) % ${#frames[@]} ))
        sleep 0.1
      done
    ) &
    PROGRESS_PID=$!
  else
    printf '%s: %s...\n' "$PROG" "$label" >&2
  fi
  return 0
}

# Advance to the next planned phase. PROGRESS_STEP is incremented even when
# progress is disabled so a later enabled phase never starts at the wrong
# number; progress_start is the no-op in that case.
progress_next() {  # MESSAGE
  PROGRESS_STEP=$(( ${PROGRESS_STEP:-0} + 1 ))
  progress_start "$1"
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
  printf '%s: warning: %s\n' "$PROG" "$*" >&2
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

# Print the system-level gitconfig that blocks remote pushes: the config half of
# the defense-in-depth pair (the git-wrapper is the primary layer). It must not
# break reads, so it rewrites **push** URLs only (pushInsteadOf, not insteadOf)
# and routes ssh through git-ssh-wrapper, which rejects git-receive-pack. Used
# by the host backends; the Docker entrypoint sets the same keys with
# `git config --system`. $1 is the sshCommand path (the ssh wrapper).
git_push_block_gitconfig() {  # SSH_COMMAND
  local ssh_command="$1"
  cat <<EOF
[core]
	sshCommand = $ssh_command
[url "https://prohibited.invalid/"]
	pushInsteadOf = https://github.com/
[url "https://prohibited.invalid/"]
	pushInsteadOf = git@github.com:
[url "https://prohibited.invalid/"]
	pushInsteadOf = ssh://git@github.com/
EOF
}

# Resolve the runtime backend setting. CLI --runtime wins, else env > workspace
# > user > default (auto). Validation and availability probing happen in
# select_runtime during launcher_init.
resolve_runtime() {  # CLI_VALUE
  local cli_value="$1" selected
  if [[ -n "$cli_value" ]]; then
    selected="$cli_value"
  else
    selected="$(resolve SANDBOX_RUNTIME .runtime auto)"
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
      # The sandbox pins/mirrors the host CLI version, so an in-container
      # auto-update would silently change the agent mid-session.
      TOOL_ENV_ARGS+=(-e DISABLE_AUTOUPDATER=1)

      if [[ -n "${CLI_CLAUDE_CONFIG_PASSTHROUGH:-}" ]]; then
        CLAUDE_CONFIG_PASSTHROUGH="$CLI_CLAUDE_CONFIG_PASSTHROUGH"
      else
        CLAUDE_CONFIG_PASSTHROUGH="$(resolve CLAUDE_CONFIG_PASSTHROUGH .claude.config_passthrough true)"
      fi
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
      # Codex >= 0.156 supports --no-daemon, and >= 0.157 auto-starts a shared
      # background daemon (with its own self-updater) that would outlive the
      # session and bypass the pinned version. Keep the session private and the
      # startup update check off. Older CLIs reject the flag, so only pass it
      # when the resolved version supports it (an unpinned/latest package
      # does). `codex agents`, `queue`, and explicit `--remote` modes require
      # the shared server and reject --no-daemon, so honor those explicit
      # invocations.
      if version_ge "$version" 0.156.0; then
        local codex_shared=false codex_arg
        for codex_arg in ${TOOL_USER_ARGS[@]+"${TOOL_USER_ARGS[@]}"}; do
          case "$codex_arg" in
            agents|queue|--remote|--remote=*) codex_shared=true ;;
          esac
        done
        if [[ "$codex_shared" != "true" ]]; then
          TOOL_DEFAULT_ARGS+=(--no-daemon)
        fi
        TOOL_DEFAULT_ARGS+=(-c check_for_update_on_startup=false)
      fi

      if [[ -n "${CLI_CODEX_CONFIG_PASSTHROUGH:-}" ]]; then
        CODEX_CONFIG_PASSTHROUGH="$CLI_CODEX_CONFIG_PASSTHROUGH"
      else
        CODEX_CONFIG_PASSTHROUGH="$(resolve CODEX_CONFIG_PASSTHROUGH .codex.config_passthrough true)"
      fi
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
      # The sandbox mirrors/pins the host version; an in-container auto-update
      # would silently change the agent mid-session. v1 and v2 both honor this.
      TOOL_ENV_ARGS+=(-e OPENCODE_DISABLE_AUTOUPDATE=true)

      if [[ -n "${CLI_OPENCODE_CONFIG_PASSTHROUGH:-}" ]]; then
        OPENCODE_CONFIG_PASSTHROUGH="$CLI_OPENCODE_CONFIG_PASSTHROUGH"
      else
        OPENCODE_CONFIG_PASSTHROUGH="$(resolve OPENCODE_CONFIG_PASSTHROUGH .opencode.config_passthrough true)"
      fi
      if [[ -n "${CLI_OPENCODE_DATA_PASSTHROUGH:-}" ]]; then
        OPENCODE_DATA_PASSTHROUGH="$CLI_OPENCODE_DATA_PASSTHROUGH"
      else
        OPENCODE_DATA_PASSTHROUGH="$(resolve OPENCODE_DATA_PASSTHROUGH .opencode.data_passthrough true)"
      fi
      if [[ -n "${CLI_OPENCODE_CACHE_PASSTHROUGH:-}" ]]; then
        OPENCODE_CACHE_PASSTHROUGH="$CLI_OPENCODE_CACHE_PASSTHROUGH"
      else
        OPENCODE_CACHE_PASSTHROUGH="$(resolve OPENCODE_CACHE_PASSTHROUGH .opencode.cache_passthrough true)"
      fi
      if [[ -n "${CLI_OPENCODE_STATE_PASSTHROUGH:-}" ]]; then
        OPENCODE_STATE_PASSTHROUGH="$CLI_OPENCODE_STATE_PASSTHROUGH"
      else
        OPENCODE_STATE_PASSTHROUGH="$(resolve OPENCODE_STATE_PASSTHROUGH .opencode.state_passthrough true)"
      fi
      OPENCODE_CONFIG_DIR="$(resolve OPENCODE_CONFIG_DIR .opencode.config_dir "$HOME/.config/opencode")"
      OPENCODE_DATA_DIR="$(resolve OPENCODE_DATA_DIR .opencode.data_dir "$HOME/.local/share/opencode")"
      OPENCODE_CACHE_DIR="$(resolve OPENCODE_CACHE_DIR .opencode.cache_dir "$HOME/.cache/opencode")"
      OPENCODE_STATE_DIR="$(resolve OPENCODE_STATE_DIR .opencode.state_dir "${XDG_STATE_HOME:-$HOME/.local/state}/opencode")"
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
      # State (locks, prompt-input history, model preference, TUI tabs) is a
      # per-user path like the other three. Sharing it makes a sandbox behave
      # like an ordinary host OpenCode; the mount lands after the bwrap home
      # layer so it also wins under --read-home.
      if [[ "$OPENCODE_STATE_PASSTHROUGH" == "true" && -d "$OPENCODE_STATE_DIR" ]]; then
        TOOL_VOLUME_ARGS+=(-v "$OPENCODE_STATE_DIR:${SANDBOX_HOME}/.local/state/opencode")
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

# Resolve the target workspace and the authoritative config file. Sets and
# exports WORKSPACE_DIR; sets WORKSPACE_CONFIG/USER_CONFIG and their _VALID flags.
resolve_workspace() {
  export WORKSPACE_DIR="${WORKSPACE_ARG:-$(pwd)}"
  if [[ ! -d "$WORKSPACE_DIR" ]]; then
    launcher_error "workspace does not exist or is not a directory: $WORKSPACE_DIR"
    return 2
  fi
  WORKSPACE_DIR="$(cd "$WORKSPACE_DIR" && pwd)" || {
    launcher_error "cannot resolve workspace: $WORKSPACE_DIR"
    return 2
  }
  export WORKSPACE_DIR
  USER_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox/config.yaml"
  WORKSPACE_CONFIG="$WORKSPACE_DIR/.ai-sandbox.yaml"
  WORKSPACE_CONFIG_VALID=false; check_config "$WORKSPACE_CONFIG" && WORKSPACE_CONFIG_VALID=true
  USER_CONFIG_VALID=false;       check_config "$USER_CONFIG"     && USER_CONFIG_VALID=true
  # Load both config files once in this shell; resolve() usually runs inside
  # command substitutions and would otherwise lose a lazily populated cache.
  _config_preload
  return 0
}

# Warn once when a version pin cannot apply to a host-native backend.
warn_ignored_version_pins() {
  local pins=""
  case "$SELECTED_TOOL" in
    claude)   pins="${CLAUDE_VERSION:-}${CLI_TOOL_VERSION:-}" ;;
    codex)    pins="${CODEX_VERSION:-}${CLI_TOOL_VERSION:-}" ;;
    opencode) pins="${OPENCODE_VERSION:-}${CLI_TOOL_VERSION:-}" ;;
  esac
  if [[ -n "$pins" && "$RUNTIME" != docker ]]; then
    warn_msg "version pins are ignored under --runtime $RUNTIME; the host $SELECTED_TOOL is used."
  fi
  return 0
}

# One-time launcher setup shared by both commands. Consumes the CLI_*
# globals set by the entry script's parser. Returns 2 on a bad runtime.
launcher_init() {
  # Startup progress display (env var > workspace config > user config > true).
  # Resolved before the first progress_start so every later prepare-phase step —
  # config resolution, host version detection, mount detection, tool package
  # warm-up — is covered by one progress line instead of apparent silence.
  SANDBOX_PROGRESS="$(resolve SANDBOX_PROGRESS .progress.enabled true)"

  # Generated temp-file placeholders plus the shared exit trap, installed before
  # the first progress_start so ANY exit path (a set -e failure or SIGINT during
  # the prepare phase) stops the spinner and restores the terminal. The rm
  # targets are filled in later; the if-guards keep the trap from changing the
  # exit status when nothing needs cleaning.
  POLICY_FILE=""
  MCP_CONFIG_FILE=""
  SANDBOX_INFO_FILE=""
  SANDBOX_INFO_PATH=""
  SANDBOX_INFO_BRIEF_FILE=""
  SANDBOX_INFO_BRIEF_PATH=""
  SANDBOX_INFO_BRIEF=""
  TOOL_INSTRUCTION_ARGS=()
  SANDBOX_INFO_VOLUME_ARGS=()
  BWRAP_GITCONFIG=""
  BWRAP_SESSION_DIR=""
  SEATBELT_TMP_DIR=""
  SERVE_STARTED=false
  SERVE_STATE_DIR=""
  GENERATED_DIR=""
  trap 'progress_stop; if [[ "$SERVE_STARTED" != true ]]; then if [[ -n "$POLICY_FILE" ]]; then rm -f -- "$POLICY_FILE"; fi; if [[ -n "$MCP_CONFIG_FILE" ]]; then rm -f -- "$MCP_CONFIG_FILE"; fi; if [[ -n "${SANDBOX_INFO_FILE:-}" ]]; then rm -f -- "$SANDBOX_INFO_FILE"; fi; if [[ -n "${SANDBOX_INFO_BRIEF_FILE:-}" ]]; then rm -f -- "$SANDBOX_INFO_BRIEF_FILE"; fi; if [[ -n "${BWRAP_GITCONFIG:-}" ]]; then rm -f -- "$BWRAP_GITCONFIG"; fi; if [[ -n "${SEATBELT_TMP_DIR:-}" ]]; then rm -rf -- "$SEATBELT_TMP_DIR"; fi; if [[ -n "$SERVE_STATE_DIR" ]]; then rmdir -- "$SERVE_STATE_DIR" 2>/dev/null || true; fi; fi' EXIT

  # Resolve the tool name, runtime, and browser toggle before planning the
  # progress steps. These are cheap config lookups; configure_tool (which may
  # probe the host CLI for a version) stays under step 1. resolve_tool must run
  # in the current shell so a bundled @version lands in CLI_TOOL_VERSION.
  resolve_tool "$CLI_TOOL" >/dev/null || return 2
  SELECTED_TOOL="$CLI_RESOLVED_TOOL"
  CONFIGURED_RUNTIME="$(resolve_runtime "$CLI_RUNTIME")"
  PLATFORM="$(host_platform)"
  if [[ "${SANDBOX_RUNTIME_OPTIONAL:-false}" == "true" ]]; then
    # stop/attach do not start a sandbox (attach uses the recorded backend), so
    # an unusable backend must not block cleanup or attaching.
    RUNTIME="$CONFIGURED_RUNTIME"
    [[ "$RUNTIME" == "auto" ]] && RUNTIME=docker
  else
    select_runtime "$CONFIGURED_RUNTIME" || return 2
  fi
  if [[ "$PLATFORM" == macos && "$RUNTIME" == docker ]]; then
    warn_msg "Docker on macOS requires Docker Desktop; host networking is opt-in and cannot bind host IPs, and the browser service is Linux-only."
  fi
  # Browser integration. Resolved here so the progress plan knows whether the
  # reachability probe is part of this launch.
  if [[ -n "${CLI_BROWSER:-}" ]]; then
    SANDBOX_BROWSER_ENABLED="$CLI_BROWSER"
  else
    SANDBOX_BROWSER_ENABLED="$(resolve SANDBOX_BROWSER_ENABLED .browser.enabled false)"
  fi
  if [[ -n "${CLI_BROWSER_MCP_URL:-}" ]]; then
    SANDBOX_BROWSER_MCP_URL="$CLI_BROWSER_MCP_URL"
  else
    SANDBOX_BROWSER_MCP_URL="$(resolve SANDBOX_BROWSER_MCP_URL .browser.mcp_url "http://localhost:8931/mcp")"
  fi

  if [[ "${SERVE_ACTION:-}" == "stop" ]]; then
    # Stop has its own "Stopping ..." progress line; do not flash a startup
    # phase or leave a misleading [1/4] counter active while it runs.
    PROGRESS_STEP=""
    PROGRESS_TOTAL=""
  else
    PROGRESS_STEP=0
    PROGRESS_TOTAL="$(progress_total_steps "$RUNTIME" "$SANDBOX_BROWSER_ENABLED" "$SANDBOX_PROGRESS")"
    progress_next "Checking tool and version"
  fi

  # User identity mirrored into the container.
  # Precedence: env var > workspace config > user config > default.
  export SANDBOX_UID="$(resolve SANDBOX_UID .sandbox.uid "$(id -u)")"
  export SANDBOX_GID="$(resolve SANDBOX_GID .sandbox.gid "$(id -g)")"
  export SANDBOX_USERNAME="$(resolve SANDBOX_USERNAME .sandbox.username "$(id -un)")"
  export SANDBOX_HOME="$(resolve SANDBOX_HOME .sandbox.home "/home/$SANDBOX_USERNAME")"

  configure_tool "$SELECTED_TOOL"
  READ_HOME="$(resolve_read_home "$CLI_READ_HOME")"
  if [[ "$RUNTIME" != bwrap ]]; then
    if [[ "$CLI_READ_HOME" == true ]]; then
      warn_msg "--read-home has no effect with --runtime $RUNTIME (it is ignored)."
    fi
    # The real-home read-through is bwrap-only; do not let a configured value
    # change mount detection or the generated environment note elsewhere.
    READ_HOME=false
  fi
  # Proxy environment passthrough applies to npx and every tool profile.
  SANDBOX_PROXY_ENV_PASSTHROUGH="$(resolve SANDBOX_PROXY_ENV_PASSTHROUGH .proxy.env_passthrough true)"
  configure_proxy_env
  configure_host_settings

  if [[ "${SERVE_ACTION:-}" != "stop" ]]; then
    progress_next "Preparing host mounts"
  fi
  # Extra passthrough mounts: arbitrary host paths mounted into the sandbox on top
  # of the well-known tool-config dirs (e.g. CC Switch's own settings directory),
  # plus auto-detected mounts (git worktree / submodule common git dir, config
  # symlinks that point outside the mounted roots). All launcher-side only; not
  # interpolated by the compose file (built as -v flags).
  # mounts.enabled / SANDBOX_EXTRA_MOUNTS_ENABLED is the master switch for the
  # whole mounts feature (both the manual extra list and auto-detection).
  SANDBOX_EXTRA_MOUNTS="$(resolve_extra_mounts)"
  if [[ -n "${CLI_MOUNTS_ENABLED:-}" ]]; then
      SANDBOX_EXTRA_MOUNTS_ENABLED="$CLI_MOUNTS_ENABLED"
  else
      SANDBOX_EXTRA_MOUNTS_ENABLED="$(resolve SANDBOX_EXTRA_MOUNTS_ENABLED .mounts.enabled true)"
  fi
  if [[ -n "${CLI_AUTO_GIT_WORKTREE:-}" ]]; then
      SANDBOX_AUTO_GIT_WORKTREE="$CLI_AUTO_GIT_WORKTREE"
  else
      SANDBOX_AUTO_GIT_WORKTREE="$(resolve SANDBOX_AUTO_GIT_WORKTREE .mounts.auto.git_worktree true)"
  fi
  configure_extra_mounts
  configure_cli_mounts
  configure_auto_mounts

  # Git identity and host-config passthrough.
  # Not exported: these are consumed only by this launcher to build -e / -v flags
  # for `docker compose run`. The compose file does not interpolate them, so they
  # do NOT belong on the "must be exported" invariant list in docs/development.md.
  if [[ -n "${CLI_GIT_IDENTITY_NAME:-}" ]]; then
      SANDBOX_GIT_IDENTITY_NAME="$CLI_GIT_IDENTITY_NAME"
  else
      SANDBOX_GIT_IDENTITY_NAME="$(resolve SANDBOX_GIT_IDENTITY_NAME .git.identity.name "")"
  fi
  if [[ -n "${CLI_GIT_IDENTITY_EMAIL:-}" ]]; then
      SANDBOX_GIT_IDENTITY_EMAIL="$CLI_GIT_IDENTITY_EMAIL"
  else
      SANDBOX_GIT_IDENTITY_EMAIL="$(resolve SANDBOX_GIT_IDENTITY_EMAIL .git.identity.email "")"
  fi
  if [[ -n "${CLI_GIT_HOST_CONFIG_PASSTHROUGH:-}" ]]; then
      SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH="$CLI_GIT_HOST_CONFIG_PASSTHROUGH"
  else
      SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH="$(resolve SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH .git.host_config_passthrough true)"
  fi

  # Cleanup toggle. When false, the cleanup container does not run.
  # Precedence: env var > workspace config > user config > default (true).
  SANDBOX_CLEANUP="$(resolve SANDBOX_CLEANUP .sandbox.cleanup true)"

  # Per-user project name keeps containers and volumes isolated on multi-user machines.
  # Each user gets their own container and their own ai-agent-home volume.
  COMPOSE_PROJECT="ai-sandbox-${SANDBOX_UID}"
  return 0
}

# Escape a value for a JSON string (paths are normally plain, but HOME/TMPDIR
# can contain quotes or backslashes).
sandbox_info_json_escape() {  # VALUE
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '%s' "$value"
}

# Escape a value for a TOML double-quoted string (used by Codex's -c).
sandbox_info_toml_escape() {  # VALUE
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '%s' "$value"
}

# Print the generated sandbox environment note (backend-specific).
sandbox_info_write() {
  local tool_mounts="" extra_mounts="" spec i layer="" browser_text=""
  local home_text="" tmp_text="" readonly_text="" git_text="" secrets_text=""
  local host rest cont flags
  for ((i=0; i<${#TOOL_VOLUME_ARGS[@]}; i+=2)); do
    [[ "${TOOL_VOLUME_ARGS[i]:-}" == "-v" ]] || continue
    spec="${TOOL_VOLUME_ARGS[i+1]:-}"
    host="${spec%%:*}"; rest="${spec#*:}"; cont=""; flags=""
    if [[ "$rest" == *:* ]]; then cont="${rest%%:*}"; flags="${rest#*:}"
    elif [[ "$rest" == "ro" || "$rest" == "rw" ]]; then cont="$host"; flags="$rest"
    else cont="$rest"; fi
    case "$RUNTIME" in
      bwrap)    tool_mounts+="- $host -> $(bwrap_rewrite_cont_path "$cont")"$'\n' ;;
      seatbelt) tool_mounts+="- $host (host path)"$'\n' ;;
      *)        tool_mounts+="- $spec"$'\n' ;;
    esac
  done
  for ((i=0; i<${#EXTRA_MOUNT_VOLUME_ARGS[@]}; i+=2)); do
    [[ "${EXTRA_MOUNT_VOLUME_ARGS[i]:-}" == "-v" ]] || continue
    spec="${EXTRA_MOUNT_VOLUME_ARGS[i+1]:-}"
    host="${spec%%:*}"; rest="${spec#*:}"; cont=""; flags=""
    if [[ "$rest" == *:* ]]; then cont="${rest%%:*}"; flags="${rest#*:}"
    elif [[ "$rest" == "ro" || "$rest" == "rw" ]]; then cont="$host"; flags="$rest"
    else cont="$rest"; fi
    case "$RUNTIME" in
      bwrap)    extra_mounts+="- $host -> $(bwrap_rewrite_cont_path "$cont")"$'\n' ;;
      seatbelt) extra_mounts+="- $host (host path)"$'\n' ;;
      *)        extra_mounts+="- $spec"$'\n' ;;
    esac
  done
  if [[ "$RUNTIME" == bwrap ]]; then
    layer="$(bwrap_home_layer_path 2>/dev/null || true)"
  fi
  case "$RUNTIME" in
    docker)
      home_text="Docker container: \$HOME is the persistent per-UID ai-agent-home volume at $SANDBOX_HOME."
      tmp_text="/tmp and the rest of the container filesystem (writable; discarded when the container exits)"
      readonly_text="- The real host home is not mounted."
      git_text="- Git config binds are read-only."
      secrets_text="- Secret paths (~/.ssh, ~/.aws, ~/.gnupg, ~/.config/gh, ~/.netrc, ~/.docker) are absent unless you mount them explicitly."
      ;;
    bwrap)
      if [[ "$READ_HOME" == "true" ]]; then
        home_text="bwrap user namespace on the host: \$HOME is a per-session writable overlay over the read-only real home; session writes are scratch and discarded at exit (a layer that captured writes is kept for inspection and its path printed; an empty one is removed), while the persistent per-workspace layer is at ${layer:-<state>/ai-sandbox/runtime/bwrap/<hash>/home}. Exception: the explicitly shared OpenCode state directory persists on the host when state passthrough is on. Do not modify the raw session layer."
      else
        home_text="bwrap user namespace on the host: \$HOME is the private per-workspace layer at ${layer:-<state>/ai-sandbox/runtime/bwrap/<hash>/home}; the real host home is not readable."
      fi
      tmp_text="/tmp (private tmpfs)"
      readonly_text="- The system toolchain and /etc are read-only bind mounts from the host."
      git_text="- Git config binds are read-only."
      secrets_text="- Secret paths are masked: ~/.ssh, ~/.aws, ~/.gnupg, ~/.config/gh, ~/.netrc, ~/.docker, plus any configured deny list."
      ;;
    seatbelt)
      home_text="Seatbelt on macOS: HOME is the real home."
      tmp_text="\$TMPDIR and /private/tmp"
      readonly_text="- Reads are open except the denied secrets below; writes outside the listed paths are denied by the Seatbelt profile."
      git_text="- The real host git config is readable; writes to it are denied."
      secrets_text="- Secret paths are read- and write-denied: ~/.ssh, ~/.aws, ~/.gnupg, ~/.config/gh, ~/.netrc, ~/.docker, plus any configured deny list."
      ;;
  esac
  if [[ "$SANDBOX_BROWSER_ENABLED" == "true" ]]; then
    browser_text="Browser automation: enabled (PLAYWRIGHT_MCP_URL=$SANDBOX_BROWSER_MCP_URL)."
  else
    browser_text="Browser automation: disabled."
  fi
  cat <<EOF
# ai-sandbox environment

You are running inside **ai-sandbox**, backend: **$RUNTIME**, tool: **$SELECTED_TOOL**.
Workspace: $WORKSPACE_DIR
This file is generated for this run. Do not edit it.

$home_text

## Writable paths
- Workspace: $WORKSPACE_DIR (read-write)
- $tmp_text
- Tool config/data/cache/state mounts (host -> sandbox):
${tool_mounts}
- Extra/auto mounts:
${extra_mounts}

(Docker entries are HOST:SANDBOX_PATH; bwrap shows HOST -> in-sandbox path; Seatbelt exposes the host path.)

## Read-only / denied
$readonly_text
$git_text
$secrets_text

## Git
- Remote pushes are blocked by the git wrapper (policy preset: $SANDBOX_GIT_PRESET). Use the provided git wrapper; do not bypass or reconfigure it.

## Network
- Host network is shared; there is no network isolation inside the sandbox.

$browser_text

## Rules
- Do not try to escape, disable, or reconfigure the sandbox or its wrappers.
- Writes outside the listed paths will fail or be discarded.
- If you need another host path, ask the human to relaunch with --mount HOST[:SANDBOX_PATH[:rw]].
EOF
}

# Short instruction sentence injected into the agent's developer/system context.
# The full note stays on disk and is read only when the agent needs it.
sandbox_info_brief() {
  printf 'You are running inside ai-sandbox (backend: %s). Read %s when needed for the writable paths, mounts, git policy, and rules. Writes outside those paths fail or are discarded; do not disable the sandbox. For another host path, ask the human to relaunch with --mount.' \
    "$RUNTIME" "$SANDBOX_INFO_PATH"
}

# Generate the per-run environment note and a short brief, then wire them into
# the selected tool:
# - the note is bound/placed at a fixed path (Docker/bwrap) or the real path
#   (Seatbelt); the brief embeds that path;
# - the brief is injected additively into the tool's
#   own instruction channel, so the full note is read on demand:
#   Claude --append-system-prompt, Codex -c developer_instructions (skipped
#   when the user already sets it), OpenCode an inline instructions entry
#   pointing at the brief file (skipped when Seatbelt inherits a host value).
sandbox_info_prepare() {
  [[ -n "${RUNTIME:-}" ]] || return 0
  local dir path brief_path note_file brief_file
  case "$RUNTIME" in
    docker)
      path=/etc/ai-sandbox/environment.md
      brief_path=/etc/ai-sandbox/environment-brief.md
      ;;
    bwrap)
      path=/run/ai-sandbox/environment.md
      brief_path=/run/ai-sandbox/environment-brief.md
      ;;
    seatbelt)
      path=""
      brief_path=""
      ;;
    *) return 0 ;;
  esac
  if [[ -n "${GENERATED_DIR:-}" ]]; then
    dir="$GENERATED_DIR"
  else
    dir="${TMPDIR:-/tmp}"
  fi
  SANDBOX_INFO_FILE="$(mktemp "$dir/ai-sandbox-info.XXXXXX")" || {
    launcher_error "cannot create the sandbox environment note under $dir"
    return 1
  }
  SANDBOX_INFO_BRIEF_FILE="$(mktemp "$dir/ai-sandbox-brief.XXXXXX")" || {
    rm -f -- "$SANDBOX_INFO_FILE"
    SANDBOX_INFO_FILE=""
    launcher_error "cannot create the sandbox environment brief under $dir"
    return 1
  }
  note_file="$SANDBOX_INFO_FILE"
  brief_file="$SANDBOX_INFO_BRIEF_FILE"
  [[ "$RUNTIME" == seatbelt ]] && { path="$note_file"; brief_path="$brief_file"; }
  SANDBOX_INFO_PATH="$path"
  SANDBOX_INFO_BRIEF_PATH="$brief_path"
  sandbox_info_write > "$note_file" || {
    rm -f -- "$note_file" "$brief_file"
    SANDBOX_INFO_FILE=""; SANDBOX_INFO_BRIEF_FILE=""
    launcher_error "cannot write the sandbox environment note under $note_file"
    return 1
  }
  SANDBOX_INFO_BRIEF="$(sandbox_info_brief)"
  printf '%s\n' "$SANDBOX_INFO_BRIEF" > "$brief_file" || {
    rm -f -- "$note_file" "$brief_file"
    SANDBOX_INFO_FILE=""; SANDBOX_INFO_BRIEF_FILE=""
    launcher_error "cannot write the sandbox environment brief under $brief_file"
    return 1
  }
  # Neither file is secret and both must stay readable when sandbox.uid differs.
  chmod 444 "$note_file" "$brief_file" 2>/dev/null || true
  TOOL_INSTRUCTION_ARGS=()
  SANDBOX_INFO_VOLUME_ARGS=()
  if [[ "$RUNTIME" == docker ]]; then
    SANDBOX_INFO_VOLUME_ARGS=(-v "$note_file:/etc/ai-sandbox/environment.md:ro")
    [[ "$SELECTED_TOOL" == opencode ]] &&
      SANDBOX_INFO_VOLUME_ARGS+=(-v "$brief_file:/etc/ai-sandbox/environment-brief.md:ro")
  fi
  case "$SELECTED_TOOL" in
    claude)
      TOOL_INSTRUCTION_ARGS=(--append-system-prompt "$SANDBOX_INFO_BRIEF")
      ;;
    codex)
      if [[ -f "${CODEX_HOME:-$HOME/.codex}/config.toml" ]] &&
         grep -qE '^[[:space:]]*developer_instructions[[:space:]]*=' "${CODEX_HOME:-$HOME/.codex}/config.toml"; then
        warn_msg "Codex config already defines developer_instructions; the sandbox note is at $SANDBOX_INFO_PATH but was not added as a developer message."
      else
        TOOL_INSTRUCTION_ARGS=(-c "developer_instructions=\"$(sandbox_info_toml_escape "$SANDBOX_INFO_BRIEF")\"")
      fi
      ;;
    opencode)
      if [[ "$RUNTIME" == seatbelt && -n "${OPENCODE_CONFIG_CONTENT:-}" ]]; then
        warn_msg "OPENCODE_CONFIG_CONTENT is set; the sandbox note is at $SANDBOX_INFO_PATH but was not added to OpenCode's instructions."
      else
        TOOL_ENV_ARGS+=(-e "OPENCODE_CONFIG_CONTENT={\"instructions\":[\"$(sandbox_info_json_escape "$SANDBOX_INFO_BRIEF_PATH")\"]}")
      fi
      ;;
  esac
  return 0
}

# Per-run generated files and environment: git host-config mounts +
# identity env, git policy/preset, browser MCP config, and the npx warm-up.
# GENERATED_DIR (empty => mktemp, set => that dir) replaces the old serve
# branching; SERVE_REUSE skips regenerating the policy when reusing a server.
launcher_prepare_run() {
progress_next "Preparing git protection"

# Git config inheritance: bind-mount host ~/.gitconfig and ~/.config/git/
# read-only when they exist AND host_config_passthrough is true, so the selected agent
# uses the host user's git identity. Conditional mounting avoids Docker
# creating empty stub dirs on the host.
GIT_VOLUME_ARGS=()
if [[ "$SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH" == "true" ]]; then
    if [[ -f "$HOME/.gitconfig" ]]; then
        GIT_VOLUME_ARGS+=(-v "$HOME/.gitconfig:${SANDBOX_HOME}/.gitconfig:ro")
    fi
    if [[ -d "$HOME/.config/git" ]]; then
        GIT_VOLUME_ARGS+=(-v "$HOME/.config/git:${SANDBOX_HOME}/.config/git:ro")
    fi
fi

# Git identity overrides: passed as -e flags so they only appear when set.
# Listing them in docker-compose.yml environment: would leak host GIT_AUTHOR_*
# into the container when config doesn't set them - the opposite of what we want.
GIT_ENV_ARGS=()
if [[ -n "$SANDBOX_GIT_IDENTITY_NAME" ]]; then
    GIT_ENV_ARGS+=(-e GIT_AUTHOR_NAME="$SANDBOX_GIT_IDENTITY_NAME")
    GIT_ENV_ARGS+=(-e GIT_COMMITTER_NAME="$SANDBOX_GIT_IDENTITY_NAME")
fi
if [[ -n "$SANDBOX_GIT_IDENTITY_EMAIL" ]]; then
    GIT_ENV_ARGS+=(-e GIT_AUTHOR_EMAIL="$SANDBOX_GIT_IDENTITY_EMAIL")
    GIT_ENV_ARGS+=(-e GIT_COMMITTER_EMAIL="$SANDBOX_GIT_IDENTITY_EMAIL")
fi

# Git operation policy: user-defined allow/block regex lists that patch the
# default wrapper policy. Passed into the container as a generated file
# mounted at /etc/ai-sandbox/git-policy.conf. Repeatable CLI --git-allow /
# --git-block rules append to the env/config lists.
SANDBOX_GIT_POLICY_ALLOW="$(resolve_list SANDBOX_GIT_POLICY_ALLOW .git.policy.allow)"
local _cli_rule
if [[ -n "${CLI_GIT_ALLOW[*]:-}" ]]; then
    for _cli_rule in "${CLI_GIT_ALLOW[@]}"; do
        [[ -n "$SANDBOX_GIT_POLICY_ALLOW" ]] && SANDBOX_GIT_POLICY_ALLOW+=$'\n'
        SANDBOX_GIT_POLICY_ALLOW+="$_cli_rule"
    done
fi
SANDBOX_GIT_POLICY_BLOCK="$(resolve_list SANDBOX_GIT_POLICY_BLOCK .git.policy.block)"
if [[ -n "${CLI_GIT_BLOCK[*]:-}" ]]; then
    for _cli_rule in "${CLI_GIT_BLOCK[@]}"; do
        [[ -n "$SANDBOX_GIT_POLICY_BLOCK" ]] && SANDBOX_GIT_POLICY_BLOCK+=$'\n'
        SANDBOX_GIT_POLICY_BLOCK+="$_cli_rule"
    done
fi

# Git local-override mode: when true, the wrapper blocks only git push
# and ignores the user policy file. CLI flag > env > config > default.
SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS="$(resolve_allow_local "$CLI_ALLOW_LOCAL_GIT")"

# Git policy preset: the named set of relaxations the wrapper applies on top
# of its strict baseline. CLI flag > env > config > default (daily).
SANDBOX_GIT_PRESET="$(resolve_git_preset "$CLI_GIT_PRESET")"

GIT_POLICY_VOLUME_ARGS=()
if [[ "${SERVE_REUSE:-false}" != true && ( -n "$SANDBOX_GIT_POLICY_ALLOW" || -n "$SANDBOX_GIT_POLICY_BLOCK" ) ]]; then
    if [[ -n "$GENERATED_DIR" ]]; then
        POLICY_FILE="$(mktemp "$GENERATED_DIR/policy.XXXXXX")"
    else
        POLICY_FILE="$(mktemp "${TMPDIR:-/tmp}/ai-sandbox-policy.XXXXXX")"
    fi
    {
        echo "[allow]"
        printf '%s\n' "$SANDBOX_GIT_POLICY_ALLOW"
        echo "[block]"
        printf '%s\n' "$SANDBOX_GIT_POLICY_BLOCK"
    } > "$POLICY_FILE"
    GIT_POLICY_VOLUME_ARGS+=(-v "$POLICY_FILE:/etc/ai-sandbox/git-policy.conf:ro")
fi

# Git local-override env var: passed into the container only when true.
# The preset is always passed (the wrapper defaults to daily otherwise, but
# being explicit keeps the launcher's config the single source of truth).
GIT_MODE_ENV_ARGS=()
if [[ "$SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS" == "true" ]]; then
    GIT_MODE_ENV_ARGS+=(-e SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS=true)
fi
GIT_MODE_ENV_ARGS+=(-e SANDBOX_GIT_PRESET="$SANDBOX_GIT_PRESET")

# Warn when local-override is on but user policy lists are also set (they'll be ignored).
if [[ "$SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS" == "true" && \
      ( -n "$SANDBOX_GIT_POLICY_ALLOW" || -n "$SANDBOX_GIT_POLICY_BLOCK" ) ]]; then
    warn_msg "git.allow_local_operations is enabled; git.policy.allow/block rules will be ignored."
fi

# --- Host-side browser service (Playwright MCP) ---
# When enabled, the sandboxed agent can drive a browser that runs ON THE HOST
# (visible to the user) by connecting to a remote HTTP MCP server started by a
# systemd user service). Host networking makes
# the host-bound endpoint reachable from inside. The URL must use the
# `localhost` hostname: the playwright-mcp HTTP transport validates the Host
# header against the bound address normalized to localhost, and rejects
# `127.0.0.1` requests with 403. The launcher hands
# the agent the URL via PLAYWRIGHT_MCP_URL and, for Claude, registers the server
# through a generated read-only --mcp-config file.
# Launcher-side only: not exported, not interpolated by the compose file.
# SANDBOX_BROWSER_ENABLED / SANDBOX_BROWSER_MCP_URL were resolved in
# launcher_init so the progress plan could count the probe.

BROWSER_ENV_ARGS=()
BROWSER_VOLUME_ARGS=()
if [[ "$SANDBOX_BROWSER_ENABLED" == "true" ]]; then
    progress_next "Checking browser service"
    BROWSER_ENV_ARGS+=(-e PLAYWRIGHT_MCP_URL="$SANDBOX_BROWSER_MCP_URL")
    if [[ -n "$GENERATED_DIR" ]]; then
        MCP_CONFIG_FILE="$(mktemp "$GENERATED_DIR/mcp.XXXXXX")"
    else
        MCP_CONFIG_FILE="$(mktemp "${TMPDIR:-/tmp}/ai-sandbox-mcp.XXXXXX")"
    fi
    cat > "$MCP_CONFIG_FILE" <<EOF
{
  "mcpServers": {
    "playwright": {
      "type": "http",
      "url": "$SANDBOX_BROWSER_MCP_URL",
      "headers": {}
    }
  }
}
EOF
    # Mounted read-only at a fixed path inside the container (the contract
    # between the launcher and the agent config).
    BROWSER_VOLUME_ARGS+=(-v "$MCP_CONFIG_FILE:/etc/ai-sandbox/mcp-config.json:ro")
    if [[ "$SELECTED_TOOL" == claude ]]; then
        TOOL_DEFAULT_ARGS+=(--mcp-config /etc/ai-sandbox/mcp-config.json)
    fi
    # Hint how to start the on-host browser service when it is not reachable.
    if ! browser_endpoint_reachable "$SANDBOX_BROWSER_MCP_URL"; then
        warn_msg "browser MCP endpoint $SANDBOX_BROWSER_MCP_URL is not reachable."
        warn_msg "to use the on-host browser:"
        if [[ "${PLATFORM:-linux}" == macos ]]; then
            warn_msg "  start a Playwright MCP HTTP server on the host (see README) and point browser.mcp_url at it"
        else
            warn_msg "  systemctl --user enable --now ai-sandbox-playwright"
        fi
    fi
fi

# Generate the sandbox environment note and inject it into the selected tool.
# serve attach reuses the running server's instructions and does not start a
# new agent, so it does not regenerate the note.
if [[ -z "${SERVE_ACTION:-}" || "${SERVE_ACTION}" == "start" ]]; then
  sandbox_info_prepare || return 1
fi

# Cache warm-up: fetch the selected tool package non-interactively so the
# (potentially slow) npx download happens before the interactive run. The npx
# cache lives in the persistent ai-agent-home volume, so the interactive run
# starts from cache.
# Best-effort: a failed warm-up (e.g. offline) is ignored; the error surfaces
# again in the interactive run exactly as it would have before. Skipped when
# progress is disabled (SANDBOX_PROGRESS=false restores the legacy behavior).
if [[ "$RUNTIME" == docker && "$SANDBOX_PROGRESS" == "true" ]]; then
  progress_next "Preparing $(tool_display_name "$SELECTED_TOOL") (first launch may download it)"
  local warm_output warm_rc=0
  warm_output="$(docker_compose_run \
    --rm \
    -T \
    -e HOME="${SANDBOX_HOME}" \
    -e NPM_CONFIG_LOGLEVEL=info \
    "${PROXY_ENV_ARGS[@]}" \
    "${HOST_SETTINGS_ENV_ARGS[@]}" \
    "${HOST_SETTINGS_VOLUME_ARGS[@]}" \
    ai-agent \
    npx --yes "$TOOL_PACKAGE" --version 2>&1)" || warm_rc=$?
  # An interrupted warm-up (SIGINT, docker reports 130) must abort the launch
  # instead of falling through to the interactive session.
  if (( warm_rc == 130 )); then
    progress_stop
    return 130
  fi
  progress_stop
  if (( warm_rc != 0 )); then
    warn_msg "could not prepare $(tool_display_name "$SELECTED_TOOL") ($TOOL_PACKAGE) in advance (exit $warm_rc); the interactive launch will retry."
    [[ -n "$warm_output" ]] && printf '%s\n' "$warm_output" >&2
  fi
  if [[ -z "$GENERATED_DIR" ]]; then
    info_block "Launching $(tool_display_name "$SELECTED_TOOL")" \
      "Sandbox:   Docker" \
      "Workspace: $WORKSPACE_DIR" >&2
  fi
fi
  return 0
}
