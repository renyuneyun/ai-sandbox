#!/bin/bash
# Structural tests for the Seatbelt backend, plus a Darwin-only real-sandbox
# integration test that skips on Linux.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LAUNCHER="$ROOT/bin/ai-sandbox"
# shellcheck source=/dev/null
source "$LAUNCHER"

pass=0; fail=0; skip=0
ok() { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }
skipmsg() { echo "SKIP: $1"; skip=$((skip+1)); }
assert_eq() { local n="$1" e="$2" a="$3"; if [[ "$a" == "$e" ]]; then ok "$n"; else bad "$n (expected '$e', got '$a')"; fi; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
WS="$TMP/ws"; HOME_DIR="$TMP/home"; STATE="$TMP/state"
mkdir -p "$WS" "$HOME_DIR/.claude" "$HOME_DIR/.ssh" "$STATE" "$TMP/bin" "$TMP/ro"
printf '{}\n' > "$HOME_DIR/.claude.json"

# Minimal fixture so profile assembly never depends on the real user's home.
export HOME="$HOME_DIR"
export WORKSPACE_DIR="$WS"
export SANDBOX_COMPOSE_DIR="$ROOT/share/ai-sandbox"
export PLATFORM=macos
export SEATBELT_EXEC="$TMP/bin/sandbox-exec"
export SANDBOX_UID=501 SANDBOX_GID=20 SANDBOX_USERNAME=tester SANDBOX_HOME=/Users/tester
export GENERATED_DIR="$TMP/gen"; mkdir -p "$GENERATED_DIR"
export TMPDIR="$TMP/tmpdir"; mkdir -p "$TMPDIR"
export POLICY_FILE="" MCP_CONFIG_FILE="" SANDBOX_SEATBELT_DENY=""
# Empty specification arrays (the launcher normally fills these).
TOOL_VOLUME_ARGS=(); GIT_VOLUME_ARGS=(); EXTRA_MOUNT_VOLUME_ARGS=()
TOOL_ENV_ARGS=(); GIT_ENV_ARGS=(); GIT_MODE_ENV_ARGS=()
PROXY_ENV_ARGS=(); HOST_SETTINGS_ENV_ARGS=(); BROWSER_ENV_ARGS=()
TOOL_DEFAULT_ARGS=(); TOOL_USER_ARGS=()
WS_CANON="$(host_canonicalize_path "$WS")"
HOME_CANON="$(host_canonicalize_path "$HOME_DIR")"

# A fake sandbox-exec: probes succeed, and launcher runs record argv + env
# then execute the requested tool.
cat > "$SEATBELT_EXEC" <<'EOF'
#!/bin/bash
if [[ "$1" == "-p" ]]; then
  case "$2" in
    *"(deny default)"*) exit 1 ;;
    *) exit 0 ;;
  esac
fi
if [[ "$1" == "-f" ]]; then
  printf '%s\0' "$@" > "$SEATBELT_CAPTURE"
  env > "$SEATBELT_ENV_CAPTURE"
  shift 2
  exec "$@"
fi
exit 0
EOF
chmod +x "$SEATBELT_EXEC"

# --- Profile structure: base + generated order, grants, denies last ---
SEATBELT_DENY_PATHS=()
seatbelt_collect_denies
seatbelt_collect_grants \
  -v "$HOME_DIR/.claude:/Users/tester/.claude" \
  -v "$HOME_DIR/.claude.json:/Users/tester/.claude.json" \
  -v "$TMP/ro:/opt/ro:ro" \
  -v "$WS:/opt/ws:rw"
seatbelt_generate_profile "$TMP/profile.sb"

profile="$(cat "$TMP/profile.sb")"
[[ "$profile" == "(version 1)"* ]] && ok "seatbelt profile starts with (version 1)" || bad "seatbelt profile header"
grep -q '^(deny default' "$TMP/profile.sb" &&
  ok "seatbelt profile denies by default" || bad "seatbelt profile deny default"
# Reads are broadened before writes; denies come last.
read_line="$(grep -n '^(allow file-read\* file-test-existence)' "$TMP/profile.sb" | head -1 | cut -d: -f1)"
write_line="$(grep -n '^; File write' "$TMP/profile.sb" | head -1 | cut -d: -f1)"
deny_line="$(grep -n '^; Secret denies' "$TMP/profile.sb" | head -1 | cut -d: -f1)"
[[ -n "$read_line" && -n "$write_line" && -n "$deny_line" && "$read_line" -lt "$write_line" && "$write_line" -lt "$deny_line" ]] &&
  ok "seatbelt profile order: read < write < deny" ||
  bad "seatbelt profile order ($read_line/$write_line/$deny_line)"

grep -qF "(subpath \"$WS_CANON\")" "$TMP/profile.sb" &&
  ok "seatbelt profile makes the workspace writable" || bad "seatbelt profile workspace grant"
grep -qF "(subpath \"$HOME_CANON/.claude\")" "$TMP/profile.sb" &&
  ok "seatbelt profile makes tool config writable" || bad "seatbelt profile tool-config grant"
! grep -qF "(subpath \"$TMP/ro\")" "$TMP/profile.sb" &&
  ok "seatbelt profile gives no write grant to :ro mounts" || bad "seatbelt profile ro grant leaked"

# Cache passthrough (mounts.language_caches / mounts.xdg_cache, mode: rw)
# becomes a write grant at the real host cache path.
mkdir -p "$HOME_DIR/.npm" "$HOME_DIR/.cache"
SANDBOX_EXTRA_MOUNTS_ENABLED=true
SANDBOX_AUTO_GIT_WORKTREE=false
SANDBOX_AUTO_SYMLINKS=false
SANDBOX_LANGUAGE_CACHES_ENABLED=true
SANDBOX_LANGUAGE_CACHES_MODE=rw
SANDBOX_XDG_CACHE_ENABLED=true
SANDBOX_XDG_CACHE_MODE=rw
WORKSPACE_CONFIG_VALID=false
USER_CONFIG_VALID=false
RUNTIME=seatbelt
EXTRA_MOUNT_VOLUME_ARGS=()
configure_auto_mounts
seatbelt_collect_grants "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
seatbelt_generate_profile "$TMP/cache.sb"
grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/.npm")\")" "$TMP/cache.sb" &&
  ok "seatbelt language cache passthrough grants the real cache path rw" ||
  bad "seatbelt language cache passthrough grant"
grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/.cache")\")" "$TMP/cache.sb" &&
  ok "seatbelt xdg cache passthrough grants the real cache root rw" ||
  bad "seatbelt xdg cache passthrough grant"
# Android passthrough: the macOS SDK default plus ~/.android become write
# grants, and the detected SDK path is exported into the sandbox environment.
# Explicit env vars would win over the macOS default, so clear them first.
unset ANDROID_HOME ANDROID_SDK_ROOT ANDROID_NDK_HOME ANDROID_NDK_ROOT
mkdir -p "$HOME_DIR/Library/Android/sdk" "$HOME_DIR/.android"
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=rw
SANDBOX_LANGUAGE_CACHES_ENABLED=false
SANDBOX_EXTRA_MOUNTS_ENABLED=true
SANDBOX_AUTO_GIT_WORKTREE=false
SANDBOX_AUTO_SYMLINKS=false
RUNTIME=seatbelt
EXTRA_MOUNT_VOLUME_ARGS=()
configure_auto_mounts
seatbelt_collect_grants "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
seatbelt_generate_profile "$TMP/android.sb"
grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/Library/Android/sdk")\")" "$TMP/android.sb" &&
  ok "seatbelt android passthrough grants the SDK rw" ||
  bad "seatbelt android passthrough SDK grant"
grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/.android")\")" "$TMP/android.sb" &&
  ok "seatbelt android passthrough grants ~/.android rw" ||
  bad "seatbelt android passthrough .android grant"
# Gradle's user home is broader than the wrapper distributions that are mounted:
# it writes native libraries, daemon/worker state, toolchain JDKs, notifications,
# and temp files at the root. Seatbelt must grant the whole home, not only the
# mounted leaves. The Kotlin/Native dir is granted even when missing so a first
# build can create it.
grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/.gradle")\")" "$TMP/android.sb" &&
  ok "seatbelt android passthrough grants the whole Gradle home rw" ||
  bad "seatbelt android passthrough Gradle home grant"
grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/.konan")\")" "$TMP/android.sb" &&
  ok "seatbelt android passthrough grants a missing ~/.konan rw" ||
  bad "seatbelt android passthrough .konan grant"
# The macOS emulator stages temp files outside ~/.android.
grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/Library/Caches/TemporaryItems")\")" "$TMP/android.sb" &&
  ok "seatbelt android passthrough grants the emulator temp dir rw" ||
  bad "seatbelt android passthrough emulator temp dir grant"
# The emulator console token lives in the real home; it is granted as a literal
# (a file may be created on first use, and a rotated token stays writable).
grep -qF "(literal \"$(host_canonicalize_path "$HOME_DIR/.emulator_console_auth_token")\")" "$TMP/android.sb" &&
  ok "seatbelt android passthrough grants the emulator console token literally" ||
  bad "seatbelt android passthrough emulator console token grant"
ANDROID_ENV_JOINED="$(printf '<%s>' "${AUTO_ENV_ARGS[@]}")"
[[ "$ANDROID_ENV_JOINED" == *"<ANDROID_HOME=$HOME_DIR/Library/Android/sdk>"* ]] &&
  ok "seatbelt android passthrough records the detected SDK path" ||
  bad "seatbelt android passthrough SDK env ($ANDROID_ENV_JOINED)"
SEATBELT_GENERATED_DIR="$GENERATED_DIR"
SEATBELT_ENV_ASSIGNMENTS=()
seatbelt_prepare_env
ANDROID_ENV_JOINED="$(printf '<%s>' "${SEATBELT_ENV_ASSIGNMENTS[@]}")"
[[ "$ANDROID_ENV_JOINED" == *"<ANDROID_HOME=$HOME_DIR/Library/Android/sdk>"* &&
   "$ANDROID_ENV_JOINED" == *"<ANDROID_SDK_ROOT=$HOME_DIR/Library/Android/sdk>"* ]] &&
  ok "seatbelt env forwards the Android SDK path" ||
  bad "seatbelt env Android SDK path ($ANDROID_ENV_JOINED)"
unset SANDBOX_ANDROID_ENABLED SANDBOX_ANDROID_MODE
unset SANDBOX_LANGUAGE_CACHES_ENABLED SANDBOX_LANGUAGE_CACHES_MODE
unset SANDBOX_XDG_CACHE_ENABLED SANDBOX_XDG_CACHE_MODE
unset SANDBOX_EXTRA_MOUNTS_ENABLED SANDBOX_AUTO_GIT_WORKTREE SANDBOX_AUTO_SYMLINKS RUNTIME
AUTO_ENV_ARGS=()
EXTRA_MOUNT_VOLUME_ARGS=()

# configure_auto_mounts reads the global switches, so restore the ones the
# block above cleared for the two Android edge-case checks.
SANDBOX_EXTRA_MOUNTS_ENABLED=true
SANDBOX_AUTO_GIT_WORKTREE=false
SANDBOX_AUTO_SYMLINKS=false
RUNTIME=seatbelt

# mode: ro reuses the SDK without granting Android writes, including the broad
# Gradle home / emulator temp grants.
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=ro
SANDBOX_LANGUAGE_CACHES_ENABLED=false
EXTRA_MOUNT_VOLUME_ARGS=()
AUTO_ENV_ARGS=()
configure_auto_mounts
seatbelt_collect_grants "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
seatbelt_generate_profile "$TMP/android-ro.sb"
! grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/.gradle")\")" "$TMP/android-ro.sb" &&
  ! grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/Library/Caches/TemporaryItems")\")" "$TMP/android-ro.sb" &&
  ok "seatbelt android mode ro grants no Gradle/emulator writes" ||
  bad "seatbelt android mode ro write grant leaked"
unset SANDBOX_ANDROID_ENABLED SANDBOX_ANDROID_MODE SANDBOX_LANGUAGE_CACHES_ENABLED

# No detected Android tooling means no Android grants: a plain sandbox must not
# open the Gradle home or emulator temp dir for every macOS user.
EMPTY_HOME="$TMP/empty-home"; mkdir -p "$EMPTY_HOME"
EMPTY_WS="$TMP/empty-ws"; mkdir -p "$EMPTY_WS"
HOME="$EMPTY_HOME"
WORKSPACE_DIR="$EMPTY_WS"
export ANDROID_HOME="$TMP/missing-sdk" ANDROID_NDK_HOME="$TMP/missing-ndk"
SANDBOX_ANDROID_ENABLED=true
SANDBOX_ANDROID_MODE=rw
EXTRA_MOUNT_VOLUME_ARGS=()
AUTO_ENV_ARGS=()
configure_auto_mounts
seatbelt_collect_grants "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
seatbelt_generate_profile "$TMP/android-none.sb"
! grep -qF "(subpath \"$(host_canonicalize_path "$EMPTY_HOME/.gradle")\")" "$TMP/android-none.sb" &&
  ! grep -qF "(subpath \"$(host_canonicalize_path "$EMPTY_HOME/Library/Caches/TemporaryItems")\")" "$TMP/android-none.sb" &&
  ok "seatbelt android grants appear only when Android tooling exists" ||
  bad "seatbelt android grant leaked on a plain host"
unset ANDROID_HOME ANDROID_NDK_HOME SANDBOX_ANDROID_ENABLED SANDBOX_ANDROID_MODE
HOME="$HOME_DIR"
WORKSPACE_DIR="$WS"
grep -qF "(literal \"$HOME_CANON/.claude.json\")" "$TMP/profile.sb" &&
  ok "seatbelt profile grants a writable file literally" || bad "seatbelt profile file grant"
expected_sibling_regex="(regex #\"^$(seatbelt_regex_quote "$HOME_CANON/.claude.json")\\.[^/]+$\")"
grep -qF "$expected_sibling_regex" "$TMP/profile.sb" &&
  ok "seatbelt profile allows adjacent lock/temp files" || bad "seatbelt profile sibling regex"
grep -qF "(deny file-read* (subpath \"$HOME_CANON/.ssh\"))" "$TMP/profile.sb" &&
  ok "seatbelt profile denies secret reads last" || bad "seatbelt profile secret deny"
grep -qF "(deny file-write-unlink (subpath \"$HOME_CANON/.ssh\"))" "$TMP/profile.sb" &&
  ok "seatbelt profile denies moving secrets out" || bad "seatbelt profile secret unlink deny"

# Paths with spaces and quotes must round-trip through SBPL quoting.
QUOTED_DIR="$TMP/dir with \"quote\""
mkdir -p "$QUOTED_DIR"
seatbelt_collect_grants -v "$QUOTED_DIR:/opt/quoted:rw"
seatbelt_generate_profile "$TMP/quoted.sb"
quoted_filter="(subpath $(seatbelt_sbpl_quote "$(host_canonicalize_path "$QUOTED_DIR")"))"
grep -qF "$quoted_filter" "$TMP/quoted.sb" &&
  ok "seatbelt profile quotes paths with spaces and quotes" || bad "seatbelt profile path quoting"
awk '
  BEGIN { depth = 0; instr = 0; esc = 0; bad = 0 }
  {
    n = length($0)
    for (i = 1; i <= n; i++) {
      c = substr($0, i, 1)
      if (instr) {
        if (esc) esc = 0
        else if (c == "\\") esc = 1
        else if (c == "\"") instr = 0
        continue
      }
      if (c == ";") break
      if (c == "\"") { instr = 1; continue }
      if (c == "(") depth++
      else if (c == ")") { depth--; if (depth < 0) bad = 1 }
    }
  }
  END { exit (depth != 0 || instr || bad) }
' "$TMP/quoted.sb" && ok "seatbelt profile stays balanced with quoted paths" ||
  bad "seatbelt profile balance with quoted paths"

# Configured tool paths are granted even before the tool creates them.
SELECTED_TOOL=opencode
CLAUDE_CONFIG_PASSTHROUGH=true
CLAUDE_CONFIG_DIR="$HOME_DIR/.claude-fresh"
CLAUDE_CONFIG_FILE="$HOME_DIR/.claude-fresh.json"
CODEX_CONFIG_PASSTHROUGH=true
CODEX_CONFIG_DIR="$HOME_DIR/.codex-fresh"
OPENCODE_CONFIG_PASSTHROUGH=true
OPENCODE_DATA_PASSTHROUGH=true
OPENCODE_CACHE_PASSTHROUGH=true
OPENCODE_STATE_PASSTHROUGH=true
OPENCODE_CONFIG_DIR="$HOME_DIR/.config-fresh/opencode"
OPENCODE_DATA_DIR="$HOME_DIR/.data-fresh/opencode"
OPENCODE_CACHE_DIR="$HOME_DIR/.cache-fresh/opencode"
OPENCODE_STATE_DIR="$HOME_DIR/.state-fresh/opencode"
seatbelt_collect_grants
seatbelt_grant_configured_tool_paths
seatbelt_generate_profile "$TMP/fresh.sb"
grep -qF "(subpath \"$(host_canonicalize_path "$CLAUDE_CONFIG_DIR")\")" "$TMP/fresh.sb" &&
  ok "seatbelt profile grants an absent tool config dir" || bad "seatbelt profile absent config dir"
grep -qF "(literal \"$(host_canonicalize_path "$CLAUDE_CONFIG_FILE")\")" "$TMP/fresh.sb" &&
  ok "seatbelt profile grants an absent tool config file" || bad "seatbelt profile absent config file"
grep -qF "(subpath \"$(host_canonicalize_path "$OPENCODE_CACHE_DIR")\")" "$TMP/fresh.sb" &&
  ok "seatbelt profile grants absent tool cache dirs" || bad "seatbelt profile absent cache dir"
grep -qF "(subpath \"$(host_canonicalize_path "$OPENCODE_STATE_DIR")\")" "$TMP/fresh.sb" &&
  ok "seatbelt profile grants an absent OpenCode state dir" || bad "seatbelt profile absent state dir"
unset SELECTED_TOOL CLAUDE_CONFIG_PASSTHROUGH CLAUDE_CONFIG_DIR CLAUDE_CONFIG_FILE \
  CODEX_CONFIG_PASSTHROUGH CODEX_CONFIG_DIR \
  OPENCODE_CONFIG_PASSTHROUGH OPENCODE_DATA_PASSTHROUGH OPENCODE_CACHE_PASSTHROUGH OPENCODE_STATE_PASSTHROUGH \
  OPENCODE_CONFIG_DIR OPENCODE_DATA_DIR OPENCODE_CACHE_DIR OPENCODE_STATE_DIR

# OpenCode keeps locks and prompt history in its XDG state directory and aborts
# if it cannot create them; the Seatbelt backend must grant that directory.
# Unlike bwrap/docker there is no mount to skip, so passthrough off cannot
# redirect the real path and the grant is unconditional.
SELECTED_TOOL=opencode
OPENCODE_CONFIG_PASSTHROUGH=false
OPENCODE_DATA_PASSTHROUGH=false
OPENCODE_CACHE_PASSTHROUGH=false
OPENCODE_STATE_PASSTHROUGH=false
unset XDG_STATE_HOME OPENCODE_STATE_DIR
seatbelt_collect_grants
seatbelt_grant_configured_tool_paths
seatbelt_generate_profile "$TMP/opencode-state.sb"
grep -qF "(subpath \"$(host_canonicalize_path "$HOME_DIR/.local/state/opencode")\")" "$TMP/opencode-state.sb" &&
  ok "seatbelt profile grants OpenCode's state dir even with passthrough off" ||
  bad "seatbelt profile OpenCode state dir grant"
XDG_STATE_HOME="$STATE"
SEATBELT_WRITE_DIRS=()
seatbelt_grant_configured_tool_paths
seatbelt_generate_profile "$TMP/opencode-state-custom.sb"
grep -qF "(subpath \"$(host_canonicalize_path "$STATE/opencode")\")" "$TMP/opencode-state-custom.sb" &&
  ok "seatbelt profile follows XDG_STATE_HOME for OpenCode state" ||
  bad "seatbelt profile XDG_STATE_HOME state grant"
OPENCODE_STATE_DIR="$STATE/custom-state/opencode"
SEATBELT_WRITE_DIRS=()
seatbelt_grant_configured_tool_paths
seatbelt_generate_profile "$TMP/opencode-state-dir.sb"
grep -qF "(subpath \"$(host_canonicalize_path "$OPENCODE_STATE_DIR")\")" "$TMP/opencode-state-dir.sb" &&
  ok "seatbelt profile follows OPENCODE_STATE_DIR for OpenCode state" ||
  bad "seatbelt profile OPENCODE_STATE_DIR state grant"
# OpenCode appends `opencode` to XDG_STATE_HOME, so a custom state dir only
# takes effect if the seatbelt environment points XDG_STATE_HOME at its parent.
SEATBELT_GENERATED_DIR="$GENERATED_DIR"
SEATBELT_ENV_ASSIGNMENTS=()
seatbelt_prepare_env
env_joined="$(printf '<%s>' "${SEATBELT_ENV_ASSIGNMENTS[@]}")"
[[ "$env_joined" == *"<XDG_STATE_HOME=$STATE/custom-state>"* ]] &&
  ok "seatbelt env points OpenCode at a custom state dir" ||
  bad "seatbelt env custom OpenCode state home ($env_joined)"
SELECTED_TOOL=claude
SEATBELT_WRITE_DIRS=()
seatbelt_grant_configured_tool_paths
seatbelt_generate_profile "$TMP/claude-state.sb"
! grep -qF "/opencode" "$TMP/claude-state.sb" &&
  ok "seatbelt profile grants no OpenCode state dir for other tools" ||
  bad "seatbelt profile leaked OpenCode state grant"
unset SELECTED_TOOL XDG_STATE_HOME OPENCODE_STATE_DIR OPENCODE_CONFIG_PASSTHROUGH \
  OPENCODE_DATA_PASSTHROUGH OPENCODE_CACHE_PASSTHROUGH OPENCODE_STATE_PASSTHROUGH

# S-expression sanity: balanced parens, no unclosed string. `;` starts an
# SBPL comment; `#"..."` raw strings are treated as strings too.
awk '
  BEGIN { depth = 0; instr = 0; esc = 0; bad = 0 }
  {
    n = length($0)
    for (i = 1; i <= n; i++) {
      c = substr($0, i, 1)
      if (instr) {
        if (esc) esc = 0
        else if (c == "\\") esc = 1
        else if (c == "\"") instr = 0
        continue
      }
      if (c == ";") break
      if (c == "\"") { instr = 1; continue }
      if (c == "(") depth++
      else if (c == ")") { depth--; if (depth < 0) bad = 1 }
    }
  }
  END { exit (depth != 0 || instr || bad) }
' "$TMP/profile.sb" && ok "seatbelt profile is balanced SBPL" || bad "seatbelt profile balance"

# A newline in a path is rejected rather than corrupting the profile.
if ( seatbelt_deny_add $'bad\npath' ) 2>/dev/null; then
  bad "seatbelt profile rejects newline in a path"
else
  ok "seatbelt profile rejects newline in a path"
fi
if ( seatbelt_deny_add $'bad\rpath' ) 2>/dev/null; then
  bad "seatbelt profile rejects control bytes in a path"
else
  ok "seatbelt profile rejects control bytes in a path"
fi

# Non-ASCII (UTF-8) paths are legal: only control bytes are unrepresentable.
# bash 3.2's `printf '%d' "'$c"` reads just the first byte of a multibyte
# character and signs it, so a naive check mistakes 报销 for a control byte.
UNICODE_DIR="$TMP/报销/工作区"
mkdir -p "$UNICODE_DIR"
if _seatbelt_check_path "$UNICODE_DIR"; then
  ok "seatbelt path check accepts non-ASCII characters"
else
  bad "seatbelt path check rejects non-ASCII characters"
fi
SEATBELT_WRITE_DIRS=("$(host_canonicalize_path "$UNICODE_DIR")")
SEATBELT_WRITE_FILES=(); SEATBELT_DENY_PATHS=()
if seatbelt_generate_profile "$TMP/unicode.sb"; then
  ok "seatbelt profile generation accepts a non-ASCII writable root"
else
  bad "seatbelt profile generation rejects a non-ASCII writable root"
fi
grep -qF "(subpath \"$(host_canonicalize_path "$UNICODE_DIR")\")" "$TMP/unicode.sb" 2>/dev/null &&
  ok "seatbelt profile quotes a non-ASCII writable root" ||
  bad "seatbelt profile non-ASCII writable root"

# --- argv/env assembly: pinned binary, profile file, no secrets in argv ---
SEATBELT_WRITE_DIRS=(); SEATBELT_WRITE_FILES=(); SEATBELT_DENY_PATHS=()
seatbelt_collect_denies
seatbelt_prepare_git
SEATBELT_ENV_ASSIGNMENTS=()
SANDBOX_INFO_FILE="$TMP/ai-sandbox-info.md"
seatbelt_prepare_env
seatbelt_assemble "/usr/local/bin/claude" --dangerously-skip-permissions

assert_eq "seatbelt argv executable" "$SEATBELT_EXEC" "${SEATBELT_ALL_ARGS[0]}"
assert_eq "seatbelt argv profile flag" "-f" "${SEATBELT_ALL_ARGS[1]}"
assert_eq "seatbelt argv profile path" "$GENERATED_DIR/profile.sb" "${SEATBELT_ALL_ARGS[2]}"
assert_eq "seatbelt argv tool path" "/usr/local/bin/claude" "${SEATBELT_ALL_ARGS[3]}"
env_joined="$(printf '<%s>' "${SEATBELT_ENV_ASSIGNMENTS[@]}")"
[[ "$env_joined" == *"<IS_SANDBOX=1>"* ]] && ok "seatbelt env sets IS_SANDBOX" || bad "seatbelt env IS_SANDBOX"
unset SANDBOX_INFO_FILE
[[ "$env_joined" == *"<GIT_CONFIG_SYSTEM=$GENERATED_DIR/gitconfig>"* ]] &&
  ok "seatbelt env sets the generated system gitconfig" || bad "seatbelt env gitconfig"
[[ "$env_joined" == *"<PATH=$GENERATED_DIR/bin:"* ]] &&
  ok "seatbelt env puts the wrapper first on PATH" || bad "seatbelt env PATH"
SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH=false
seatbelt_prepare_env
env_joined="$(printf '<%s>' "${SEATBELT_ENV_ASSIGNMENTS[@]}")"
[[ "$env_joined" == *"<GIT_CONFIG_GLOBAL=/dev/null>"* ]] &&
  ok "seatbelt env disables host git config when passthrough is off" ||
  bad "seatbelt env git config passthrough off"
SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH=true
seatbelt_prepare_env
[[ -x "$GENERATED_DIR/bin/git" ]] && ok "seatbelt installs the git wrapper" || bad "seatbelt git wrapper"
[[ -x "$GENERATED_DIR/bin/ai-sandbox-ssh" ]] &&
  ok "seatbelt installs the ssh wrapper" || bad "seatbelt ssh wrapper"
[[ "$(cat "$GENERATED_DIR/gitconfig")" == *"sshCommand = $GENERATED_DIR/bin/ai-sandbox-ssh"* ]] &&
  ok "seatbelt gitconfig routes ssh through the push-rejecting wrapper" ||
  bad "seatbelt gitconfig sshCommand"
[[ "$(cat "$GENERATED_DIR/gitconfig")" == *"pushInsteadOf = https://github.com/"* ]] &&
  ok "seatbelt gitconfig rewrites GitHub push URLs" || bad "seatbelt gitconfig push rewrite"
if grep -q "^[[:space:]]*insteadOf" "$GENERATED_DIR/gitconfig"; then
  bad "seatbelt gitconfig rewrites fetch URLs too (insteadOf is push-breaking)"
else
  ok "seatbelt gitconfig leaves fetch URLs alone"
fi

# Secrets stay out of argv even when forwarded as environment.
TOOL_ENV_ARGS=(-e 'ANTHROPIC_API_KEY=sk-secret')
PROXY_ENV_ARGS=(-e 'HTTPS_PROXY=http://user:secret@proxy')
seatbelt_env_from_specs "${TOOL_ENV_ARGS[@]}" "${PROXY_ENV_ARGS[@]}"
argv_joined="$(printf '<%s>' "${SEATBELT_ALL_ARGS[@]}")"
[[ "$argv_joined" != *"sk-secret"* && "$argv_joined" != *"secret@proxy"* ]] &&
  ok "seatbelt argv never contains credentials" || bad "seatbelt argv leaked credentials"
env_joined="$(printf '<%s>' "${SEATBELT_ENV_ASSIGNMENTS[@]}")"
[[ "$env_joined" == *"<ANTHROPIC_API_KEY=sk-secret>"* ]] &&
  ok "seatbelt forwards tool env in-process" || bad "seatbelt tool env forwarding"

# The full assemble path keeps credentials out of argv too.
TOOL_ENV_ARGS=(-e 'ANTHROPIC_API_KEY=sk-assemble-secret')
PROXY_ENV_ARGS=(-e 'HTTPS_PROXY=http://user:assemble-secret@proxy')
seatbelt_assemble "/usr/local/bin/claude"
argv_joined="$(printf '<%s>' "${SEATBELT_ALL_ARGS[@]}")"
[[ "$argv_joined" != *"sk-assemble-secret"* && "$argv_joined" != *"assemble-secret@proxy"* ]] &&
  ok "seatbelt assemble never puts credentials in argv" || bad "seatbelt assemble leaked credentials"
env_joined="$(printf '<%s>' "${SEATBELT_ENV_ASSIGNMENTS[@]}")"
[[ "$env_joined" == *"<ANTHROPIC_API_KEY=sk-assemble-secret>"* ]] &&
  ok "seatbelt assemble forwards credentials via env" || bad "seatbelt assemble env forwarding"

unset TOOL_ENV_ARGS PROXY_ENV_ARGS

# Auto-detected symlink targets add a write grant under Seatbelt only when the
# target mode is rw; the default ro adds no rule (reads are already open).
AUTO_SB_TARGET="$TMP/skill-target"; mkdir -p "$AUTO_SB_TARGET"
ln -sfn "$AUTO_SB_TARGET" "$WS/auto-skill-link"
AUTO_SB_STATE="$TMP/auto-sb"; mkdir -p "$AUTO_SB_STATE"
WORKSPACE_DIR="$WS"
RUNTIME=seatbelt
SANDBOX_EXTRA_MOUNTS_ENABLED=true
SANDBOX_AUTO_GIT_WORKTREE=false
SANDBOX_AUTO_SYMLINKS=true
SANDBOX_AUTO_SYMLINKS_DEPTH=1
SANDBOX_LANGUAGE_CACHES_ENABLED=false
SANDBOX_ANDROID_ENABLED=false
SANDBOX_XDG_CACHE_ENABLED=false
WORKSPACE_CONFIG_VALID=false
USER_CONFIG_VALID=false
unset SANDBOX_AUTO_SYMLINKS_MODE
EXTRA_MOUNT_VOLUME_ARGS=()
configure_auto_mounts
seatbelt_collect_grants "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
seatbelt_generate_profile "$AUTO_SB_STATE/symlink-ro.sb"
! grep -qF "(subpath \"$(host_canonicalize_path "$AUTO_SB_TARGET")\")" "$AUTO_SB_STATE/symlink-ro.sb" &&
  ok "seatbelt auto symlink: default ro target adds no write grant" ||
  bad "seatbelt auto symlink: default ro target leaked a write grant"

EXTRA_MOUNT_VOLUME_ARGS=()
SANDBOX_AUTO_SYMLINKS_MODE=rw
configure_auto_mounts
seatbelt_collect_grants "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
seatbelt_generate_profile "$AUTO_SB_STATE/symlink-rw.sb"
grep -qF "(subpath \"$(host_canonicalize_path "$AUTO_SB_TARGET")\")" "$AUTO_SB_STATE/symlink-rw.sb" &&
  ok "seatbelt auto symlink: mode rw grants the target directory" ||
  bad "seatbelt auto symlink: mode rw target write grant missing"
unset SANDBOX_AUTO_SYMLINKS_MODE
rm -f "$WS/auto-skill-link"
unset SANDBOX_EXTRA_MOUNTS_ENABLED SANDBOX_AUTO_GIT_WORKTREE SANDBOX_AUTO_SYMLINKS \
  SANDBOX_AUTO_SYMLINKS_DEPTH SANDBOX_LANGUAGE_CACHES_ENABLED SANDBOX_ANDROID_ENABLED \
  SANDBOX_XDG_CACHE_ENABLED RUNTIME

# --- availability ---
cat > "$SEATBELT_EXEC" <<'EOF'
#!/bin/bash
for a in "$@"; do
  case "$a" in
    *"(deny default)"*) exit 1 ;;
    *"(allow default)"*) exit 0 ;;
  esac
done
exit 0
EOF
chmod +x "$SEATBELT_EXEC"
seatbelt_available && ok "seatbelt: available when the probe passes" || bad "seatbelt: probe pass"
printf '#!/bin/bash\nexit 0\n' > "$SEATBELT_EXEC"; chmod +x "$SEATBELT_EXEC"
seatbelt_available 2>/dev/null && bad "seatbelt: a non-enforcing sandbox-exec is rejected" ||
  ok "seatbelt: a non-enforcing sandbox-exec is rejected"
rm -f "$SEATBELT_EXEC"
seatbelt_available 2>/dev/null && bad "seatbelt: missing binary is rejected" ||
  ok "seatbelt: missing binary is rejected"

# --- End-to-end dispatch: on a macOS platform, the launcher runs the host tool
# inside the assembled Seatbelt sandbox and never touches Docker ---
cat > "$SEATBELT_EXEC" <<'EOF'
#!/bin/bash
if [[ "$1" == "-p" ]]; then
  case "$2" in
    *"(deny default)"*) exit 1 ;;
    *) exit 0 ;;
  esac
fi
if [[ "$1" == "-f" ]]; then
  printf '%s\0' "$@" > "$SEATBELT_CAPTURE"
  env > "$SEATBELT_ENV_CAPTURE"
  shift 2
  exec "$@"
fi
exit 0
EOF
chmod +x "$SEATBELT_EXEC"
cat > "$TMP/bin/claude" <<'EOF'
#!/bin/sh
printf 'IS_SANDBOX=%s PWD=%s GIT_CONFIG_SYSTEM=%s\n' "$IS_SANDBOX" "$PWD" "$GIT_CONFIG_SYSTEM"
EOF
chmod +x "$TMP/bin/claude"
E2E_HOME="$TMP/e2e-home"; mkdir -p "$E2E_HOME"
out="$(HOME="$E2E_HOME" XDG_CONFIG_HOME="$E2E_HOME/.config" \
  PATH="$TMP/bin:$PATH" SEATBELT_CAPTURE="$TMP/e2e-argv" SEATBELT_ENV_CAPTURE="$TMP/e2e-env" \
  AI_SANDBOX_PLATFORM=macos AI_SANDBOX_DIR="$ROOT/share/ai-sandbox" \
  SANDBOX_RUNTIME=seatbelt SANDBOX_PROGRESS=false SANDBOX_CLEANUP=false \
  SANDBOX_UID=501 SANDBOX_GID=20 SANDBOX_USERNAME=tester SANDBOX_HOME=/Users/tester \
  SANDBOX_PROXY_ENV_PASSTHROUGH=false \
  bash "$LAUNCHER" --runtime seatbelt --tool claude "$WS" -- 2>&1 || true)"
[[ "$out" == *"IS_SANDBOX=1"* && "$out" == *"PWD=$WS"* ]] &&
  ok "seatbelt e2e: host tool runs inside the sandbox with IS_SANDBOX and cwd" ||
  bad "seatbelt e2e: sandbox run ($out)"
printf '%s\n' "$out" | grep -qE 'GIT_CONFIG_SYSTEM=/.+' &&
  ok "seatbelt e2e: generated gitconfig reaches the tool" || bad "seatbelt e2e: gitconfig env ($out)"
tr '\0' ' ' < "$TMP/e2e-argv" | grep -qE -- '-f /[^ ]*/profile\.sb' &&
  ok "seatbelt e2e: profile lives in a generated directory" ||
  bad "seatbelt e2e: profile path ($(tr '\0' ' ' < "$TMP/e2e-argv" 2>/dev/null))"

# --- Darwin-only integration (skipped elsewhere) ---
if [[ "$(uname -s)" == Darwin && -x /usr/bin/sandbox-exec ]]; then
  REAL_HOME="$HOME"; export HOME="$TMP/realhome"; mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
  printf 'secret\n' > "$HOME/.ssh/id_test"
  export WORKSPACE_DIR="$WS"
  SEATBELT_WRITE_DIRS=(); SEATBELT_WRITE_FILES=(); SEATBELT_DENY_PATHS=()
  seatbelt_collect_denies
  seatbelt_collect_grants
  seatbelt_generate_profile "$TMP/real.sb"
  if /usr/bin/sandbox-exec -f "$TMP/real.sb" /bin/sh -c \
      "printf ok > '$WS/probe'; touch '$TMP/escape' 2>/dev/null"; then
    :
  fi
  [[ -f "$WS/probe" ]] && ok "seatbelt integration: workspace writable" || bad "seatbelt integration: workspace writable"
  [[ ! -e "$TMP/escape" ]] && ok "seatbelt integration: outside write blocked" || bad "seatbelt integration: outside write blocked"
  ln -sfn "$TMP" "$WS/escape-link"
  /usr/bin/sandbox-exec -f "$TMP/real.sb" /bin/sh -c \
    "printf x > '$WS/escape-link/escape-through-link' 2>/dev/null" || true
  [[ ! -e "$TMP/escape-through-link" ]] &&
    ok "seatbelt integration: symlinked outside write blocked" ||
    bad "seatbelt integration: symlink escape"
  if /usr/bin/sandbox-exec -f "$TMP/real.sb" /bin/cat "$HOME/.ssh/id_test" >/dev/null 2>&1; then
    bad "seatbelt integration: secret readable"
  else
    ok "seatbelt integration: secret unreadable"
  fi
  # OpenCode's state directory (locks, prompt history) is writable.
  OLD_XDG_STATE="${XDG_STATE_HOME:-}"; unset XDG_STATE_HOME
  SELECTED_TOOL=opencode
  SEATBELT_WRITE_DIRS=(); SEATBELT_WRITE_FILES=()
  seatbelt_collect_grants
  seatbelt_grant_configured_tool_paths
  seatbelt_generate_profile "$TMP/opencode.sb"
  /usr/bin/sandbox-exec -f "$TMP/opencode.sb" /bin/sh -c \
    "mkdir -p '$HOME/.local/state/opencode/locks'" >/dev/null 2>&1 || true
  [[ -d "$HOME/.local/state/opencode/locks" ]] &&
    ok "seatbelt integration: OpenCode state dir writable" ||
    bad "seatbelt integration: OpenCode state dir not writable"
  unset SELECTED_TOOL
  [[ -n "$OLD_XDG_STATE" ]] && export XDG_STATE_HOME="$OLD_XDG_STATE"
  export HOME="$REAL_HOME"
else
  skipmsg "real Seatbelt integration (not macOS)"
fi

echo "$pass passed, $fail failed, $skip skipped"
(( fail == 0 ))