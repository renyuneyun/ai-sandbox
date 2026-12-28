#!/usr/bin/env bash
# Mount detection and assembly (manual --mount/mounts.extra plus auto-detected
# cache, Android, git-worktree, and symlink mounts). Sourced by both entry
# scripts.

# Environment knobs that accompany auto-detected mounts (currently the Android
# SDK/NDK paths). Kept separate from HOST_SETTINGS_ENV_ARGS so it can be filled
# after the mount catalog is resolved.
AUTO_ENV_ARGS=()

# True when mounts.android found any Android tooling on the host. The Seatbelt
# backend uses it to decide whether to widen writes to the home-level tooling
# dirs (Gradle user home, emulator temp dir); a plain macOS host must not get
# those grants.
ANDROID_PRESENT=false


# Parse one extra-mount spec (HOST[:SANDBOX_PATH[:MODE]]) and append the matching
# "-v ARG" pair to EXTRA_MOUNT_VOLUME_ARGS. Shared by configure_extra_mounts
# (config/env) and configure_cli_mounts (--mount), so a CLI flag and a config
# entry accept identical syntax:
#   - SANDBOX_PATH defaults to the expanded HOST path (handy when the sandbox
#     home mirrors the host home, e.g. CC Switch's own directory).
#   - MODE defaults to "ro" (read-only safety default); use ":rw" to opt in.
#     MODE is comma-separated like Docker volume options; a "symlinks=N"
#     pseudo-flag sets that mount's symlink scan depth (0 = off), and a
#     "symlinks_mode=ro|rw" pseudo-flag sets the mode for symlink targets
#     discovered while scanning it; both are removed before the -v argument is
#     built.
#   - A leading "~" / "~/" in either path expands to the host $HOME.
# A spec whose path is empty after expansion is skipped with a warning.
_add_extra_mount_spec() {  # SPEC
  local spec="$1" host cont flags rest
  spec="${spec#"${spec%%[![:space:]]*}"}"
  spec="${spec%"${spec##*[![:space:]]}"}"
  [[ -n "$spec" ]] || return 0

  if [[ "$spec" != *:* ]]; then
    host="$spec"; cont="$spec"; flags="ro"
  else
    host="${spec%%:*}"
    rest="${spec#*:}"
    if [[ "$rest" != *:* ]]; then
      # Single token after host: "ro"/"rw" (optionally with more comma-
      # separated flags, e.g. "rw,symlinks=2") is a flag (container == host);
      # anything else is an explicit container path.
      if [[ "$rest" == "ro" || "$rest" == "rw" || "$rest" == ro,* || "$rest" == rw,* ]]; then
        cont="$host"; flags="$rest"
      else
        cont="$rest"; flags="ro"
      fi
    else
      cont="${rest%%:*}"; flags="${rest#*:}"
    fi
  fi

  host="$(expand_home "$host")"
  cont="$(expand_home "$cont")"
  if [[ -z "$host" || -z "$cont" ]]; then
    warn_msg "skipping invalid extra mount spec '$spec'"
    return 0
  fi

  flags="$(echo "$flags" | tr -d '[:space:]')"
  local depth="" symlinks_mode="" part
  local kept=()
  if [[ -n "$flags" ]]; then
    IFS=',' read -ra parts <<< "$flags"
    for part in "${parts[@]}"; do
      case "$part" in
        symlinks=*) depth="${part#symlinks=}" ;;
        symlinks_mode=*) symlinks_mode="${part#symlinks_mode=}" ;;
        '') ;;
        *) kept+=("$part") ;;
      esac
    done
    flags="$(IFS=,; echo "${kept[*]}")"
  fi
  if [[ -n "$depth" ]]; then
    case "$depth" in
      true)  depth="" ;;
      false|off) depth=0 ;;
      *)
        if [[ ! "$depth" =~ ^[0-9]+$ ]]; then
          warn_msg "ignoring invalid symlinks depth '$depth' in spec '$spec'"
          depth=""
        fi
        ;;
    esac
  fi
  if [[ -n "$symlinks_mode" ]]; then
    case "$symlinks_mode" in
      ro|rw) ;;
      *)
        warn_msg "ignoring invalid symlinks_mode '$symlinks_mode' in spec '$spec'"
        symlinks_mode=""
        ;;
    esac
  fi

  local vol_arg="$host:$cont"
  [[ -n "$flags" ]] && vol_arg="$vol_arg:$flags"
  EXTRA_MOUNT_VOLUME_ARGS+=(-v "$vol_arg")
  [[ -d "$host" ]] && _record_extra_mount_host "$host" "$depth" "$symlinks_mode"
  return 0
}

# Record one extra-mount host dir (dedup) and its optional per-mount symlink
# scan depth / target mode for the scan below. Only the host side matters: a
# symlink inside the extra mount points at its host path, so the target must be
# mounted at that same path. A later duplicate updates the depth and mode (last
# entry wins, matching mount precedence).
_record_extra_mount_host() {  # HOST [DEPTH] [SYMLINKS_MODE]
  local h i=0
  for h in "${EXTRA_MOUNT_HOSTS[@]:-}"; do
    if [[ -n "$h" && "$h" == "$1" ]]; then
      EXTRA_MOUNT_DEPTHS[i]="${2:-}"
      EXTRA_MOUNT_SYMLINK_MODES[i]="${3:-}"
      return 0
    fi
    i=$((i+1))
  done
  EXTRA_MOUNT_HOSTS+=("$1")
  EXTRA_MOUNT_DEPTHS+=("${2:-}")
  EXTRA_MOUNT_SYMLINK_MODES+=("${3:-}")
  return 0
}

# Build Docker volume arguments for user-defined extra passthrough mounts.
# Each line of $SANDBOX_EXTRA_MOUNTS is a spec: HOST[:SANDBOX_PATH[:MODE]]
# (parsed by _add_extra_mount_spec).
configure_extra_mounts() {
  EXTRA_MOUNT_VOLUME_ARGS=()
  EXTRA_MOUNT_HOSTS=()
  EXTRA_MOUNT_DEPTHS=()
  EXTRA_MOUNT_SYMLINK_MODES=()
  [[ "$SANDBOX_EXTRA_MOUNTS_ENABLED" == "true" ]] || return 0

  local spec
  while IFS= read -r spec; do
    _add_extra_mount_spec "$spec"
  done <<< "$SANDBOX_EXTRA_MOUNTS"
  return 0
}

# Append CLI --mount specs to the extra-mount pool. Called after
# configure_extra_mounts so a CLI spec wins on same-path overlap. The mounts
# master switch gates --mount too (mounts.enabled / SANDBOX_EXTRA_MOUNTS_ENABLED);
# when it is off, warn rather than silently dropping the flag.
configure_cli_mounts() {
  [[ -n "${CLI_MOUNTS[*]:-}" ]] || return 0
  if [[ "$SANDBOX_EXTRA_MOUNTS_ENABLED" != "true" ]]; then
    warn_msg "ignoring --mount: mounts are disabled (mounts.enabled: false)"
    return 0
  fi
  local spec
  for spec in "${CLI_MOUNTS[@]}"; do
    _add_extra_mount_spec "$spec"
  done
  return 0
}

# Add a host:container[:flags] mount to the auto-detect pool unless the
# container path was already mounted by an earlier auto detector (dedup).
# Auto mounts are ordered before the explicit extra mounts (configure_auto_mounts
# replays the latter afterwards), so an explicit mount wins on overlap and a
# broad auto ro bind cannot shadow an explicitly mounted rw subdir. The host
# side is recorded too so symlink detection treats an auto-mounted tree as
# already visible instead of re-mounting its targets read-only over it.
_auto_add_mount() {
  local host="$1" cont="$2" flags="$3" m
  for m in "${AUTO_MOUNTED_CONTS[@]:-}"; do
    if [[ "$m" == "$cont" ]]; then
      return 0
    fi
  done
  AUTO_MOUNTED_CONTS+=("$cont")
  [[ -d "$host" ]] && AUTO_MOUNT_HOSTS+=("$host")
  local spec="$host:$cont"
  if [[ -n "$flags" ]]; then
    spec="$spec:$flags"
  fi
  EXTRA_MOUNT_VOLUME_ARGS+=(-v "$spec")
}

# --- Language-tool cache passthrough ---
# A curated catalog of well-known package-manager / language-tool cache
# directories, so a sandbox reuses the host's downloads instead of re-fetching
# them. Entries are "HOST|REL": HOST is the host cache directory, REL is where a
# container expects it relative to the sandbox home (bwrap rewrites SANDBOX_HOME
# to the real home; Seatbelt only needs HOST for its write grants). Only default
# locations are listed; a cache relocated with an env var can be added with
# mounts.extra. The Docker backend always uses the Linux catalog because its
# image is Linux regardless of the host platform. This is distinct from the
# whole XDG cache root (mounts.xdg_cache): only known download caches are here.

# Print the catalog for the active runtime/platform as "HOST|REL" lines.
_language_cache_catalog() {
  local cache
  case "${RUNTIME:-docker}" in
    seatbelt)
      # macOS defaults: XDG-style caches live under ~/Library/Caches for
      # appdirs-based tools, with pnpm/Yarn using their own macOS locations.
      # uv is the exception: it is XDG-style on macOS too, so it stays under
      # ${XDG_CACHE_HOME:-$HOME/.cache}/uv like on Linux.
      cache="$HOME/Library/Caches"
      printf '%s|%s\n' \
        "$HOME/.npm"                     ".npm" \
        "$cache/Yarn"                    ".cache/yarn" \
        "$HOME/.yarn/berry/cache"        ".yarn/berry/cache" \
        "$HOME/Library/pnpm/store"       ".local/share/pnpm/store" \
        "$cache/pip"                     ".cache/pip" \
        "${XDG_CACHE_HOME:-$HOME/.cache}/uv" ".cache/uv" \
        "$cache/pypoetry"                ".cache/pypoetry" \
        "$HOME/.cargo/registry"          ".cargo/registry" \
        "$HOME/.cargo/git"               ".cargo/git" \
        "$cache/go-build"                ".cache/go-build" \
        "$HOME/go/pkg/mod"               "go/pkg/mod" \
        "$HOME/.gradle/caches"           ".gradle/caches" \
        "$HOME/.m2/repository"           ".m2/repository" \
        "$cache/composer"                ".cache/composer" \
        "$HOME/.bundle/cache"            ".bundle/cache" \
        "$HOME/.cache/pre-commit"        ".cache/pre-commit" \
        "$cache/deno"                    ".cache/deno" \
        "$HOME/.bun/install/cache"       ".bun/install/cache" \
        "$cache/ms-playwright"           ".cache/ms-playwright" \
        "$cache/node-gyp"                ".cache/node-gyp" \
        "$HOME/.nuget/packages"          ".nuget/packages" \
        "$cache/Cypress"                 ".cache/Cypress"
      ;;
    *)
      cache="${XDG_CACHE_HOME:-$HOME/.cache}"
      printf '%s|%s\n' \
        "$HOME/.npm"                     ".npm" \
        "$cache/yarn"                    ".cache/yarn" \
        "$HOME/.yarn/berry/cache"        ".yarn/berry/cache" \
        "$HOME/.local/share/pnpm/store"  ".local/share/pnpm/store" \
        "$cache/pip"                     ".cache/pip" \
        "$cache/uv"                      ".cache/uv" \
        "$cache/pypoetry"                ".cache/pypoetry" \
        "$HOME/.cargo/registry"          ".cargo/registry" \
        "$HOME/.cargo/git"               ".cargo/git" \
        "$cache/go-build"                ".cache/go-build" \
        "$HOME/go/pkg/mod"               "go/pkg/mod" \
        "$HOME/.gradle/caches"           ".gradle/caches" \
        "$HOME/.m2/repository"           ".m2/repository" \
        "$cache/composer"                ".cache/composer" \
        "$HOME/.bundle/cache"            ".bundle/cache" \
        "$cache/pre-commit"              ".cache/pre-commit" \
        "$cache/deno"                    ".cache/deno" \
        "$HOME/.bun/install/cache"       ".bun/install/cache" \
        "$cache/ms-playwright"           ".cache/ms-playwright" \
        "$cache/node-gyp"                ".cache/node-gyp" \
        "$HOME/.nuget/packages"          ".nuget/packages" \
        "$cache/Cypress"                 ".cache/Cypress"
      ;;
  esac
}

# Validate a cache mount mode into VAR, warning and falling back to the safe
# read-only default when the value is neither ro nor rw.
_normalize_cache_mode() {  # VAR VALUE KNOB_NAME
  case "$2" in
    ro|rw) printf -v "$1" '%s' "$2" ;;
    *)
      warn_msg "invalid $3 '$2'; using ro"
      printf -v "$1" '%s' "ro"
      ;;
  esac
}

# Resolve the language-cache knobs. Enabled by default so installs reuse the
# host's downloads instead of fetching them again; set
# mounts.language_caches.enabled: false to keep those caches separate from the
# host (a shared cache is writable host state by default).
resolve_language_caches() {
  if [[ -n "${CLI_LANGUAGE_CACHES_ENABLED:-}" ]]; then
    LANGUAGE_CACHES_ENABLED="$CLI_LANGUAGE_CACHES_ENABLED"
  else
    LANGUAGE_CACHES_ENABLED="$(resolve SANDBOX_LANGUAGE_CACHES_ENABLED .mounts.language_caches.enabled true)"
  fi
  LANGUAGE_CACHES_MODE="$(resolve SANDBOX_LANGUAGE_CACHES_MODE .mounts.language_caches.mode rw)"
  _normalize_cache_mode LANGUAGE_CACHES_MODE "$LANGUAGE_CACHES_MODE" mounts.language_caches.mode
  return 0
}

# Mount every existing catalog cache dir at LANGUAGE_CACHES_MODE. Missing host
# dirs are skipped (never created): a bind mount of a missing path would make
# Docker create a root-owned stub on the host, and a tool that has never run
# has nothing to share.
detect_language_cache_mounts() {
  local host rel
  while IFS='|' read -r host rel; do
    [[ -n "$host" && -n "$rel" ]] || continue
    [[ -d "$host" ]] || continue
    _auto_add_mount "$host" "${SANDBOX_HOME}/$rel" "$LANGUAGE_CACHES_MODE"
  done < <(_language_cache_catalog)
  return 0
}

# --- Android development passthrough ---
# Android tooling is not a generic package cache: Gradle/AGP needs a real SDK
# tree, and the Gradle user home plus a few state dirs must be shared so the
# sandbox sees the host's AVDs, debug keystore, Gradle setup, and Kotlin/Native
# compiler. The SDK/NDK paths are mounted at their host paths (not the sandbox
# home) because local.properties and ANDROID_HOME already name those absolute
# paths, and a system package keeps them under /opt or /usr/lib. Only existing
# dirs are mounted; missing tools are skipped like the language cache catalog.

# Print the first existing Android SDK directory. ANDROID_HOME and
# ANDROID_SDK_ROOT win, then the platform/Android Studio defaults, then the
# common Linux package locations.
_android_sdk_dir() {
  local c home="${HOME:-}" configured=""
  for c in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do
    [[ -n "$c" ]] || continue
    configured=true
    c="$(expand_home "$c")"
    if [[ -d "$c" ]]; then printf '%s' "$c"; return 0; fi
  done
  # An explicit setting is authoritative: do not silently fall back to a
  # different SDK when the configured path is missing or unusable.
  [[ -n "$configured" ]] && return 1
  if [[ -n "$home" ]]; then
    case "${RUNTIME:-docker}" in
      seatbelt) set -- "$home/Library/Android/sdk" "$home/Android/Sdk" ;;
      *)        set -- "$home/Android/Sdk" ;;
    esac
  else
    set --
  fi
  set -- "$@" /opt/android-sdk /usr/lib/android-sdk
  for c in "$@"; do
    if [[ -d "$c" ]]; then printf '%s' "$c"; return 0; fi
  done
  return 1
}

# Print the first existing Android NDK directory. The NDK is normally inside
# the SDK (AGP finds it there), but a system package may install it separately,
# so honor the standard env vars and the /opt location.
_android_ndk_dir() {
  local c configured=""
  for c in "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK_ROOT:-}"; do
    [[ -n "$c" ]] || continue
    configured=true
    c="$(expand_home "$c")"
    if [[ -d "$c" ]]; then printf '%s' "$c"; return 0; fi
  done
  [[ -n "$configured" ]] && return 1
  if [[ -d /opt/android-ndk ]]; then printf '%s' "/opt/android-ndk"; return 0; fi
  return 1
}

# Absolute path of the emulator console auth token on the host. The emulator
# creates and reads it at `System::getHomeDirectory()/.emulator_console_auth_token`
# (console_auth.cpp), and `adb emu ...` builds its `auth` command from
# `adb_get_homedir_path()/.emulator_console_auth_token` (adb client/console.cpp).
# Both resolve the HOME environment variable, so on every host the file lives at
# $HOME/.emulator_console_auth_token. Inside the sandbox HOME is a different
# (Docker, default bwrap) or overlay-copied (bwrap --read-home) directory, so
# without a passthrough `adb emu` sends no auth command and the host emulator
# rejects the connection. The path is returned whether or not the file exists:
# Seatbelt grants it so a sandboxed emulator can create it on first use.
_android_console_token_path() {
  [[ -n "${HOME:-}" ]] || return 1
  printf '%s/.emulator_console_auth_token' "$HOME"
}

# Resolve the Android passthrough knobs. On by default: a host with no Android
# dirs simply gets nothing, while an Android development host gets its SDK and
# build caches without extra configuration.
resolve_android() {
  if [[ -n "${CLI_ANDROID_ENABLED:-}" ]]; then
    ANDROID_ENABLED="$CLI_ANDROID_ENABLED"
  else
    ANDROID_ENABLED="$(resolve SANDBOX_ANDROID_ENABLED .mounts.android.enabled true)"
  fi
  ANDROID_MODE="$(resolve SANDBOX_ANDROID_MODE .mounts.android.mode rw)"
  _normalize_cache_mode ANDROID_MODE "$ANDROID_MODE" mounts.android.mode
  return 0
}

# Add the emulator console token bind at its conventional sandbox-home path.
# Under bwrap HOME is the real home with --read-home, so the token is already
# visible there and the bind would be both redundant and unsafe (bwrap refuses to
# mount over a destination that is a symlink inside the namespace, e.g. a dotfile
# manager's ~/.emulator_console_auth_token -> ~/.config/...). The same guard the
# symlink detectors use covers that case; a symlinked source is otherwise fine
# because both Docker and bwrap resolve the source to its physical file.
_add_android_token_mount() {  # PATH MODE
  _already_visible_in_sandbox "$1" && return 0
  _auto_add_mount "$1" "${SANDBOX_HOME}/.emulator_console_auth_token" "$2"
}

# Mount the detected SDK/NDK at their host paths and the Android tooling dirs at
# their conventional sandbox-home locations, and export the paths the tools
# look for so a build works without local.properties.
#
# The emulator console auth token is shared too when it exists: the emulator
# reads it from the host home, while `adb emu ...` reads it from the sandbox
# HOME (a different directory under Docker and the default bwrap home layer), so
# a sandboxed `adb emu kill` / `geo fix` only authenticates when both sides see
# one file. It is a single file at its conventional sandbox-home path, never the
# whole host home. The file appears when the emulator first starts, so a host
# that runs the emulator has one; a host that never ran it has nothing to share
# and gets no mount. A leftover token does *not* by itself mark Android tooling
# as present: Seatbelt's broad Gradle/emulator grants stay tied to the tooling
# dirs, not to one small file.
detect_android_mounts() {
  local sdk ndk rel token
  sdk="$(_android_sdk_dir)" || sdk=""
  if [[ -n "$sdk" ]]; then
    _auto_add_mount "$sdk" "$sdk" "$ANDROID_MODE"
    AUTO_ENV_ARGS+=(-e "ANDROID_HOME=$sdk" -e "ANDROID_SDK_ROOT=$sdk")
    ANDROID_PRESENT=true
  fi
  ndk="$(_android_ndk_dir)" || ndk=""
  if [[ -n "$ndk" ]]; then
    _auto_add_mount "$ndk" "$ndk" "$ANDROID_MODE"
    AUTO_ENV_ARGS+=(-e "ANDROID_NDK_HOME=$ndk" -e "ANDROID_NDK_ROOT=$ndk")
    ANDROID_PRESENT=true
  fi
  if [[ -n "${HOME:-}" ]]; then
    for rel in .android .gradle .konan; do
      [[ -d "$HOME/$rel" ]] || continue
      _auto_add_mount "$HOME/$rel" "${SANDBOX_HOME}/$rel" "$ANDROID_MODE"
      ANDROID_PRESENT=true
    done
  fi
  token="$(_android_console_token_path)" || token=""
  if [[ -n "$token" ]]; then
    if [[ -f "$token" ]]; then
      _add_android_token_mount "$token" "$ANDROID_MODE"
    elif [[ -e "$token" ]]; then
      # A bind of a missing source makes Docker create a root-owned *directory*
      # stub at the host path, and the emulator then cannot read or create its
      # token file (the console stops authenticating entirely). Tell the user how
      # to recover instead of silently mounting or propagating the stub.
      warn_msg "$token exists but is not a regular file; the emulator console will not work until it is a file (remove it and restart the emulator to regenerate the token)"
    fi
  fi
  return 0
}

# --- Whole XDG cache root (~/.cache) ---
# A separate, broader switch: share every tool's cache under the XDG cache root,
# not just the known package-manager downloads above. Off by default because it
# straddles more than package caches.

resolve_xdg_cache() {
  if [[ -n "${CLI_XDG_CACHE_ENABLED:-}" ]]; then
    XDG_CACHE_ENABLED="$CLI_XDG_CACHE_ENABLED"
  else
    XDG_CACHE_ENABLED="$(resolve SANDBOX_XDG_CACHE_ENABLED .mounts.xdg_cache.enabled false)"
  fi
  XDG_CACHE_MODE="$(resolve SANDBOX_XDG_CACHE_MODE .mounts.xdg_cache.mode rw)"
  _normalize_cache_mode XDG_CACHE_MODE "$XDG_CACHE_MODE" mounts.xdg_cache.mode
  return 0
}

# Mount $XDG_CACHE_HOME (default ~/.cache) at the sandbox-home cache path. It is
# applied before the language catalog, so a nested language cache keeps its own
# mode (later mounts win).
detect_xdg_cache_mount() {
  local host="${XDG_CACHE_HOME:-$HOME/.cache}"
  if [[ -d "$host" ]]; then
    _auto_add_mount "$host" "${SANDBOX_HOME}/.cache" "$XDG_CACHE_MODE"
  fi
  return 0
}

# Git worktree / submodule auto-detect. A linked worktree (or submodule) has
# `.git` as a FILE containing a "gitdir: <path>" line. That path is the
# git-dir for the worktree and lives OUTSIDE the workspace mount, in the main
# repository (or superproject). Mount the git-dir and the COMMON git dir (where
# objects/refs actually live) read-write so git behaves exactly as on the host.
#
# gitdir layout (gitrepository-layout):
#   - Linked worktree: gitdir = <commondir>/worktrees/<name>, e.g.
#     /repo/.git/worktrees/feat. The COMMON dir is /repo/.git (the parent of
#     the worktrees/ directory); it holds objects, refs, config.
#   - Submodule:       gitdir = <superproject>/.git/modules/<name>. The module
#     dir is BOTH the git-dir and the common dir (no worktrees/ layer).
# A plain main-worktree checkout keeps `.git` as a real directory -> no-op.
detect_git_worktree_mount() {
  local gitfile="$WORKSPACE_DIR/.git"
  [[ -f "$gitfile" ]] || return 0
  local line target=""
  while IFS= read -r line; do
    case "$line" in
      gitdir:*) target="${line#gitdir:}" ;;
    esac
  done < "$gitfile"
  [[ -n "$target" ]] || return 0
  target="${target#"${target%%[![:space:]]*}"}"
  [[ "$target" == /* ]] || target="$WORKSPACE_DIR/$target"
  target="$(canonicalize "$target")"
  [[ -d "$target" ]] || return 0

  # The gitdir target is the worktree git-dir. Derive the common dir: for a
  # linked worktree the target sits under <commondir>/worktrees/<name>, so the
  # common dir is its grandparent; otherwise (submodule / relocated repo) the
  # target is already the common dir.
  local common="$target"
  if [[ "$(basename "$(dirname "$target")")" == "worktrees" ]]; then
    common="$(dirname "$(dirname "$target")")"
  fi
  common="$(canonicalize "$common")"
  [[ -d "$common" ]] || return 0

  _auto_add_mount "$common" "$common" ""
  if [[ "$target" != "$common" ]]; then
    _auto_add_mount "$target" "$target" ""
  fi
  return 0
}

# Skill/config symlink auto-detect. A bind mount of a config dir keeps any
# symlink it contains as an unresolved symlink inside the container, so a skill
# shared from elsewhere (~/code/myskill ∉ ~/.claude) would be a dangling link.
# Mount the canonical real target (at its own path) when it lies outside every
# mounted config root, so the symlink resolves as on the host. The target mode
# is SYMLINKS_TARGET_MODE (default ro).
detect_symlink_mounts() {
  local root link target t
  for root in "${AUTO_SYMLINK_ROOTS[@]:-}"; do
    [[ -d "$root" ]] || continue
    while IFS= read -r -d '' link; do
      target="$(readlink "$link")" || continue
      if [[ "$target" == /* ]]; then
        t="$target"
      else
        t="$(dirname "$link")/$target"
      fi
      t="$(canonicalize "$t")"
      [[ -e "$t" ]] || continue
      _already_visible_in_sandbox "$t" && continue
      _auto_add_mount "$t" "$t" "${SYMLINKS_TARGET_MODE:-ro}"
    done < <(find "$root" -type l -print0 2>/dev/null)
  done
  return 0
}

# Workspace / extra-mount symlink auto-detect. A mounted directory is bound
# whole, so a symlink inside it that points WITHIN another mounted root already
# resolves; but one pointing OUTSIDE every mounted root (a sibling repo, /mnt/...,
# a cache dir) dangles inside the sandbox. Mount such targets at their own path
# with MODE (global SYMLINKS_TARGET_MODE, default ro; an extra-mount scan can
# override it per root), mirroring detect_symlink_mounts. Scans only to
# -maxdepth <depth>; depth 0 => off.

# True when TARGET lies inside (or equals) a root that is already mounted whole:
# the workspace, a tool config dir, or a mounts.extra / auto-detected host dir.
_inside_mounted_root() {  # TARGET
  local t="$1" root
  for root in "${WORKSPACE_DIR:-}" "${AUTO_SYMLINK_ROOTS[@]:-}" \
              "${EXTRA_MOUNT_HOSTS[@]:-}" "${AUTO_MOUNT_HOSTS[@]:-}"; do
    [[ -n "$root" ]] || continue
    case "$t" in
      "$root"|"$root"/*) return 0 ;;
    esac
  done
  return 1
}

# True when PATH already resolves inside the sandbox at its own path, so an
# auto-detected read-only mount for it is redundant. This covers the roots the
# launcher mounts whole (workspace, tool config dirs, extra mounts) as well as
# what the bwrap backend exposes at its host path: its system roots and, with
# --read-home, the real home. Skipping such targets is not merely an
# optimization: bwrap refuses to bind over a destination that is a symlink in
# the namespace (e.g. a Python venv's .venv/bin/python3 -> /usr/bin/python3 on
# Arch), which aborted the launch before the agent started.
_already_visible_in_sandbox() {  # PATH
  _inside_mounted_root "$1" && return 0
  if [[ "${RUNTIME:-}" == bwrap ]]; then
    bwrap_path_is_system_visible "$1" && return 0
    if [[ "${READ_HOME:-false}" == "true" ]]; then
      case "$1" in "$HOME"|"$HOME"/*) return 0 ;; esac
    fi
  fi
  return 1
}

# Scan ROOT to DEPTH levels for symlinks whose canonical target is outside every
# mounted root, and mount each such target at MODE (ro by default) at its own
# path.
_mount_symlink_targets() {  # ROOT DEPTH [MODE]
  local root="$1" depth="$2" mode="${3:-${SYMLINKS_TARGET_MODE:-ro}}" link target t
  [[ "$depth" =~ ^[0-9]+$ && "$depth" -gt 0 && -d "$root" ]] || return 0
  while IFS= read -r -d '' link; do
    target="$(readlink "$link")" || continue
    if [[ "$target" == /* ]]; then
      t="$target"
    else
      t="$(dirname "$link")/$target"
    fi
    t="$(canonicalize "$t")"
    [[ -e "$t" ]] || continue
    _already_visible_in_sandbox "$t" && continue
    _auto_add_mount "$t" "$t" "$mode"
  done < <(find "$root" -maxdepth "$depth" -type l -print0 2>/dev/null)
  return 0
}

detect_workspace_symlink_mounts() {  # DEPTH
  _mount_symlink_targets "${WORKSPACE_DIR:-}" "$1" "${SYMLINKS_TARGET_MODE:-ro}"
  return 0
}

# Extra mounts (`mounts.extra` / --mount) get the same treatment: a link inside
# an extra host dir can point at a path that is not itself mounted (e.g. a
# project symlink under a broadly mounted parent dir), so scan each recorded
# host dir and mount outside targets at that root's symlink target mode (own
# `symlinks_mode:` when set, else the global SYMLINKS_TARGET_MODE; default ro).
# Each root uses its own `symlinks:` depth when set; otherwise it inherits
# FALLBACK_DEPTH.
detect_extra_symlink_mounts() {  # FALLBACK_DEPTH
  local fallback="${1:-0}" h d m i=0
  for h in "${EXTRA_MOUNT_HOSTS[@]:-}"; do
    if [[ -n "$h" ]]; then
      d="${EXTRA_MOUNT_DEPTHS[i]:-}"
      [[ -n "$d" ]] || d="$fallback"
      m="${EXTRA_MOUNT_SYMLINK_MODES[i]:-}"
      [[ -n "$m" ]] || m="${SYMLINKS_TARGET_MODE:-ro}"
      _mount_symlink_targets "$h" "$d" "$m"
    fi
    i=$((i+1))
  done
  return 0
}

# Populate AUTO_SYMLINK_ROOTS from the selected tool's mounted config dirs.
# Only roots whose passthrough is enabled are scanned (a disabled, unmounted
# config dir is irrelevant).
_init_symlink_roots() {
  AUTO_SYMLINK_ROOTS=()
  case "${SELECTED_TOOL:-}" in
    claude)
      if [[ "$CLAUDE_CONFIG_PASSTHROUGH" == "true" && -d "$CLAUDE_CONFIG_DIR" ]]; then
        AUTO_SYMLINK_ROOTS+=("$CLAUDE_CONFIG_DIR")
      fi
      ;;
    codex)
      if [[ "$CODEX_CONFIG_PASSTHROUGH" == "true" && -d "$CODEX_CONFIG_DIR" ]]; then
        AUTO_SYMLINK_ROOTS+=("$CODEX_CONFIG_DIR")
      fi
      ;;
    opencode)
      if [[ "$OPENCODE_CONFIG_PASSTHROUGH" == "true" && -d "$OPENCODE_CONFIG_DIR" ]]; then
        AUTO_SYMLINK_ROOTS+=("$OPENCODE_CONFIG_DIR")
      fi
      if [[ "$OPENCODE_DATA_PASSTHROUGH" == "true" && -d "$OPENCODE_DATA_DIR" ]]; then
        AUTO_SYMLINK_ROOTS+=("$OPENCODE_DATA_DIR")
      fi
      ;;
  esac
}

# Resolve the polymorphic mounts.auto.symlinks knob into normalized globals:
#   SYMLINKS_CONFIG_ENABLED   (true|false) — config-dir / skills symlink detection
#   SYMLINKS_WORKSPACE_DEPTH  (integer)    — default find -maxdepth for the
#                                            workspace scan and for extra mounts
#                                            without their own `symlinks:` depth;
#                                            0 = off for those (an extra entry can
#                                            still set its own depth)
#   SYMLINKS_TARGET_MODE      (ro|rw)      — mode for auto-detected symlink
#                                            targets (default ro; an extra mount
#                                            can override it per root with
#                                            symlinks_mode)
# The YAML node may be a bool (shorthand for both knobs), an int (workspace depth,
# config stays on), or a {config, workspace, mode} map. Env overrides,
# most-specific-wins:
#   SANDBOX_AUTO_SYMLINKS          bool|int shorthand (keeps the old bool's meaning)
#   SANDBOX_AUTO_SYMLINKS_CONFIG   bool
#   SANDBOX_AUTO_SYMLINKS_DEPTH    int
#   SANDBOX_AUTO_SYMLINKS_MODE     ro|rw (invalid warns and falls back to ro)
# The CLI --auto-symlinks-mode flag (CLI_AUTO_SYMLINKS_MODE) overrides the env
# var and YAML mode.
resolve_symlinks() {
    local file="" raw
    SYMLINKS_CONFIG_ENABLED=true
    SYMLINKS_WORKSPACE_DEPTH=3
    SYMLINKS_TARGET_MODE=ro

    # YAML: whole-node precedence — workspace config beats user config.
    if [[ "${WORKSPACE_CONFIG_VALID:-}" == "true" ]]; then
        _config_read_file "${WORKSPACE_CONFIG:-}" mounts_auto_symlinks '.mounts.auto.symlinks'
        raw="$_CFG_LOOKUP_VALUE"
        [[ -n "$raw" && "$raw" != "null" ]] && file="${WORKSPACE_CONFIG}"
    fi
    if [[ -z "$file" && "${USER_CONFIG_VALID:-}" == "true" ]]; then
        _config_read_file "${USER_CONFIG:-}" mounts_auto_symlinks '.mounts.auto.symlinks'
        raw="$_CFG_LOOKUP_VALUE"
        [[ -n "$raw" && "$raw" != "null" ]] && file="${USER_CONFIG}"
    fi
    [[ -n "$file" ]] && _normalize_symlinks_node "$file"

    # Env shorthand (bool or int).
    if [[ -n "${SANDBOX_AUTO_SYMLINKS:-}" ]]; then
        case "${SANDBOX_AUTO_SYMLINKS}" in
            true)  SYMLINKS_CONFIG_ENABLED=true;  SYMLINKS_WORKSPACE_DEPTH=3 ;;
            false) SYMLINKS_CONFIG_ENABLED=false; SYMLINKS_WORKSPACE_DEPTH=0 ;;
            *[!0-9]*)
                warn_msg "invalid SANDBOX_AUTO_SYMLINKS '${SANDBOX_AUTO_SYMLINKS}'"
                SYMLINKS_CONFIG_ENABLED=false
                SYMLINKS_WORKSPACE_DEPTH=0 ;;
            *)     SYMLINKS_CONFIG_ENABLED=true;  SYMLINKS_WORKSPACE_DEPTH="${SANDBOX_AUTO_SYMLINKS}" ;;
        esac
    fi
    # Specific env overrides win over the shorthand / YAML.
    [[ -n "${SANDBOX_AUTO_SYMLINKS_CONFIG:-}" ]] && SYMLINKS_CONFIG_ENABLED="${SANDBOX_AUTO_SYMLINKS_CONFIG}"
    [[ -n "${SANDBOX_AUTO_SYMLINKS_DEPTH:-}" ]] && SYMLINKS_WORKSPACE_DEPTH="${SANDBOX_AUTO_SYMLINKS_DEPTH}"
    # CLI --no-auto-symlinks disables both scans regardless of env/config.
    if [[ "${CLI_AUTO_SYMLINKS:-}" == "false" ]]; then
        SYMLINKS_CONFIG_ENABLED=false
        SYMLINKS_WORKSPACE_DEPTH=0
    fi
    # CLI --auto-symlinks-mode > env > YAML map/node precedence.
    if [[ -n "${CLI_AUTO_SYMLINKS_MODE:-}" ]]; then
        _normalize_cache_mode SYMLINKS_TARGET_MODE "${CLI_AUTO_SYMLINKS_MODE}" --auto-symlinks-mode
    elif [[ -n "${SANDBOX_AUTO_SYMLINKS_MODE:-}" ]]; then
        _normalize_cache_mode SYMLINKS_TARGET_MODE "${SANDBOX_AUTO_SYMLINKS_MODE}" mounts.auto.symlinks.mode
    fi
    return 0
}

# Normalize a resolved symlinks node (from FILE) into the globals.
_normalize_symlinks_node() {  # FILE
    local file="$1" raw cfg ws mode
    _config_read_file "$file" mounts_auto_symlinks '.mounts.auto.symlinks'
    raw="$_CFG_LOOKUP_VALUE"
    case "$raw" in
        ""|"null") ;;
        true)  SYMLINKS_CONFIG_ENABLED=true;  SYMLINKS_WORKSPACE_DEPTH=3 ;;
        false) SYMLINKS_CONFIG_ENABLED=false; SYMLINKS_WORKSPACE_DEPTH=0 ;;
        *[!0-9]*)
            # map form: read per-knob sub-keys; null/empty keep the defaults
            _config_read_file "$file" mounts_auto_symlinks_config '.mounts.auto.symlinks.config'
            cfg="$_CFG_LOOKUP_VALUE"
            _config_read_file "$file" mounts_auto_symlinks_workspace '.mounts.auto.symlinks.workspace'
            ws="$_CFG_LOOKUP_VALUE"
            _config_read_file "$file" mounts_auto_symlinks_mode '.mounts.auto.symlinks.mode'
            mode="$_CFG_LOOKUP_VALUE"
            [[ -n "$cfg" && "$cfg" != "null" ]] && SYMLINKS_CONFIG_ENABLED="$cfg"
            [[ -n "$ws" && "$ws" != "null" ]] && _normalize_symlinks_workspace "$ws"
            if [[ -n "$mode" && "$mode" != "null" ]]; then
                _normalize_cache_mode SYMLINKS_TARGET_MODE "$mode" mounts.auto.symlinks.mode
            fi
            ;;
        *)     SYMLINKS_WORKSPACE_DEPTH="$raw" ;;   # pure-integer shorthand
    esac
    return 0
}

# Normalize the workspace sub-knob: true (default depth), false/0 (off), or int.
_normalize_symlinks_workspace() {  # VALUE
    case "$1" in
        true)  SYMLINKS_WORKSPACE_DEPTH=3 ;;
        false) SYMLINKS_WORKSPACE_DEPTH=0 ;;
        *[!0-9]*) warn_msg "invalid mounts.auto.symlinks.workspace '$1'" ;;
        *)     SYMLINKS_WORKSPACE_DEPTH="$1" ;;
    esac
    return 0
}

# Run every enabled auto-detector, each appending any discovered mounts to
# EXTRA_MOUNT_VOLUME_ARGS. Only triggers when the situation actually exists
# (a linked worktree / an out-of-tree symlink), so results mirror the host.
configure_auto_mounts() {
  AUTO_MOUNTED_CONTS=()
  AUTO_MOUNT_HOSTS=()
  AUTO_SYMLINK_ROOTS=()
  AUTO_ENV_ARGS=()
  ANDROID_PRESENT=false
  [[ "$SANDBOX_EXTRA_MOUNTS_ENABLED" == "true" ]] || return 0  # global mounts.enabled

  # Hold the explicit extra mounts aside while auto detection appends its own:
  # replaying them afterwards keeps them last, so they win on overlap. That also
  # matters for bwrap, where a later bind on a parent path would shadow an
  # earlier one on a nested rw child (e.g. a symlink's ro parent vs. an
  # explicitly mounted rw sub-project).
  local manual_args=()
  ((${#EXTRA_MOUNT_VOLUME_ARGS[@]})) && manual_args=("${EXTRA_MOUNT_VOLUME_ARGS[@]}")
  EXTRA_MOUNT_VOLUME_ARGS=()

  if [[ "$SANDBOX_AUTO_GIT_WORKTREE" == "true" ]]; then
    detect_git_worktree_mount
  fi
  resolve_xdg_cache
  if [[ "$XDG_CACHE_ENABLED" == "true" ]]; then
    detect_xdg_cache_mount
  fi
  # Android mounts the whole ~/.gradle user home, so detect it before the
  # language cache catalog; the catalog's nested ~/.gradle/caches mount then
  # wins and keeps its own mode.
  resolve_android
  if [[ "$ANDROID_ENABLED" == "true" ]]; then
    detect_android_mounts
  fi
  resolve_language_caches
  if [[ "$LANGUAGE_CACHES_ENABLED" == "true" ]]; then
    detect_language_cache_mounts
  fi
  resolve_symlinks
  _init_symlink_roots
  if [[ "$SYMLINKS_CONFIG_ENABLED" == "true" ]]; then
    detect_symlink_mounts
  fi
  if [[ "${SYMLINKS_WORKSPACE_DEPTH:-0}" != "0" ]]; then
    detect_workspace_symlink_mounts "$SYMLINKS_WORKSPACE_DEPTH"
  fi
  # Extra mounts are scanned even when the global workspace depth is 0, because
  # an entry may set its own `symlinks:` depth.
  detect_extra_symlink_mounts "${SYMLINKS_WORKSPACE_DEPTH:-0}"
  if ((${#manual_args[@]})); then
    EXTRA_MOUNT_VOLUME_ARGS+=("${manual_args[@]}")
  fi
  return 0
}
