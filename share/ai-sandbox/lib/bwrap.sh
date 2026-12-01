#!/usr/bin/env bash
# bubblewrap backend: sandbox assembly and the detached-server plumbing shared
# by the interactive run and `oc-sandbox serve`. Sourced by both entry scripts.

# Host roots bound read-only at their own paths in bwrap_prepare_base. Paths
# underneath one are already visible inside the namespace, so an auto-detected
# read-only mount for them is redundant. Skipping them also avoids a hard
# failure: bwrap refuses to bind over a destination that is a symlink there
# ("Can't mount on symlink destination"), e.g. a venv's
# .venv/bin/python3 -> /usr/bin/python3 on Arch.
BWRAP_SYSTEM_ROOTS=(/usr /bin /sbin /lib /lib64 /lib32 /etc /opt /nix)

# True when PATH is already visible inside the sandbox because a system root is
# bound wholesale at its host path.
bwrap_path_is_system_visible() {  # PATH
  local p="$1" root
  for root in "${BWRAP_SYSTEM_ROOTS[@]}"; do
    case "$p" in
      "$root"|"$root"/*) return 0 ;;
    esac
  done
  return 1
}


# Resolve the selected tool to an absolute host path. Prints the path and
# returns 0, or prints an error and returns 1 when the tool is not installed.
bwrap_resolve_host_tool() {  # TOOL
  host_resolve_tool "$1" bwrap
}

# Base sandbox environment. The host environment is cleared so the sandbox sees
# the same minimal, explicit set the Docker container does.
bwrap_prepare_env() {
  BWRAP_BASE_ENV=(
    --clearenv
    --setenv HOME "$BWRAP_HOME"
    --setenv PATH "/run/ai-sandbox/bin:$BWRAP_HOST_PATH"
    --setenv TERM "${TERM:-dumb}"
    --setenv SHELL "${SHELL:-/bin/sh}"
    --setenv USER "$(id -un)"
    --setenv LOGNAME "$(id -un)"
    --setenv TMPDIR /tmp
    --setenv GIT_CONFIG_SYSTEM /run/ai-sandbox/gitconfig
    --setenv IS_SANDBOX 1
  )
  return 0
}

# Run the selected agent on the host inside a bwrap namespace sandbox.
# Assemble the bwrap argv for TOOL_PATH and its arguments into BWRAP_ALL_ARGS.
# Honors BWRAP_DETACHED (omit --die-with-parent) and BWRAP_GENERATED_DIR
# (where generated, sandbox-bound files are written).
bwrap_assemble() {  # TOOL_PATH ARGS...
  local tool_path="$1"; shift
  BWRAP_HOST_PATH="${PATH}"
  bwrap_prepare_base || return 1
  bwrap_prepare_git || { bwrap_cleanup_session; return 1; }
  # GIT_POLICY_VOLUME_ARGS and BROWSER_VOLUME_ARGS target /etc/ai-sandbox, which
  # is inside the read-only /etc bind; translate everything else generically and
  # relocate those two under the writable /run/ai-sandbox.
  # /etc is already read-only-bound, so /etc/localtime and /etc/timezone are
  # visible (and read-only) without a dedicated mount; binding over them fails
  # when the host path is a symlink, so HOST_SETTINGS_VOLUME_ARGS is skipped.
  bwrap_translate_mounts \
    "${TOOL_VOLUME_ARGS[@]}" "${GIT_VOLUME_ARGS[@]}" \
    "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
  local -a extra_env=()
  if [[ -n "${POLICY_FILE:-}" ]]; then
    BWRAP_MOUNT_ARGS+=(--ro-bind "$POLICY_FILE" /run/ai-sandbox/git-policy.conf)
    extra_env+=(--setenv GIT_POLICY_FILE /run/ai-sandbox/git-policy.conf)
  fi
  if [[ -n "${MCP_CONFIG_FILE:-}" ]]; then
    BWRAP_MOUNT_ARGS+=(--ro-bind "$MCP_CONFIG_FILE" /run/ai-sandbox/mcp-config.json)
  fi
  if [[ -n "${BWRAP_SERVER_PASSWORD_FILE:-}" ]]; then
    BWRAP_MOUNT_ARGS+=(--ro-bind "$BWRAP_SERVER_PASSWORD_FILE" /run/ai-sandbox/server-password)
  fi
  bwrap_prepare_env
  bwrap_translate_env \
    "${TOOL_ENV_ARGS[@]}" "${GIT_ENV_ARGS[@]}" "${GIT_MODE_ENV_ARGS[@]}" \
    "${PROXY_ENV_ARGS[@]}" "${HOST_SETTINGS_ENV_ARGS[@]}" "${BROWSER_ENV_ARGS[@]}"
  BWRAP_ALL_ARGS=(
    "${BWRAP_BASE_ARGS[@]}"
    "${BWRAP_GIT_ARGS[@]}"
    "${BWRAP_MOUNT_ARGS[@]}"
    "${BWRAP_BASE_ENV[@]}"
    "${BWRAP_TRANSLATED_ENV[@]}"
    "${extra_env[@]}"
    --chdir "$WORKSPACE_DIR"
    "$tool_path" "$@"
  )
}

run_bwrap_agent() {
  local tool_path
  tool_path="$(bwrap_resolve_host_tool "$SELECTED_TOOL")" || { launcher_error "host tool '${SELECTED_TOOL}' not found"; return 2; }

  # Rewrite the fixed /etc/ai-sandbox MCP-config path to the relocated one.
  local -a tool_args=() a
  for a in "${TOOL_DEFAULT_ARGS[@]}"; do
    if [[ "$a" == "/etc/ai-sandbox/mcp-config.json" ]]; then
      tool_args+=("/run/ai-sandbox/mcp-config.json")
    else
      tool_args+=("$a")
    fi
  done

  bwrap_assemble "$tool_path" "${tool_args[@]}" "${TOOL_USER_ARGS[@]}" || return 2
  bwrap_run "${BWRAP_ALL_ARGS[@]}"
}

# Probe whether the bwrap backend can run on this host. Returns 0 and prints
# nothing on success; otherwise returns 1 with an actionable message on stderr.
# The probe actually creates a minimal sandbox so a present-but-unusable bwrap
# (e.g. unprivileged user namespaces blocked by AppArmor) is detected.
bwrap_available() {
  if bwrap_probe; then return 0; fi
  echo "$PROG: error: $RUNTIME_PROBE_REASON" >&2
  case "$RUNTIME_PROBE_REASON" in
    *"user namespaces"*)
      echo "  on Ubuntu 24.04+ load the AppArmor profile (e.g. /etc/apparmor.d/bwrap-userns-restrict) or set" >&2
      echo "  kernel.apparmor_restrict_unprivileged_userns=0, or use --runtime docker." >&2
      ;;
    *) echo "  install it, or use --runtime docker." >&2 ;;
  esac
  return 1
}

# Rewrite a container-side path so a mount that targeted the Docker sandbox home
# lands on the real host home under bwrap (they are usually equal; they differ
# only when sandbox.home is customized).
bwrap_rewrite_cont_path() {  # PATH
  local p="$1" home="${BWRAP_HOME:-$HOME}"
  case "$p" in
    "$SANDBOX_HOME")   printf '%s' "$home" ;;
    "$SANDBOX_HOME"/*) printf '%s/%s' "$home" "${p#"$SANDBOX_HOME"/}" ;;
    *)                 printf '%s' "$p" ;;
  esac
}

# Translate the launcher's -v specification arrays into bwrap bind arguments.
# Each "-v HOST:CONT[:FLAGS]" becomes "--ro-bind HOST CONT" (default/ro) or
# "--bind HOST CONT" (rw). Paths are assumed colon-free, matching
# configure_extra_mounts. Results populate the global BWRAP_MOUNT_ARGS.
bwrap_translate_mounts() {
  BWRAP_MOUNT_ARGS=()
  local a spec host cont rest flags
  while (($#)); do
    a="$1"
    if [[ "$a" == "-v" ]]; then
      shift
      spec="$1"
      host="${spec%%:*}"
      rest="${spec#*:}"
      if [[ "$rest" == *:* ]]; then
        cont="${rest%%:*}"
        flags="${rest#*:}"
      elif [[ "$rest" == "ro" || "$rest" == "rw" ]]; then
        # Single-token flag form: container path equals the host path.
        cont="$host"
        flags="$rest"
      else
        cont="$rest"
        flags=""
      fi
      cont="$(bwrap_rewrite_cont_path "$cont")"
      # A bare -v has no flag; Docker mounts a bare -v read-write, so the
      # renderer must too. Explicit :ro stays read-only.
      if [[ "$flags" == "ro" ]]; then
        BWRAP_MOUNT_ARGS+=(--ro-bind "$host" "$cont")
      else
        BWRAP_MOUNT_ARGS+=(--bind "$host" "$cont")
      fi
    fi
    shift
  done
  return 0
}

# Translate the launcher's -e specification arrays into bwrap --setenv pairs.
# Splits on the FIRST '=' so values may contain '='. Populates BWRAP_TRANSLATED_ENV.
bwrap_translate_env() {
  BWRAP_TRANSLATED_ENV=()
  local a kv k v
  while (($#)); do
    a="$1"
    if [[ "$a" == "-e" ]]; then
      shift
      kv="$1"
      k="${kv%%=*}"
      v="${kv#*=}"
      BWRAP_TRANSLATED_ENV+=(--setenv "$k" "$v")
    fi
    shift
  done
  return 0
}

# The persistent per-workspace home layer directory. Stable for a workspace so
# writes persist across runs; derived from a hash of the canonical workspace path.
bwrap_home_layer_path() {
  local hash
  hash="$(printf '%s' "$WORKSPACE_DIR" | git hash-object --stdin 2>/dev/null)" || hash=""
  [[ -n "$hash" ]] || hash="$(printf '%s' "$WORKSPACE_DIR" | md5sum | cut -d' ' -f1)"
  printf '%s/ai-sandbox/runtime/bwrap/%s/home' "${XDG_STATE_HOME:-$HOME/.local/state}" "${hash:0:12}"
}

# Directory holding the per-session overlay upper/work pairs used by
# --read-home. It sits next to the persistent workspace layer so all of a
# workspace's overlay data lives together under the state dir.
bwrap_sessions_base() {
  printf '%s/sessions' "$(dirname "$(bwrap_home_layer_path)")"
}

# Start time of PID (the 22nd field of /proc/PID/stat), paired with the pid to
# identify a session-layer owner without being fooled by PID reuse.
bwrap_proc_starttime() {  # PID
  local stat
  stat="$(sed 's/^.*) //' "/proc/$1/stat" 2>/dev/null)" || return 1
  [[ -n "$stat" ]] || return 1
  printf '%s' "$stat" | awk '{print $20}'
}

# Record PID as the owner of the current session layer. The layer is reclaimed
# once that process is gone (see bwrap_prune_sessions).
bwrap_session_owner() {  # PID
  local start
  [[ -n "${BWRAP_SESSION_DIR:-}" ]] || return 0
  start="$(bwrap_proc_starttime "$1" 2>/dev/null || true)"
  printf '%s %s\n' "$1" "$start" > "$BWRAP_SESSION_DIR/pid"
}

# Reclaim per-session layers whose owner is gone (crash, SIGKILL). A live owner
# keeps its directory; the pid's start time disambiguates reused pids.
bwrap_prune_sessions() {
  local base d pid start current
  base="$(bwrap_sessions_base)"
  [[ -d "$base" ]] || return 0
  for d in "$base"/*; do
    [[ -d "$d" ]] || continue
    pid=""; start=""
    IFS=' ' read -r pid start < "$d/pid" 2>/dev/null || true
    if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
      rm -rf -- "$d"
      continue
    fi
    current="$(bwrap_proc_starttime "$pid" 2>/dev/null || true)"
    if [[ -z "$current" ]]; then
      # No /proc (or the pid is gone); keep it only if the pid still exists.
      kill -0 "$pid" 2>/dev/null && continue
    elif [[ "$current" == "$start" ]]; then
      continue
    fi
    rm -rf -- "$d"
  done
}

# Remove a per-session overlay directory (the current one by default).
bwrap_cleanup_session() {  # [DIR]
  local dir="${1:-${BWRAP_SESSION_DIR:-}}"
  [[ -n "$dir" ]] || return 0
  rm -rf -- "$dir"
  [[ "$dir" == "${BWRAP_SESSION_DIR:-}" ]] && BWRAP_SESSION_DIR=""
  return 0
}

# Run bwrap in the foreground and then discard its per-session layer, keeping
# bwrap's exit status. Used by interactive runs and `serve attach`.
bwrap_run() {  # ARGS...
  local rc=0
  bwrap "$@" || rc=$?
  bwrap_cleanup_session
  return "$rc"
}

# Assemble the bwrap-specific base arguments: namespaces, the read-only system
# allowlist, the layered $HOME, the per-user toolchain allowlist, the secret deny
# list, and the runtime directories. Later binds win, so the home layer precedes
# the per-user/tool-config binds that must land inside it. Populates
# BWRAP_BASE_ARGS, BWRAP_LAYER_DIR, and (with read-home) BWRAP_SESSION_DIR.
bwrap_prepare_base() {
  # NOTE: no --new-session here. setsid() would detach the sandbox from the
  # terminal's controlling session/foreground process group, so the agent would
  # never receive SIGWINCH (terminal resize) or SIGINT (Ctrl-C). Keep it in the
  # caller's session so an interactive TUI behaves like a normal foreground job.
  # --die-with-parent still reaps the agent when the launcher is killed. It is
  # omitted only for a detached server (BWRAP_DETACHED=true), which must outlive
  # the launcher; that server is stopped by signalling its process group.
  BWRAP_BASE_ARGS=(--unshare-all --share-net)
  [[ "${BWRAP_DETACHED:-false}" == "true" ]] || BWRAP_BASE_ARGS+=(--die-with-parent)
  BWRAP_LAYER_DIR="$(bwrap_home_layer_path)"
  BWRAP_HOME="${BWRAP_HOME:-$HOME}"
  bwrap_prune_sessions

  # A writable directory in the sandbox's tmpfs root for generated files
  # (git wrapper, system gitconfig, git policy, MCP config) that must not be
  # written into the read-only system binds.
  BWRAP_BASE_ARGS+=(--dir /run/ai-sandbox)

  # 1. System toolchain, read-only.
  local d
  for d in "${BWRAP_SYSTEM_ROOTS[@]}"; do
    [[ -e "$d" ]] && BWRAP_BASE_ARGS+=(--ro-bind "$d" "$d")
  done

  # 1b. DNS. On systemd-resolved hosts /etc/resolv.conf is a symlink into
  # /run/systemd/resolve, and binding /etc alone leaves that symlink dangling,
  # so the agent cannot resolve hostnames (getaddrinfo ETIMEOUT). Bind the
  # resolved target read-only too; --share-net keeps 127.0.0.53 reachable.
  local resolv_real
  resolv_real="$(readlink -f /etc/resolv.conf 2>/dev/null)" || resolv_real=""
  if [[ -n "$resolv_real" && -f "$resolv_real" && "$resolv_real" != "/etc/resolv.conf" ]]; then
    # The target may live under a directory the sandbox does not bind (e.g.
    # /run/systemd/resolve). Bind the resolver's directory read-only (a file
    # bind over a not-yet-existing destination fails) and create each ancestor
    # first, so /etc/resolv.conf's symlink resolves inside the sandbox.
    local resolv_dir d
    resolv_dir="$(dirname "$resolv_real")"
    local -a resolv_dirs=()
    d="$resolv_dir"
    while [[ "$d" != "/" && "$d" != "." ]]; do
      resolv_dirs=("$d" "${resolv_dirs[@]}")
      d="$(dirname "$d")"
    done
    for d in "${resolv_dirs[@]}"; do
      BWRAP_BASE_ARGS+=(--dir "$d")
    done
    BWRAP_BASE_ARGS+=(--ro-bind "$resolv_dir" "$resolv_dir")
  fi

  # 2. Runtime directories.
  BWRAP_BASE_ARGS+=(--proc /proc --dev /dev --tmpfs /tmp --dir /tmp)

  # 3. Home: a persistent per-workspace layer (writes never touch the real home).
  mkdir -p "$BWRAP_LAYER_DIR" || {
    launcher_error "cannot create the bwrap home layer under $BWRAP_LAYER_DIR"
    return 1
  }
  if [[ "$READ_HOME" == "true" ]]; then
    # overlayfs attaches an upperdir to exactly one live mount, so the shared
    # persistent layer cannot be the upper: a second read-home session (another
    # window, or `serve` plus an interactive run) would fail with EBUSY. Give
    # each session its own writable upper over the real home instead; session
    # writes are discarded when the session ends. The persistent layer is not a
    # lower because it lives under the real home by default, and overlayfs
    # rejects nested lower layers.
    local sessions
    sessions="$(bwrap_sessions_base)"
    mkdir -p "$sessions" || { launcher_error "cannot create the bwrap session layer under $sessions"; return 1; }
    BWRAP_SESSION_DIR="$(mktemp -d "$sessions/session.XXXXXX")" || {
      launcher_error "cannot create the bwrap session layer under $sessions"
      return 1
    }
    mkdir -p "$BWRAP_SESSION_DIR/home" "$BWRAP_SESSION_DIR/work" || {
      bwrap_cleanup_session
      launcher_error "cannot populate the bwrap session layer under $BWRAP_SESSION_DIR"
      return 1
    }
    bwrap_session_owner "$$"
    BWRAP_BASE_ARGS+=(
      --overlay-src "$HOME"
      --overlay "$BWRAP_SESSION_DIR/home" "$BWRAP_SESSION_DIR/work" "$HOME"
    )
  else
    BWRAP_BASE_ARGS+=(--bind "$BWRAP_LAYER_DIR" "$HOME")
  fi

  # 4. Per-user toolchain, read-only, applied after the home layer. Only the
  # toolchain parts of ~/.local are exposed: ~/.local/state (the default
  # XDG_STATE_HOME) and ~/.local/share stay on the writable home layer so agents
  # can create their own state/locks there instead of hitting a read-only bind.
  local rel
  for rel in .nvm .volta .asdf .fnm .bun .cargo .rustup .deno .local/bin; do
    [[ -e "$HOME/$rel" ]] && BWRAP_BASE_ARGS+=(--ro-bind "$HOME/$rel" "$HOME/$rel")
  done

  # 5. The workspace, read-write (the primary writable tree).
  [[ -d "$WORKSPACE_DIR" ]] && BWRAP_BASE_ARGS+=(--bind "$WORKSPACE_DIR" "$WORKSPACE_DIR")

  # 4b. User-configured passthrough allowlist (HOST or HOST:rw), added read-only
  # by default, applied after the home layer so entries inside $HOME win.
  local spec phost pflags
  while IFS= read -r spec; do
    [[ -n "$spec" ]] || continue
    phost="${spec%%:*}"
    pflags=""
    [[ "$spec" == *:* ]] && pflags="${spec#*:}"
    [[ -e "$phost" ]] || continue
    if [[ "$pflags" == "rw" ]]; then
      BWRAP_BASE_ARGS+=(--bind "$phost" "$phost")
    else
      BWRAP_BASE_ARGS+=(--ro-bind "$phost" "$phost")
    fi
  done <<< "${SANDBOX_BWRAP_PASSTHROUGH:-}"

  # 5. Secret deny list (only meaningful when the real home is visible).
  # Directories are masked with an empty tmpfs; files with /dev/null.
  if [[ "$READ_HOME" == "true" ]]; then
    local deny
    while IFS= read -r deny; do
      if [[ -d "$deny" ]]; then
        BWRAP_BASE_ARGS+=(--tmpfs "$deny")
      elif [[ -e "$deny" ]]; then
        BWRAP_BASE_ARGS+=(--ro-bind /dev/null "$deny")
      fi
    done <<< "${SANDBOX_BWRAP_DENY:-}"
    for deny in "$HOME/.ssh" "$HOME/.aws" "$HOME/.gnupg" "$HOME/.config/gh" "$HOME/.netrc" "$HOME/.docker"; do
      case "${SANDBOX_BWRAP_DENY:-}" in *"$deny"*) continue ;; esac
      if [[ -d "$deny" ]]; then
        BWRAP_BASE_ARGS+=(--tmpfs "$deny")
      elif [[ -e "$deny" ]]; then
        BWRAP_BASE_ARGS+=(--ro-bind /dev/null "$deny")
      fi
    done
  fi
  return 0
}

# Rebind the existing git wrapper over the host git inside the namespace, plus the
# ssh wrapper git calls for SSH remotes, and generate a read-only system
# gitconfig that blocks pushes only (the bwrap analogue of the Docker
# entrypoint's /usr/bin/git config --system). Populates BWRAP_GIT_ARGS and
# BWRAP_GITCONFIG.
bwrap_prepare_git() {
  local git_wrapper="$SANDBOX_COMPOSE_DIR/git-wrapper"
  local ssh_wrapper="$SANDBOX_COMPOSE_DIR/git-ssh-wrapper"
  [[ -f "$git_wrapper" && -f "$ssh_wrapper" ]] ||
    { launcher_error "git wrappers not found under $SANDBOX_COMPOSE_DIR"; return 1; }
  BWRAP_GIT_ARGS=(
    --dir /run/ai-sandbox/bin
    --ro-bind "$git_wrapper" /run/ai-sandbox/bin/git
    --ro-bind "$ssh_wrapper" /run/ai-sandbox/bin/ai-sandbox-ssh
  )
  if [[ -n "${BWRAP_GENERATED_DIR:-}" ]]; then
    BWRAP_GITCONFIG="$(mktemp "$BWRAP_GENERATED_DIR/gitconfig.XXXXXX")"
  else
    BWRAP_GITCONFIG="$(mktemp "${TMPDIR:-/tmp}/ai-sandbox-gitconfig.XXXXXX")"
  fi
  git_push_block_gitconfig /run/ai-sandbox/bin/ai-sandbox-ssh > "$BWRAP_GITCONFIG" ||
    { launcher_error "cannot write the generated gitconfig"; return 1; }
  BWRAP_GIT_ARGS+=(--ro-bind "$BWRAP_GITCONFIG" /run/ai-sandbox/gitconfig)
  return 0
}
