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
  if [[ -n "${SANDBOX_INFO_FILE:-}" ]]; then
    BWRAP_MOUNT_ARGS+=(--ro-bind "$SANDBOX_INFO_FILE" "$SANDBOX_INFO_PATH")
  fi
  # OpenCode auto-loads its instructions from a file; give it the short brief,
  # not the full note (the note stays on disk for on-demand reading).
  if [[ "${SELECTED_TOOL:-}" == opencode && -n "${SANDBOX_INFO_BRIEF_FILE:-}" ]]; then
    BWRAP_MOUNT_ARGS+=(--ro-bind "$SANDBOX_INFO_BRIEF_FILE" "$SANDBOX_INFO_BRIEF_PATH")
  fi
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
    "${PROXY_ENV_ARGS[@]}" "${HOST_SETTINGS_ENV_ARGS[@]}" "${AUTO_ENV_ARGS[@]}" \
    "${BROWSER_ENV_ARGS[@]}"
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

  bwrap_assemble "$tool_path" "${tool_args[@]}" "${TOOL_INSTRUCTION_ARGS[@]}" "${TOOL_USER_ARGS[@]}" || return 2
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
# --read-home. It sits next to the persistent workspace layer under the XDG
# state dir, so the layers are disk-backed and survive a reboot for inspection.
bwrap_sessions_base() {
  printf '%s/sessions' "$(dirname "$(bwrap_home_layer_path)")"
}

# Root holding the per-workspace layers and the current session overlays.
bwrap_overlay_state_root() {
  printf '%s/ai-sandbox/runtime/bwrap' "${XDG_STATE_HOME:-$HOME/.local/state}"
}

# Root holding host server records (`serve.state`), used to resolve a layer's
# workspace when its `meta` file is absent (historical layouts).
bwrap_overlay_serve_root() {
  printf '%s/ai-sandbox/serve' "${XDG_STATE_HOME:-$HOME/.local/state}"
}

# Print the value of KEY from a KEY=VALUE file. Returns 1 when absent.
bwrap_overlay_kv_get() {  # FILE KEY
  local line
  [[ -f "$1" ]] || return 1
  while IFS= read -r line; do
    case "$line" in
      "$2="*) printf '%s' "${line#*=}"; return 0 ;;
    esac
  done < "$1"
  return 1
}

# The 12-character workspace hash embedded in a layer path: the directory above
# `sessions/` for a session layer, or the directory's own name for a workspace
# layer.
bwrap_overlay_hash() {  # LAYER_DIR
  local p="${1%/}" parent
  case "$p" in
    */sessions/session.*)
      parent="${p%/sessions/*}"
      printf '%s' "${parent##*/}"
      ;;
    *) printf '%s' "${p##*/}" ;;
  esac
}

# Resolve a workspace path from a 12-character hash by matching the workspaces
# recorded in serve.state files. Hash collisions are ignored: the first match
# wins, which is enough for a human-readable listing.
bwrap_overlay_workspace_for_hash() {  # HASH
  local st ws hash
  for st in "$(bwrap_overlay_serve_root)"/*/serve.state; do
    [[ -f "$st" ]] || continue
    ws="$(bwrap_overlay_kv_get "$st" workspace 2>/dev/null || true)"
    [[ -n "$ws" ]] || continue
    hash="$(printf '%s' "$ws" | git hash-object --stdin 2>/dev/null)" || hash=""
    [[ -n "$hash" ]] || hash="$(printf '%s' "$ws" | md5sum 2>/dev/null | cut -d' ' -f1)"
    [[ "${hash:0:12}" == "$1" ]] && { printf '%s' "$ws"; return 0; }
  done
  return 1
}

# Resolve a layer's workspace: its own metadata first, then a serve record that
# owns the layer, then the workspace hash recorded in a serve record.
bwrap_overlay_workspace() {  # LAYER_DIR
  local ws st
  ws="$(bwrap_overlay_kv_get "$1/meta" workspace 2>/dev/null || true)"
  [[ -n "$ws" ]] && { printf '%s' "$ws"; return 0; }
  for st in "$(bwrap_overlay_serve_root)"/*/serve.state; do
    [[ -f "$st" ]] || continue
    [[ "$(bwrap_overlay_kv_get "$st" home_session 2>/dev/null || true)" == "$1" ]] || continue
    ws="$(bwrap_overlay_kv_get "$st" workspace 2>/dev/null || true)"
    [[ -n "$ws" ]] && { printf '%s' "$ws"; return 0; }
  done
  bwrap_overlay_workspace_for_hash "$(bwrap_overlay_hash "$1")"
}

# Print the directory of every kept read-home session layer.
bwrap_overlay_session_entries() {
  local d
  for d in "$(bwrap_overlay_state_root)"/*/sessions/session.*; do
    [[ -d "$d" ]] && printf '%s\n' "$d"
  done
}

# True when a session layer captured no writes: its overlay upper (`home/`)
# holds no entries at all. Any file, symlink, directory, or whiteout means the
# layer recorded a change and must be kept for inspection.
bwrap_overlay_session_empty() {  # DIR
  local -a entries=()
  local nullglob_was_set=false dotglob_was_set=false
  [[ -d "$1/home" ]] || return 1
  # Glob instead of `find -mindepth` (GNU-only): dotglob makes `*` include
  # dotfiles and whiteouts but still excludes `.`/`..`, so an empty upper has
  # no matches.
  shopt -q nullglob && nullglob_was_set=true
  shopt -q dotglob && dotglob_was_set=true
  shopt -s nullglob dotglob
  entries=("$1/home"/*)
  $nullglob_was_set || shopt -u nullglob
  $dotglob_was_set || shopt -u dotglob
  ((${#entries[@]} == 0))
}

# A finished read-home session layer: an empty layer captured nothing worth
# inspecting and is removed; otherwise it is kept with its path reported.
bwrap_release_session() {  # DIR
  local dir="$1"
  if bwrap_overlay_session_empty "$dir"; then
    rm -rf -- "$dir" || true
    return 0
  fi
  printf '%s: read-home writes kept at %s\n' "$PROG" "$dir" >&2
}

# Start time of PID (field 22 of /proc/PID/stat), used to disambiguate PID reuse
# in the `pid` files written by historical session layers.
bwrap_overlay_proc_starttime() {  # PID
  local stat
  stat="$(sed 's/^.*) //' "/proc/$1/stat" 2>/dev/null)" || return 1
  [[ -n "$stat" ]] || return 1
  printf '%s' "$stat" | awk '{print $20}'
}

# True when the historical `pid` file in DIR names a live process. Accepts both
# the historical "PID STARTTIME" form and a plain "pid=PID" record.
bwrap_overlay_owner_live() {  # DIR
  local line pid start current
  [[ -f "$1/pid" ]] || return 1
  IFS= read -r line < "$1/pid" || return 1
  case "$line" in pid=*) line="${line#pid=}" ;; esac
  pid="${line%% *}"
  start=""
  case "$line" in *" "*) start="${line#* }" ;; esac
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  [[ -z "$start" ]] && return 0
  current="$(bwrap_overlay_proc_starttime "$pid" 2>/dev/null || true)"
  [[ -z "$current" || "$current" == "$start" ]]
}

# True when a live bwrap process uses DIR as its overlay upper.
bwrap_overlay_in_use() {  # DIR
  [[ -d /proc ]] || return 1
  grep -aqF -- "$1/home" /proc/[0-9]*/cmdline 2>/dev/null
}

# live / referenced / stale for a read-home session layer.
bwrap_overlay_session_status() {  # DIR
  local st pgid
  if bwrap_overlay_owner_live "$1" || bwrap_overlay_in_use "$1"; then
    printf 'live'
    return 0
  fi
  for st in "$(bwrap_overlay_serve_root)"/*/serve.state; do
    [[ -f "$st" ]] || continue
    [[ "$(bwrap_overlay_kv_get "$st" home_session 2>/dev/null || true)" == "$1" ]] || continue
    pgid="$(bwrap_overlay_kv_get "$st" pgid 2>/dev/null || true)"
    if [[ -n "$pgid" ]] && kill -0 -- "-$pgid" 2>/dev/null; then
      printf 'live'
    else
      printf 'referenced'
    fi
    return 0
  done
  printf 'stale'
}

# Human-readable size of a directory (best effort).
bwrap_overlay_size() {  # DIR
  du -sh "$1" 2>/dev/null | cut -f1
}

# Age of a directory in seconds (portable across GNU/BSD stat).
bwrap_overlay_age_seconds() {  # DIR
  local mtime
  mtime="$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null)" || return 1
  printf '%s' "$(( $(date +%s) - mtime ))"
}

# Human-readable age from the directory's mtime (portable across GNU/BSD stat).
bwrap_overlay_age() {  # DIR
  local diff
  diff="$(bwrap_overlay_age_seconds "$1" 2>/dev/null)" || { printf '?'; return 0; }
  ((diff < 0)) && diff=0
  if ((diff >= 86400)); then
    printf '%dd' "$((diff / 86400))"
  elif ((diff >= 3600)); then
    printf '%dh' "$((diff / 3600))"
  else
    printf '%dm' "$((diff / 60))"
  fi
}

# Print one "KIND|WORKSPACE|HOME|SIZE|AGE|STATUS|PATH" row per layer.
# Read-home session overlays come first; persistent/legacy workspace home
# layers are listed separately (their hash dir, removing home/work only).
bwrap_overlay_collect() {
  local dir ws home status kind
  while IFS= read -r dir; do
    [[ -n "$dir" ]] || continue
    ws="$(bwrap_overlay_workspace "$dir" 2>/dev/null || true)"
    [[ -n "$ws" ]] || ws="unknown ($(bwrap_overlay_hash "$dir"))"
    home="$(bwrap_overlay_kv_get "$dir/meta" home 2>/dev/null || true)"
    [[ -n "$home" ]] || home="-"
    status="$(bwrap_overlay_session_status "$dir")"
    printf 'read-home|%s|%s|%s|%s|%s|%s\n' \
      "$ws" "$home" "$(bwrap_overlay_size "$dir")" \
      "$(bwrap_overlay_age "$dir")" "$status" "$dir"
  done < <(bwrap_overlay_session_entries)

  for dir in "$(bwrap_overlay_state_root)"/*; do
    [[ -d "$dir" && -d "$dir/home" ]] || continue
    ws="$(bwrap_overlay_workspace_for_hash "$(bwrap_overlay_hash "$dir")" 2>/dev/null || true)"
    [[ -n "$ws" ]] || ws="unknown ($(bwrap_overlay_hash "$dir"))"
    if [[ -d "$dir/work" ]]; then
      kind=legacy
      status=legacy
    else
      kind=persistent
      status=persistent
    fi
    bwrap_overlay_in_use "$dir" && status=live
    printf '%s|%s|%s|%s|%s|%s|%s\n' \
      "$kind" "$ws" "-" "$(bwrap_overlay_size "$dir")" \
      "$(bwrap_overlay_age "$dir")" "$status" "$dir"
  done
}

# Print a readable table for one section. Arguments are collected rows.
bwrap_overlay_print_table() {  # ROW...
  local r kind ws home size age status path
  local w_kind=4 w_ws=9 w_home=4 w_size=4 w_age=3 w_status=6
  for r in "$@"; do
    IFS='|' read -r kind ws home size age status path <<< "$r"
    ((${#kind} > w_kind)) && w_kind=${#kind}
    ((${#ws} > w_ws)) && w_ws=${#ws}
    ((${#home} > w_home)) && w_home=${#home}
    ((${#size} > w_size)) && w_size=${#size}
    ((${#age} > w_age)) && w_age=${#age}
    ((${#status} > w_status)) && w_status=${#status}
  done
  printf '%-*s  %-*s  %-*s  %-*s  %-*s  %-*s  %s\n' \
    "$w_kind" KIND "$w_ws" WORKSPACE "$w_home" HOME \
    "$w_size" SIZE "$w_age" AGE "$w_status" STATUS PATH
  for r in "$@"; do
    IFS='|' read -r kind ws home size age status path <<< "$r"
    printf '%-*s  %-*s  %-*s  %-*s  %-*s  %-*s  %s\n' \
      "$w_kind" "$kind" "$w_ws" "$ws" "$w_home" "$home" \
      "$w_size" "$size" "$w_age" "$age" "$w_status" "$status" "$path"
  done
}

# List kept read-home overlays and per-workspace home layers.
bwrap_overlay_list() {
  local rows r s_rows=() h_rows=()
  rows="$(bwrap_overlay_collect)"
  if [[ -n "$rows" ]]; then
    while IFS='|' read -r r; do
      [[ -n "$r" ]] || continue
      case "$r" in
        read-home\|*) s_rows+=("$r") ;;
        *) h_rows+=("$r") ;;
      esac
    done <<< "$rows"
  fi
  if ((${#s_rows[@]} == 0 && ${#h_rows[@]} == 0)); then
    printf '%s: no bwrap overlays\n' "$PROG"
    return 0
  fi
  printf 'read-home overlays:\n'
  if ((${#s_rows[@]})); then
    bwrap_overlay_print_table "${s_rows[@]}"
  else
    printf '  none\n'
  fi
  printf '\nworkspace home layers:\n'
  if ((${#h_rows[@]})); then
    bwrap_overlay_print_table "${h_rows[@]}"
  else
    printf '  none\n'
  fi
}

# Remove one discovered layer. Session layers may be removed when stale;
# workspace home layers require --legacy and must not contain session layers.
bwrap_overlay_remove_one() {  # LEGACY(TRUE|FALSE) PATH
  local legacy="$1" want="${2%/}" rows row kind ws home size age status path
  rows="$(bwrap_overlay_collect)"
  row=""
  if [[ -n "$rows" ]]; then
    while IFS= read -r r; do
      IFS='|' read -r kind ws home size age status path <<< "$r"
      if [[ "${path%/}" == "$want" ]]; then
        row="$r"
        break
      fi
    done <<< "$rows"
  fi
  [[ -n "$row" ]] || { launcher_error "not a known bwrap overlay: $2"; return 2; }
  IFS='|' read -r kind ws home size age status path <<< "$row"
  if [[ "$status" == live ]]; then
    launcher_error "refusing to remove a live overlay: $path"
    return 2
  fi
  if [[ "$kind" == read-home ]]; then
    rm -rf -- "$path" || { launcher_error "cannot remove $path"; return 2; }
    printf 'removed %s\n' "$path"
    return 0
  fi
  if [[ "$legacy" != true ]]; then
    launcher_error "refusing to remove $kind workspace layer without --legacy: $path"
    return 2
  fi
  if [[ -d "$path/sessions" ]] && compgen -G "$path/sessions/session.*" >/dev/null; then
    launcher_error "refusing to remove $path: it contains current session overlays"
    return 2
  fi
  rm -rf -- "$path/home" "$path/work" || { launcher_error "cannot remove $path"; return 2; }
  rmdir -- "$path" 2>/dev/null || true
  printf 'removed %s\n' "$path"
  return 0
}

# Remove explicit overlay paths. Paths must be discoverable by the listing.
bwrap_overlay_remove() {
  local legacy=false path rc=0
  local -a paths=()
  while (($#)); do
    case "$1" in
      --legacy) legacy=true; shift ;;
      -h|--help) print_overlays_help; return 0 ;;
      -*) launcher_error "unknown overlays rm option: $1"; return 2 ;;
      *) paths+=("$1"); shift ;;
    esac
  done
  ((${#paths[@]})) || { launcher_error "overlays rm requires at least one PATH"; return 2; }
  for path in "${paths[@]}"; do
    bwrap_overlay_remove_one "$legacy" "$path" || rc=$?
  done
  return "$rc"
}

# Parse an --older-than duration (`<N>[mhd]`: minutes, hours, days) into
# BWRAP_OVERLAY_DURATION_SECONDS.
bwrap_overlay_parse_duration() {  # DURATION
  local n
  [[ "$1" =~ ^([0-9]+)([mhd])$ ]] || return 1
  n=$((10#${BASH_REMATCH[1]}))
  case "${BASH_REMATCH[2]}" in
    m) n=$((n * 60)) ;;
    h) n=$((n * 3600)) ;;
    d) n=$((n * 86400)) ;;
  esac
  BWRAP_OVERLAY_DURATION_SECONDS="$n"
}

# Remove stale read-home session layers. With no options only layers that
# captured no writes are removed (nothing to inspect is lost); --older-than DUR
# widens the selection to layers of any content past that age, and adding
# --empty restricts it to empty ones. Live/referenced layers and persistent or
# legacy workspace home layers are never removed.
bwrap_overlay_prune() {
  local want_empty=false older="" dir status age removed=0
  while (($#)); do
    case "$1" in
      -h|--help) print_overlays_help; return 0 ;;
      --empty) want_empty=true ;;
      --older-than)
        (($# >= 2)) || { launcher_error "--older-than requires a duration"; return 2; }
        bwrap_overlay_parse_duration "$2" ||
          { launcher_error "invalid duration for --older-than: $2"; return 2; }
        older="$BWRAP_OVERLAY_DURATION_SECONDS"
        shift
        ;;
      --older-than=*)
        bwrap_overlay_parse_duration "${1#*=}" ||
          { launcher_error "invalid duration for --older-than: ${1#*=}"; return 2; }
        older="$BWRAP_OVERLAY_DURATION_SECONDS"
        ;;
      -*) launcher_error "unknown overlays prune option: $1"; return 2 ;;
      *) launcher_error "overlays prune takes no arguments: $1"; return 2 ;;
    esac
    shift
  done
  # Without an age filter, the safe default is to remove empty layers only.
  [[ -n "$older" ]] || want_empty=true

  while IFS= read -r dir; do
    [[ -n "$dir" ]] || continue
    [[ "$(bwrap_overlay_session_status "$dir")" == stale ]] || continue
    if $want_empty && ! bwrap_overlay_session_empty "$dir"; then
      continue
    fi
    if [[ -n "$older" ]]; then
      age="$(bwrap_overlay_age_seconds "$dir" 2>/dev/null || true)"
      [[ -n "$age" ]] || continue
      ((age >= older)) || continue
    fi
    rm -rf -- "$dir" || { launcher_error "cannot remove $dir"; return 2; }
    printf 'removed %s\n' "$dir"
    removed=$((removed + 1))
  done < <(bwrap_overlay_session_entries)

  ((removed > 0)) || printf '%s: no stale overlays to prune\n' "$PROG"
  return 0
}

# Entry point for `ai-sandbox overlays ...`.
bwrap_overlay_main() {
  local action="${1:-list}"
  case "$action" in
    list|ls)
      (($# > 0)) && shift
      (($# == 0)) || { launcher_error "overlays list takes no arguments"; return 2; }
      bwrap_overlay_list
      ;;
    rm)
      shift
      bwrap_overlay_remove "$@"
      ;;
    prune)
      shift
      bwrap_overlay_prune "$@"
      ;;
    -h|--help)
      print_overlays_help
      ;;
    *)
      launcher_error "unknown overlays action '$action'; use list, rm, or prune"
      return 2
      ;;
  esac
}

# Remove a partially-created session layer after a setup failure. A successfully
# started session is released by bwrap_run/serve stop instead: kept when it
# captured writes, removed when empty.
bwrap_cleanup_session() {  # [DIR]
  local dir="${1:-${BWRAP_SESSION_DIR:-}}"
  [[ -n "$dir" ]] || return 0
  rm -rf -- "$dir"
  [[ "$dir" == "${BWRAP_SESSION_DIR:-}" ]] && BWRAP_SESSION_DIR=""
  return 0
}

# Run bwrap in the foreground and release its read-home session layer: a layer
# that captured writes is kept under the workspace state dir for inspection and
# its path reported; an empty one captured nothing and is removed.
bwrap_run() {  # ARGS...
  local rc=0
  bwrap "$@" || rc=$?
  if [[ -n "${BWRAP_SESSION_DIR:-}" ]]; then
    bwrap_release_session "$BWRAP_SESSION_DIR"
  fi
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
  if [[ "$READ_HOME" == "true" ]]; then
    # overlayfs attaches an upperdir to exactly one live mount, so the shared
    # persistent layer cannot be the upper: a second read-home session (another
    # window, or `serve` plus an interactive run) would fail with EBUSY. Give
    # each session its own writable upper over the real home instead. It lives
    # under the state dir (disk-backed, next to the persistent layer) and is kept
    # for inspection after the session.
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
    printf 'home=%s\nworkspace=%s\n' "$HOME" "$WORKSPACE_DIR" > "$BWRAP_SESSION_DIR/meta"
    BWRAP_BASE_ARGS+=(
      --overlay-src "$HOME"
      --overlay "$BWRAP_SESSION_DIR/home" "$BWRAP_SESSION_DIR/work" "$HOME"
    )
  else
    mkdir -p "$BWRAP_LAYER_DIR" || {
      launcher_error "cannot create the bwrap home layer under $BWRAP_LAYER_DIR"
      return 1
    }
    BWRAP_BASE_ARGS+=(--bind "$BWRAP_LAYER_DIR" "$HOME")
  fi

  # 4. Per-user toolchain, read-only, applied after the home layer. Only the
  # toolchain parts of ~/.local are exposed: ~/.local/state (the default
  # XDG_STATE_HOME) and ~/.local/share stay on the writable home layer so agents
  # can create their own state/locks there instead of hitting a read-only bind.
  # A symlinked entry (e.g. ~/.local/bin -> ~/toolchain/bin) cannot be a bind
  # destination: under --read-home the symlink is already present in the lower
  # layer and bwrap aborts with "Can't mount on symlink destination". Bind the
  # physical target at its own path instead, unless the target is already
  # visible (a system root or the read-only real home).
  local rel p target
  for rel in .nvm .volta .asdf .fnm .bun .cargo .rustup .deno .local/bin; do
    p="$HOME/$rel"
    [[ -e "$p" ]] || continue
    if [[ -L "$p" ]]; then
      target="$(readlink -f "$p" 2>/dev/null)" || continue
      [[ -n "$target" && -e "$target" ]] || continue
      _already_visible_in_sandbox "$target" && continue
      if [[ "$READ_HOME" == "true" ]] ||
         [[ -n "$BWRAP_LAYER_DIR" && -L "$BWRAP_LAYER_DIR/$rel" ]]; then
        BWRAP_BASE_ARGS+=(--ro-bind "$target" "$target")
      else
        BWRAP_BASE_ARGS+=(--ro-bind "$target" "$p")
      fi
    else
      BWRAP_BASE_ARGS+=(--ro-bind "$p" "$p")
    fi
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
