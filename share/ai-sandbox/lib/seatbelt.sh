#!/usr/bin/env bash
# macOS Seatbelt backend: SBPL profile generation, command assembly, and the
# host-tool launch. Sourced by both entry scripts. See docs/tradeoffs.md.

# Pinned system binary (Codex/Anthropic precedent: never resolve from PATH).
# SEATBELT_EXEC is a test-only override, documented in docs/development.md.
SEATBELT_EXEC="${SEATBELT_EXEC:-/usr/bin/sandbox-exec}"

# Quote a path for SBPL.
seatbelt_sbpl_quote() {  # STR
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '"%s"' "$s"
}

# Quote a literal path for use inside an SBPL #"..." regex.
seatbelt_regex_quote() {  # STR
  local s="$1" out="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in
      '\'|'.'|'+'|'*'|'?'|'('|')'|'['|']'|'{'|'}'|'^'|'$'|'|'|'"') out+="\\$c" ;;
      *) out+="$c" ;;
    esac
  done
  printf '%s' "$out"
}

# Reject paths SBPL cannot represent safely (any ASCII control byte).
# Match on the character class instead of decoding each character's code:
# bash 3.2's `printf '%d' "'$c"` reads only the first byte of a multibyte
# character and signs it, so every UTF-8 character looked like a control byte.
_seatbelt_check_path() {  # PATH
  case "$1" in
    *[[:cntrl:]]*)
      launcher_error "cannot represent a path containing a control character in the Seatbelt profile: $1"
      return 1
      ;;
  esac
  return 0
}

# Add one configured/built-in deny. Missing paths are skipped; the resolved
# target is used so symlinked secrets are covered.
seatbelt_deny_add() {  # PATH
  local p existing
  _seatbelt_check_path "$1" || return 1
  p="$(host_canonicalize_path "$(expand_home "$1")")"
  [[ -e "$p" ]] || return 0
  for existing in "${SEATBELT_DENY_PATHS[@]}"; do
    [[ "$existing" == "$p" ]] && return 0
  done
  SEATBELT_DENY_PATHS+=("$p")
  return 0
}

# Populate the effective deny list: built-ins plus seatbelt.deny. Built-ins are
# resolved here (not at source time) so they follow the effective HOME.
seatbelt_collect_denies() {
  SEATBELT_DENY_PATHS=()
  local entry
  for entry in \
    "$HOME/.ssh" "$HOME/.aws" "$HOME/.gnupg" "$HOME/.config/gh" "$HOME/.netrc" "$HOME/.docker"; do
    seatbelt_deny_add "$entry" || return 1
  done
  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    seatbelt_deny_add "$entry" || return 1
  done <<< "${SANDBOX_SEATBELT_DENY:-}"
  return 0
}

# Always-writable roots: workspace and the temporary directories.
_seatbelt_add_builtin_write_roots() {
  local tmp="${TMPDIR:-/private/tmp}"
  [[ "$tmp" == */ && "$tmp" != "/" ]] && tmp="${tmp%/}"
  _grant_add_dir "$(host_canonicalize_path "$WORKSPACE_DIR")"
  _grant_add_dir "$(host_canonicalize_path "$tmp")"
  _grant_add_dir "$(host_canonicalize_path /private/tmp)"
}

# Collect writable roots from the -v specification arrays plus the built-ins.
seatbelt_collect_grants() {  # ARGS...
  host_write_grants "$@"
  _seatbelt_add_builtin_write_roots
  SEATBELT_WRITE_DIRS=("${GRANT_WRITE_DIRS[@]}")
  SEATBELT_WRITE_FILES=("${GRANT_WRITE_FILES[@]}")
  seatbelt_grant_android_paths
  return 0
}

_seatbelt_add_dir() {  # PATH
  local existing
  for existing in "${SEATBELT_WRITE_DIRS[@]}"; do
    [[ "$existing" == "$1" ]] && return 0
  done
  SEATBELT_WRITE_DIRS+=("$1")
}

_seatbelt_add_file() {  # PATH
  local existing
  for existing in "${SEATBELT_WRITE_FILES[@]}"; do
    [[ "$existing" == "$1" ]] && return 0
  done
  SEATBELT_WRITE_FILES+=("$1")
}

# Grant the configured tool config/data/cache paths even when they do not exist
# yet: on a fresh macOS account the tool must be able to create its own config.
# The *_PASSTHROUGH/…_DIR/…_FILE globals are set by configure_tool for the
# selected tool only; an unset tool simply contributes nothing. OpenCode's
# state directory has no container-side mount to translate, so it is granted
# here for Seatbelt only.
seatbelt_grant_configured_tool_paths() {
  local p
  if [[ "${CLAUDE_CONFIG_PASSTHROUGH:-}" == "true" ]]; then
    [[ -n "${CLAUDE_CONFIG_DIR:-}" ]] &&
      _seatbelt_add_dir "$(host_canonicalize_path "$CLAUDE_CONFIG_DIR")"
    [[ -n "${CLAUDE_CONFIG_FILE:-}" ]] &&
      _seatbelt_add_file "$(host_canonicalize_path "$CLAUDE_CONFIG_FILE")"
  fi
  if [[ "${CODEX_CONFIG_PASSTHROUGH:-}" == "true" && -n "${CODEX_CONFIG_DIR:-}" ]]; then
    _seatbelt_add_dir "$(host_canonicalize_path "$CODEX_CONFIG_DIR")"
  fi
  if [[ "${OPENCODE_CONFIG_PASSTHROUGH:-}" == "true" && -n "${OPENCODE_CONFIG_DIR:-}" ]]; then
    _seatbelt_add_dir "$(host_canonicalize_path "$OPENCODE_CONFIG_DIR")"
  fi
  if [[ "${OPENCODE_DATA_PASSTHROUGH:-}" == "true" && -n "${OPENCODE_DATA_DIR:-}" ]]; then
    _seatbelt_add_dir "$(host_canonicalize_path "$OPENCODE_DATA_DIR")"
  fi
  if [[ "${OPENCODE_CACHE_PASSTHROUGH:-}" == "true" && -n "${OPENCODE_CACHE_DIR:-}" ]]; then
    _seatbelt_add_dir "$(host_canonicalize_path "$OPENCODE_CACHE_DIR")"
  fi
  # OpenCode keeps its per-user locks and prompt-input history in
  # ${XDG_STATE_HOME:-$HOME/.local/state}/opencode and aborts on startup when it
  # cannot create the lock directory. The host tool runs with the real home, so
  # grant the state directory; there is no home layer to skip and no mount to
  # remove, so the grant applies whether or not state_passthrough is enabled
  # (that toggle only controls the bwrap/docker mount).
  if [[ "${SELECTED_TOOL:-}" == "opencode" ]]; then
    _seatbelt_add_dir \
      "$(host_canonicalize_path "${OPENCODE_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/opencode}")"
  fi
  return 0
}

# Android tooling writes beyond the three mounted leaves: Gradle uses its user
# home for native libraries, daemon/worker state, toolchain JDKs, notifications,
# and temp files, and the macOS emulator stages temp files under
# ~/Library/Caches/TemporaryItems. Grant the whole Gradle home plus that temp
# dir. ~/.android and ~/.konan are granted even when absent so a first build can
# create them. Gate on a host where Android tooling was detected so a plain
# macOS machine does not get these writes; mode ro deliberately grants none.
#
# The emulator console auth token is a file in the real home. Reads are open, so
# a sandboxed emulator can read whatever token the host wrote; grant it as a
# literal so it can also create the file on first use and rewrite a rotated
# token, exactly like the running host emulator does.
seatbelt_grant_android_paths() {
  [[ "${ANDROID_PRESENT:-false}" == "true" ]] || return 0
  [[ "${ANDROID_MODE:-}" == "rw" ]] || return 0
  local p token
  for p in "$HOME/.android" "$HOME/.gradle" "$HOME/.konan" \
           "$HOME/Library/Caches/TemporaryItems"; do
    _seatbelt_add_dir "$(host_canonicalize_path "$p")"
  done
  token="$(_android_console_token_path)" || token=""
  [[ -n "$token" ]] && _seatbelt_add_file "$(host_canonicalize_path "$token")"
  return 0
}

# Write the complete profile: static base + generated overlay.
seatbelt_generate_profile() {  # OUT
  local out="$1" base="$SANDBOX_COMPOSE_DIR/seatbelt/base.sbpl" d f
  [[ -f "$base" ]] ||
    { launcher_error "Seatbelt base profile not found at $base; set AI_SANDBOX_DIR to a complete install directory"; return 1; }
  {
    cat "$base"
    printf '\n; --- generated by ai-sandbox ---\n'
    printf '(allow file-read* file-test-existence)\n'
    printf '(allow file-read-metadata)\n'
    printf '\n; File write\n'
    printf '(allow file-write*\n'
    for d in "${SEATBELT_WRITE_DIRS[@]}"; do
      _seatbelt_check_path "$d" || return 1
      printf '  (subpath %s)\n' "$(seatbelt_sbpl_quote "$d")"
    done
    for f in "${SEATBELT_WRITE_FILES[@]}"; do
      _seatbelt_check_path "$f" || return 1
      printf '  (literal %s)\n' "$(seatbelt_sbpl_quote "$f")"
      printf '  (regex #"^%s\\.[^/]+$")\n' "$(seatbelt_regex_quote "$f")"
    done
    printf ')\n'
    printf '\n; Secret denies (must stay last: Seatbelt is last-match-wins)\n'
    for d in "${SEATBELT_DENY_PATHS[@]}"; do
      printf '(deny file-read* (subpath %s))\n' "$(seatbelt_sbpl_quote "$d")"
      printf '(deny file-write* (subpath %s))\n' "$(seatbelt_sbpl_quote "$d")"
      printf '(deny file-write-unlink (subpath %s))\n' "$(seatbelt_sbpl_quote "$d")"
    done
  } > "$out" || { launcher_error "failed to write the Seatbelt profile to $out"; return 1; }
  chmod 600 "$out" 2>/dev/null || true
  return 0
}

# Install the git wrapper (and the ssh wrapper it hands to git) into a
# generated bin dir and write the push-blocking system gitconfig (the Seatbelt
# analogue of the bwrap rebind).
seatbelt_prepare_git() {
  [[ -n "${SEATBELT_GENERATED_DIR:-}" ]] || { seatbelt_prepare_generated_dir || return 1; }
  local bin="$SEATBELT_GENERATED_DIR/bin" real_git
  local git_wrapper="$SANDBOX_COMPOSE_DIR/git-wrapper"
  local ssh_wrapper="$SANDBOX_COMPOSE_DIR/git-ssh-wrapper"
  [[ -f "$git_wrapper" && -f "$ssh_wrapper" ]] ||
    { launcher_error "git wrappers not found under $SANDBOX_COMPOSE_DIR"; return 1; }
  mkdir -p "$bin" || { launcher_error "cannot create $bin"; return 1; }
  cp "$git_wrapper" "$bin/git" &&
    chmod 755 "$bin/git" &&
    cp "$ssh_wrapper" "$bin/ai-sandbox-ssh" &&
    chmod 755 "$bin/ai-sandbox-ssh" ||
    { launcher_error "cannot install the git wrappers into $bin"; return 1; }
  real_git="$(command -v git 2>/dev/null)" || real_git=""
  if [[ -z "$real_git" || "$real_git" == "$SANDBOX_COMPOSE_DIR/git-wrapper" ]]; then
    [[ -x /usr/bin/git ]] && real_git=/usr/bin/git
  fi
  [[ -n "$real_git" ]] || { launcher_error "git is not installed on the host; --runtime seatbelt uses the host git"; return 1; }
  SEATBELT_REAL_GIT="$real_git"
  SEATBELT_GITCONFIG="$SEATBELT_GENERATED_DIR/gitconfig"
  git_push_block_gitconfig "$bin/ai-sandbox-ssh" > "$SEATBELT_GITCONFIG" ||
    { launcher_error "cannot write $SEATBELT_GITCONFIG"; return 1; }
  chmod 644 "$SEATBELT_GITCONFIG"
  return 0
}

# Append a KEY=VALUE assignment (last one wins at export time).
seatbelt_env_add() {  # KEY VALUE
  SEATBELT_ENV_ASSIGNMENTS+=("$1=$2")
}

# Translate -e specs into child-only environment assignments.
seatbelt_env_from_specs() {  # ARGS...
  local arg kv
  while (($#)); do
    arg="$1"
    if [[ "$arg" == "-e" ]]; then
      shift
      kv="$1"
      [[ -n "$kv" ]] && SEATBELT_ENV_ASSIGNMENTS+=("$kv")
    fi
    shift
  done
}

# Base sandbox environment. HOME stays the real home; the host environment is
# inherited (documented difference from Docker/bwrap).
seatbelt_prepare_env() {
  SEATBELT_ENV_ASSIGNMENTS=()
  seatbelt_env_add IS_SANDBOX 1
  [[ -n "${SEATBELT_GITCONFIG:-}" ]] && seatbelt_env_add GIT_CONFIG_SYSTEM "$SEATBELT_GITCONFIG"
  [[ -n "${POLICY_FILE:-}" ]] && seatbelt_env_add GIT_POLICY_FILE "$POLICY_FILE"
  [[ -n "${SEATBELT_REAL_GIT:-}" ]] && seatbelt_env_add REAL_GIT "$SEATBELT_REAL_GIT"
  if [[ "${SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH:-true}" != "true" ]]; then
    seatbelt_env_add GIT_CONFIG_GLOBAL /dev/null
  fi
  seatbelt_env_add PATH "$SEATBELT_GENERATED_DIR/bin:$PATH"
  # OpenCode appends `opencode` to XDG_STATE_HOME, so a custom
  # opencode.state_dir only takes effect here if the environment moves the
  # state home to its parent. bwrap/docker instead bind the source at the
  # standard in-sandbox path.
  if [[ "${SELECTED_TOOL:-}" == "opencode" && -n "${OPENCODE_STATE_DIR:-}" ]]; then
    local state_home
    state_home="$(dirname "$OPENCODE_STATE_DIR")"
    if [[ "$(basename "$OPENCODE_STATE_DIR")" != "opencode" ]]; then
      warn_msg "opencode.state_dir should end in /opencode; Seatbelt will use $state_home/opencode"
    fi
    seatbelt_env_add XDG_STATE_HOME "$state_home"
  fi
  seatbelt_env_from_specs \
    "${TOOL_ENV_ARGS[@]}" "${GIT_ENV_ARGS[@]}" "${GIT_MODE_ENV_ARGS[@]}" \
    "${PROXY_ENV_ARGS[@]}" "${HOST_SETTINGS_ENV_ARGS[@]}" "${AUTO_ENV_ARGS[@]}" \
    "${BROWSER_ENV_ARGS[@]}"
  return 0
}

# Resolve/create the per-run generated directory (interactive: mktemp -d,
# serve: the recorded state dir). Profile, wrapper, gitconfig and policy live
# here; the exit trap removes an interactive one.
seatbelt_prepare_generated_dir() {
  if [[ -n "${GENERATED_DIR:-}" ]]; then
    mkdir -p "$GENERATED_DIR" || { launcher_error "cannot create $GENERATED_DIR"; return 1; }
    SEATBELT_GENERATED_DIR="$GENERATED_DIR"
    SEATBELT_TMP_DIR=""
  else
    SEATBELT_GENERATED_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ai-sandbox-seatbelt.XXXXXX")" || { launcher_error "cannot create a temporary directory"; return 1; }
    SEATBELT_TMP_DIR="$SEATBELT_GENERATED_DIR"
  fi
  SEATBELT_PROFILE_FILE="$SEATBELT_GENERATED_DIR/profile.sb"
  return 0
}

# Assemble the Seatbelt command for TOOL_PATH and its arguments.
seatbelt_assemble() {  # TOOL_PATH ARGS...
  local tool_path="$1"; shift
  seatbelt_prepare_generated_dir || return 1
  seatbelt_collect_denies || return 1
  seatbelt_collect_grants \
    "${TOOL_VOLUME_ARGS[@]}" "${GIT_VOLUME_ARGS[@]}" \
    "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
  seatbelt_grant_configured_tool_paths
  seatbelt_generate_profile "$SEATBELT_PROFILE_FILE" || return 1
  seatbelt_prepare_git || return 1
  seatbelt_prepare_env
  SEATBELT_ALL_ARGS=("$SEATBELT_EXEC" -f "$SEATBELT_PROFILE_FILE" "$tool_path" "$@")
  return 0
}

# Export the captured assignments into the current process without putting
# credentials in argv (shell assignments are not argv).
seatbelt_export_env() {
  local assignment
  for assignment in "${SEATBELT_ENV_ASSIGNMENTS[@]}"; do
    export "$assignment"
  done
  return 0
}

run_seatbelt_agent() {
  local tool_path tool_args=() arg
  tool_path="$(host_resolve_tool "$SELECTED_TOOL" seatbelt)" ||
    { launcher_error "host tool '${SELECTED_TOOL}' not found"; return 2; }
  for arg in "${TOOL_DEFAULT_ARGS[@]}"; do
    if [[ "$arg" == "/etc/ai-sandbox/mcp-config.json" ]]; then
      tool_args+=("$MCP_CONFIG_FILE")
    else
      tool_args+=("$arg")
    fi
  done
  seatbelt_assemble "$tool_path" "${tool_args[@]}" "${TOOL_INSTRUCTION_ARGS[@]}" "${TOOL_USER_ARGS[@]}" || return 2
  seatbelt_export_env
  # Run as a child (not exec) so the exit trap can remove the generated
  # profile, wrapper, and gitconfig after the agent exits. sandbox-exec has no
  # --chdir equivalent, so the child starts in the workspace explicitly.
  ( cd "$WORKSPACE_DIR" || exit 1; "${SEATBELT_ALL_ARGS[@]}" )
}

# Probe Seatbelt: binary present, a trivial profile runs, and a deny-default
# profile actually refuses (proves enforcement rather than mere presence).
seatbelt_probe() {
  RUNTIME_PROBE_REASON=""
  if [[ ! -x "$SEATBELT_EXEC" ]]; then
    RUNTIME_PROBE_REASON="sandbox-exec not found at $SEATBELT_EXEC"
    return 1
  fi
  if ! "$SEATBELT_EXEC" -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1; then
    RUNTIME_PROBE_REASON="sandbox-exec cannot run a trivial profile"
    return 1
  fi
  if "$SEATBELT_EXEC" -p '(version 1)(deny default)' /usr/bin/true >/dev/null 2>&1; then
    RUNTIME_PROBE_REASON="sandbox-exec did not enforce a deny-default profile"
    return 1
  fi
  return 0
}

# Verbose wrapper used by explicit selection and serve.
seatbelt_available() {
  if seatbelt_probe; then return 0; fi
  echo "$PROG: error: $RUNTIME_PROBE_REASON" >&2
  echo "  Seatbelt is the native macOS sandbox. Use --runtime docker (Docker Desktop) or run outside ai-sandbox." >&2
  return 1
}