#!/usr/bin/env bash
# Host-platform detection, runtime selection, and helpers shared by the
# host-native backends (bwrap, seatbelt). Sourced by both entry scripts.

# Platform name used by runtime selection. AI_SANDBOX_PLATFORM is a test seam;
# it is not a user-facing config knob (see docs/development.md).
host_platform() {
  if [[ -n "${AI_SANDBOX_PLATFORM:-}" ]]; then
    printf '%s' "$AI_SANDBOX_PLATFORM"
    return 0
  fi
  case "$(uname -s 2>/dev/null)" in
    Darwin) printf 'macos' ;;
    Linux)  printf 'linux' ;;
    *)      printf 'other' ;;
  esac
}

# Ordered auto candidates for the current platform.
runtime_priority() {
  case "$PLATFORM" in
    linux) printf 'bwrap docker' ;;
    macos) printf 'seatbelt' ;;
    *)     printf 'docker' ;;
  esac
}

# True when RUNTIME exists on this platform (auto always does).
runtime_supported() {  # RUNTIME
  case "$1" in
    auto|docker) return 0 ;;
    bwrap)       [[ "$PLATFORM" == linux ]] ;;
    seatbelt)    [[ "$PLATFORM" == macos ]] ;;
    *)           return 1 ;;
  esac
}

# Human-readable list used in errors; the platform-only backends are marked.
runtime_choices_text() {
  local out="auto docker"
  [[ "$PLATFORM" == linux ]] && out+=" bwrap (linux)" || out+=" bwrap (linux-only)"
  [[ "$PLATFORM" == macos ]] && out+=" seatbelt (macos)" || out+=" seatbelt (macos-only)"
  printf '%s' "$out"
}

# True for backends that run the host tool in a host-native sandbox (share the
# detached server lifecycle and ignore version pins).
runtime_is_host() {  # RUNTIME
  case "$1" in bwrap|seatbelt) return 0 ;; *) return 1 ;; esac
}

# Resolve the selected tool to an absolute host path.
host_resolve_tool() {  # TOOL RUNTIME
  local tool="$1" runtime="$2" path
  path="$(command -v "$tool" 2>/dev/null)" || true
  if [[ -z "$path" ]]; then
    echo "$PROG: error: '$tool' is not installed on the host; --runtime $runtime runs the host CLI. Install it or use --runtime docker." >&2
    return 1
  fi
  printf '%s' "$path"
}

# Physical path for SBPL rules. Resolves symlinks without `readlink -f`
# (absent on macOS), then makes the parent directory physical.
host_canonicalize_path() {  # PATH
  local p="$1" target dir n=0
  while [[ -L "$p" && $n -lt 16 ]]; do
    target="$(readlink "$p" 2>/dev/null)" || break
    case "$target" in
      /*) p="$target" ;;
      *)  p="$(dirname "$p")/$target" ;;
    esac
    n=$((n + 1))
  done
  case "$p" in
    */) [[ "$p" == "/" ]] || p="${p%/}" ;;
  esac
  if [[ -d "$p" ]]; then
    dir="$(cd "$p" 2>/dev/null && pwd -P)" && { printf '%s' "$dir"; return 0; }
    printf '%s' "$p"; return 0
  fi
  dir="$(cd "$(dirname "$p")" 2>/dev/null && pwd -P)" || { printf '%s' "$p"; return 0; }
  printf '%s/%s' "$dir" "$(basename "$p")"
}

# Parse the -v specification arrays into writable host paths. Bare and :rw
# entries grant writes; :ro entries need no rule (reads are open under
# Seatbelt). Files are separated because SBPL needs a literal + sibling regex.
host_write_grants() {  # ARGS...
  GRANT_WRITE_DIRS=()
  GRANT_WRITE_FILES=()
  local arg spec host rest flags path
  while (($#)); do
    arg="$1"
    if [[ "$arg" == "-v" ]]; then
      shift
      spec="$1"
      host="${spec%%:*}"
      rest="${spec#*:}"
      flags=""
      if [[ "$rest" == *:* ]]; then
        flags="${rest#*:}"
      elif [[ "$rest" == "ro" || "$rest" == "rw" ]]; then
        flags="$rest"
      fi
      if [[ "$flags" != "ro" ]]; then
        path="$(host_canonicalize_path "$(expand_home "$host")")"
        if [[ -e "$path" ]]; then
          if [[ -d "$path" ]]; then
            _grant_add_dir "$path"
          else
            _grant_add_file "$path"
          fi
        fi
      fi
    fi
    shift
  done
}

_grant_add_dir() {  # PATH
  local existing
  for existing in "${GRANT_WRITE_DIRS[@]}"; do
    [[ "$existing" == "$1" ]] && return 0
  done
  GRANT_WRITE_DIRS+=("$1")
}

_grant_add_file() {  # PATH
  local existing
  for existing in "${GRANT_WRITE_FILES[@]}"; do
    [[ "$existing" == "$1" ]] && return 0
  done
  GRANT_WRITE_FILES+=("$1")
}

# Start a detached process in its own process group and record that PGID.
# macOS has no setsid(1); bash's monitor mode gives the background job its own
# process group, so the recorded PID doubles as the PGID.
host_detach() {  # PGIDFILE LOGFILE ARGV...
  local pgidfile="$1" logfile="$2"
  shift 2
  if command -v setsid >/dev/null 2>&1; then
    setsid sh -c 'echo $$ > "$1"; shift; exec "$@"' _ "$pgidfile" "$@" \
      </dev/null >>"$logfile" 2>&1 &
  else
    bash -c 'pgidfile="$1"; shift; set -m; "$@" & printf "%s\n" "$!" > "$pgidfile"; wait' \
      _ "$pgidfile" "$@" </dev/null >>"$logfile" 2>&1 &
  fi
  return 0
}

docker_probe() {
  RUNTIME_PROBE_REASON=""
  command -v docker >/dev/null 2>&1 ||
    { RUNTIME_PROBE_REASON="docker is not installed"; return 1; }
  docker info --format '{{.ServerVersion}}' >/dev/null 2>&1 ||
    { RUNTIME_PROBE_REASON="the Docker daemon is not reachable"; return 1; }
  return 0
}

bwrap_probe() {
  RUNTIME_PROBE_REASON=""
  command -v bwrap >/dev/null 2>&1 ||
    { RUNTIME_PROBE_REASON="bwrap is not installed (install the 'bubblewrap' package)"; return 1; }
  bwrap --ro-bind / / --proc /proc --dev /dev --unshare-all --share-net -- /bin/true >/dev/null 2>&1 ||
    { RUNTIME_PROBE_REASON="bwrap cannot create a sandbox (unprivileged user namespaces are unavailable; on Ubuntu 24.04+ check AppArmor)"; return 1; }
  return 0
}

runtime_probe() {  # RUNTIME
  case "$1" in
    docker)   docker_probe ;;
    bwrap)    bwrap_probe ;;
    seatbelt) seatbelt_probe ;;
    *)        RUNTIME_PROBE_REASON="unknown runtime '$1'"; return 1 ;;
  esac
}

# Turn the configured value (auto or a name) into the final RUNTIME. Explicit
# values are validated; auto walks the platform priority list, warns for each
# skipped candidate, and fails closed when none is usable.
select_runtime() {  # CONFIGURED
  local configured="$1" candidate reasons=""
  if [[ "$configured" != "auto" ]]; then
    if ! runtime_supported "$configured"; then
      local hint="" suffix=""
      case "$configured" in
        seatbelt) hint="it is macOS-only; use --runtime bwrap or --runtime docker on $PLATFORM" ;;
        bwrap)    hint="it is Linux-only; use --runtime seatbelt or --runtime docker on $PLATFORM" ;;
      esac
      [[ -n "$hint" ]] && suffix=" ($hint)"
      launcher_error "runtime '$configured' is not available on $PLATFORM${suffix}; supported values: $(runtime_choices_text)"
      return 2
    fi
    # Docker is not pre-probed: its own invocation reports failures, and this
    # keeps existing Docker ordering behavior (password/config checks still
    # happen before any Docker call).
    if [[ "$configured" != "docker" ]] && ! runtime_probe "$configured"; then
      launcher_error "$RUNTIME_PROBE_REASON"
      return 2
    fi
    RUNTIME="$configured"
    return 0
  fi

  for candidate in $(runtime_priority); do
    if runtime_probe "$candidate"; then
      RUNTIME="$candidate"
      return 0
    fi
    warn_msg "sandbox backend '$candidate' is unavailable ($RUNTIME_PROBE_REASON); trying the next one"
    reasons="${reasons}  ${candidate}: ${RUNTIME_PROBE_REASON}"$'\n'
  done
  launcher_error "no usable sandbox backend:
${reasons}"
  return 2
}