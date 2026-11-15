# macOS Seatbelt Backend Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `ai-sandbox` and `oc-sandbox` work natively on macOS through the Seatbelt (`sandbox-exec`) backend, and select the right sandbox backend automatically per platform.

**Architecture:** Add a `seatbelt` renderer on the existing `-v`/`-e` specification seam, extract platform/probe/tool/grants helpers into `lib/host.sh`, and generalize the bwrap-only detached-server lifecycle into runtime-neutral `serve_*_host` functions. Docker behavior is frozen; bwrap behavior is frozen. The default runtime becomes `auto` (`linux: bwrap → docker`, `macos: seatbelt`, `other: docker`), with explicit values probed and never silently replaced.

**Tech Stack:** Bash (POSIX-ish, stock macOS bash 3.2 compatible), Docker Compose, bubblewrap, Apple Seatbelt/SBPL, `sandbox-exec(1)`, shell test scripts (`bash tests/run-all.sh`).

**Spec:** `docs/superpowers/specs/2026-11-15-macos-seatbelt-design.md`

## Global Constraints

- Pure shell + config data only: no compiled helper, no Node dependency, no new package manager.
- Every shipped shell script must run on stock macOS `/bin/bash` 3.2: no `mapfile`, `readarray`, `declare -A`, `local -A`, `wait -n`, `&>`, `&>>`, `${x^^}`, `${x,,}`.
- The Docker rendered command must stay byte-identical to `HEAD` when `--runtime docker` is selected; existing Docker assertions are the regression lock.
- bwrap argv must stay byte-identical after the `host.sh` extraction; `tests/bwrap/test.sh` and `tests/launcher/test.sh` bwrap sections are the lock.
- Never fall back to an unsandboxed run. `auto` failure is a hard error listing every candidate.
- Credentials (API keys, proxy passwords, server passwords) never appear in argv. Environment assignments are exported in-process, or read from a `0600` file for detached servers.
- The Seatbelt binary is pinned to `/usr/bin/sandbox-exec` (`SEATBELT_EXEC` is a test-only override).
- Seatbelt profile ordering is a contract: base rules, then broaden reads, then write allows, then secret denies last (Seatbelt is last-match-wins).
- `share/ai-sandbox/seatbelt/base.sbpl` is a stable data-file path, shipped by `install.sh` and `packaging/PKGBUILD`.
- Functions named in `docs/development.md` invariants must remain defined outside the main guard. Update that list in the same work.
- Docs land in this branch before the work is reported complete (README, config example, configuration/architecture/tradeoffs/development).
- Run `bash tests/run-all.sh` from the repo root; all suites must pass. A real macOS run is documented as pending manual verification in this environment.
- Commit in coherent units as the work progresses; amend rather than add `fix:`/`wip:` commits.

## Review Focus

- **Linux + bwrap installed but AppArmor-blocked:** plain `asb` must warn once and continue on Docker, not error out and never run unsandboxed. Pinned in Task 2's selection tests.
- **Host path with spaces, quotes, or a symlink:** profile generation must quote/escape correctly, canonicalize the resolved target, and neither corrupt SBPL nor silently drop a grant/deny. Pinned in Task 3's profile tests.
- **Agent writing outside the workspace on macOS, including via symlink:** must fail, while legitimate tool config/data/cache writes and `~/.claude.json`-adjacent lock files succeed. Pinned in Task 3's write-root tests and the Darwin-only integration test.
- **Detached server lifecycle interrupted or already dead:** state remains stoppable, `serve stop` is idempotent, and the password never enters argv. Pinned in Task 4's serve tests.
- **Stock bash 3.2:** `oc-sandbox list`, help, and completions must not use bash-4-only constructs. Pinned in Task 1's portability test.

---

### Task 1: Stock bash 3.2 portability

**Files:**
- Modify: `bin/oc-sandbox:666-767` (`oc_sandbox_list`)
- Modify: `share/ai-sandbox/lib/common.sh`, `share/ai-sandbox/lib/bwrap.sh` (portable `mktemp` templates)
- Test: `tests/portability/test.sh` (create)

**Interfaces:**
- Consumes: nothing new.
- Produces: a portability guard executable by `tests/run-all.sh`; `oc_sandbox_list` keeps its stdout table format unchanged.

- [ ] **Step 1: Write the failing portability test**

```bash
#!/bin/bash
# Fails when a shipped script uses a bash-4-only construct; macOS ships bash 3.2.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
fail=0
files=(
  "$ROOT/install.sh"
  "$ROOT"/bin/*
  "$ROOT"/share/ai-sandbox/lib/*.sh
  "$ROOT/share/ai-sandbox/git-wrapper"
  "$ROOT/share/ai-sandbox/playwright-mcp"
)
pattern='mapfile|readarray|declare[[:space:]]+-A|local[[:space:]]+-A|[&]>>?[[:space:]]|\$\{[A-Za-z_][A-Za-z0-9_]*(\^\^|,,)\}|wait[[:space:]]+-n'
for f in "${files[@]}"; do
  [[ -f "$f" ]] || continue
  hits="$(grep -nE "$pattern" "$f" | grep -vE '^[0-9]+:[[:space:]]*#')"
  if [[ -n "$hits" ]]; then
    echo "FAIL: bash-4-only construct in ${f#$ROOT/}:"
    printf '%s\n' "$hits"
    fail=1
  fi
done
if (( fail == 0 )); then
  echo "PASS: shipped scripts avoid bash-4-only constructs"
fi
exit "$fail"
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/portability/test.sh`
Expected: FAIL, naming `bin/oc-sandbox` lines with `local -A` and `mapfile`.

- [ ] **Step 3: Replace bash-4-only constructs and use portable mktemp templates**

Make the remaining temporary-file creation portable (BSD/macOS `mktemp` requires a template). In `share/ai-sandbox/lib/common.sh` replace the bare calls:

```bash
        POLICY_FILE="$(mktemp "${TMPDIR:-/tmp}/ai-sandbox-policy.XXXXXX")"
```

and

```bash
        MCP_CONFIG_FILE="$(mktemp "${TMPDIR:-/tmp}/ai-sandbox-mcp.XXXXXX")"
```

and in `share/ai-sandbox/lib/bwrap.sh`:

```bash
    BWRAP_GITCONFIG="$(mktemp "${TMPDIR:-/tmp}/ai-sandbox-gitconfig.XXXXXX")"
```

In `bin/oc-sandbox`, above `oc_sandbox_list`, add:

```bash
# True when NAME is already in the given list. Portable replacement for an
# associative-array membership test (bash 3.2 has no `local -A`).
_name_in() {  # NAME VALUE...
  local needle="$1" value
  shift
  for value in "$@"; do
    [[ "$value" == "$needle" ]] && return 0
  done
  return 1
}
```

In `oc_sandbox_list`, replace:

```bash
  local -A server_names=() ui_names=()
```

with:

```bash
  local -a server_names=() ui_names=()
```

Replace each insertion:

```bash
      server_names[$name]=1
```

with:

```bash
      _name_in "$name" "${server_names[@]}" || server_names+=("$name")
```

(and the `ui_names[$name]=1` assignment analogously), and replace the lookups:

```bash
    if [[ -n "${ui_names[$name]:-}" ]]; then link=openchamber; else link="-"; fi
```

with:

```bash
    if _name_in "$name" "${ui_names[@]}"; then link=openchamber; else link="-"; fi
```

and the matching `server_names` lookup analogously.

- [ ] **Step 4: Replace `mapfile` sorting**

Replace:

```bash
  mapfile -t out_rows < <(printf '%s\n' "${out_rows[@]}" | sort)
```

with:

```bash
  local sorted_rows
  sorted_rows="$(printf '%s\n' "${out_rows[@]}" | sort)"
  out_rows=()
  while IFS= read -r r; do
    [[ -n "$r" ]] && out_rows+=("$r")
  done <<< "$sorted_rows"
```

- [ ] **Step 5: Run the portability test and the full suite**

Run: `bash tests/portability/test.sh && bash tests/run-all.sh`
Expected: portability PASS; all 9 existing suites pass (the new suite makes 10).

- [ ] **Step 6: Commit**

```bash
git add bin/oc-sandbox share/ai-sandbox/lib/common.sh share/ai-sandbox/lib/bwrap.sh tests/portability/test.sh
git commit -m "fix(portability): support stock macOS bash 3.2 and BSD mktemp"
```

---

### Task 2: Platform detection, `auto` runtime selection, and shared host helpers

**Files:**
- Create: `share/ai-sandbox/lib/host.sh`
- Modify: `share/ai-sandbox/lib/common.sh:271-293, 471-531` (`resolve_runtime`, `resolve_read_home`, `launcher_init`)
- Modify: `share/ai-sandbox/lib/bwrap.sh:6-16` (delegate tool resolution)
- Modify: `bin/ai-sandbox:14-17, 41-46, 136-140, 233-250`
- Modify: `bin/oc-sandbox:14-17, 36-37, 154-157`
- Modify: `tests/launcher/test.sh` (helper env + selection tests)
- Modify: `tests/serve/test.sh`, `tests/openchamber/test.sh` (force Docker in Docker tests)
- Modify: `install.sh:35` (source list; final file list completed in Task 6)
- Test: `tests/launcher/test.sh` additions

**Interfaces:**
- Consumes: existing `launcher_error`, `warn_msg`, `resolve`, `PROG`.
- Produces:
  - globals `PLATFORM`, `RUNTIME`, `RUNTIME_PROBE_REASON`;
  - `host_platform`, `runtime_priority`, `runtime_supported`, `runtime_probe`, `select_runtime`, `runtime_is_host`, `host_resolve_tool TOOL RUNTIME`, `host_canonicalize_path PATH`, `host_write_grants ARGS...` (populates `GRANT_WRITE_DIRS`/`GRANT_WRITE_FILES`);
  - probes `docker_probe`, `bwrap_probe` (both set `RUNTIME_PROBE_REASON`), with `bwrap_available` preserving the verbose behavior.

- [ ] **Step 1: Write the failing selection tests**

Append to `tests/launcher/test.sh` before the end:

```bash
# --- Runtime selection: platform-aware auto and explicit validation ---
# Probe stubs: a directory whose bwrap/docker behave as requested.
make_probe_path() {  # DIR BWRAP_RC DOCKER_RC
    local dir="$1" brc="$2" drc="$3"
    mkdir -p "$dir"
    printf '#!/bin/sh\nexit %s\n' "$brc" > "$dir/bwrap"
    printf '#!/bin/sh\nexit %s\n' "$drc" > "$dir/docker"
    chmod +x "$dir/bwrap" "$dir/docker"
}

PLATFORM=linux
make_probe_path "$TMP_PROBE_OK" 0 0
PATH="$TMP_PROBE_OK:$OLD_PATH"
select_runtime auto >/dev/null 2>&1 && code=0 || code=$?
assert_eq "runtime: linux auto prefers bwrap" "0:${RUNTIME}" "$code:bwrap"

make_probe_path "$TMP_PROBE_FALLBACK" 1 0
PATH="$TMP_PROBE_FALLBACK:$OLD_PATH"
fallback_err="$(select_runtime auto 2>&1)" && code=0 || code=$?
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
```

Also add near the top, after `OLD_PATH` exists (or define it in this block):

```bash
OLD_PATH="$PATH"
TMP_PROBE_OK="$(mktemp -d)"; PROFILE_TMP_DIRS+=("$TMP_PROBE_OK")
TMP_PROBE_FALLBACK="$(mktemp -d)"; PROFILE_TMP_DIRS+=("$TMP_PROBE_FALLBACK")
TMP_PROBE_NONE="$(mktemp -d)"; PROFILE_TMP_DIRS+=("$TMP_PROBE_NONE")
TMP_PROBE_OTHER="$(mktemp -d)"; PROFILE_TMP_DIRS+=("$TMP_PROBE_OTHER")
```

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/launcher/test.sh 2>&1 | grep -E 'runtime:|FAIL'`
Expected: FAIL for the new cases; `select_runtime: command not found`.

- [ ] **Step 3: Create `lib/host.sh`**

```bash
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
    *)     printf 'docker' ;;
  esac
}

# True when RUNTIME exists on this platform (auto always does).
runtime_supported() {  # RUNTIME
  case "$1" in
    auto|docker) return 0 ;;
    bwrap)       [[ "$PLATFORM" == linux ]] ;;
    *)           return 1 ;;
  esac
}

# Human-readable list used in errors; names every accepted value.
runtime_choices_text() {
  printf 'auto docker bwrap'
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
```

- [ ] **Step 4: Delegate bwrap tool resolution**

In `lib/bwrap.sh`, replace the body of `bwrap_resolve_host_tool` with:

```bash
bwrap_resolve_host_tool() {  # TOOL
  host_resolve_tool "$1" bwrap
}
```

- [ ] **Step 5: Wire selection into the launcher**

In `lib/common.sh`, change the `resolve_runtime` comment to say the default is `auto`, and keep the function returning the configured value but change the default:

```bash
    selected="$(resolve SANDBOX_RUNTIME .runtime auto)"
```

In `launcher_init`, replace:

```bash
  RUNTIME="$(resolve_runtime "$CLI_RUNTIME")"
  case "$RUNTIME" in
    docker|bwrap) ;;
    *) launcher_error "unsupported runtime '$RUNTIME'; supported runtimes: docker, bwrap"; return 2 ;;
  esac
```

with:

```bash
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
```

Replace the read-home warning:

```bash
  if [[ "$RUNTIME" != bwrap && "$CLI_READ_HOME" == true ]]; then
    warn_msg "--read-home has no effect with --runtime $RUNTIME (it is ignored)."
  fi
```

Add a shared pin-warning helper in `common.sh`:

```bash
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
```

- [ ] **Step 6: Make the browser hint platform-aware**

In `common.sh`'s `launcher_prepare_run`, replace the unreachable-endpoint hint:

```bash
    if ! browser_endpoint_reachable "$SANDBOX_BROWSER_MCP_URL"; then
        warn_msg "browser MCP endpoint $SANDBOX_BROWSER_MCP_URL is not reachable."
        warn_msg "to use the on-host browser:"
        if [[ "${PLATFORM:-linux}" == macos ]]; then
            warn_msg "  start a Playwright MCP HTTP server on the host (see README) and point browser.mcp_url at it"
        else
            warn_msg "  systemctl --user enable --now ai-sandbox-playwright"
        fi
    fi
```

- [ ] **Step 7: Update the entry scripts**

Both scripts: change the source loop to include `host` after `bwrap`:

```bash
for _mod in common mounts docker bwrap host; do
```

and add `host` to `install.sh`'s library loop:

```bash
for _lib in common mounts docker bwrap host; do
```

`bin/ai-sandbox`: replace the runtime validation error text in the parser with:

```bash
        (($# >= 2)) || { launcher_error "--runtime requires auto, docker or bwrap"; return; }
```

Inside the existing bwrap-only dispatch block, replace the per-tool pin-warning `case` statement with a single call:

```bash
  warn_ignored_version_pins
```

Do not add a Seatbelt launch block yet; Task 3 replaces this bwrap block with the unified host-backend block.

`bin/oc-sandbox`: change `--runtime` parser text to the same string.

- [ ] **Step 8: Force Docker in Docker-oriented tests, and ignore probe calls**

In `tests/launcher/test.sh`'s `run_captured_launcher` and `run_launcher_stderr`, add `SANDBOX_RUNTIME=docker \` to the environment block (next to `SANDBOX_UID`), so the selector never probes bwrap in Docker assertions. In `tests/serve/test.sh`'s `run_launcher` and `tests/openchamber/test.sh`'s Docker helper env, add the same `SANDBOX_RUNTIME=docker` line. Their bwrap helpers keep explicit `--runtime bwrap`.

Also update the resolver assertion near the top of `tests/launcher/test.sh`:

```bash
assert_eq "resolve_runtime: default auto" "auto" "$(resolve_runtime "")"
```

With explicit Docker not pre-probed, no extra `docker info` call occurs in these paths. However, every Docker stub in `tests/launcher/test.sh` (the default capturing stub in `run_captured_launcher`, plus the custom stubs for warm-up failure, quiet warm-up, SIGINT, cleanup, and cleanup failure) must still short-circuit a future `info` probe so the auto path can be tested without changing call-count assertions. Add this at the top of each stub, before it increments `DOCKER_CAPTURE.count`:

```sh
if [ "$1" = "info" ]; then exit 0; fi
```

Do the same in `tests/serve/test.sh`'s docker stub and `tests/openchamber/test.sh`'s docker stub.

- [ ] **Step 9: Run the tests**

Run: `bash tests/launcher/test.sh && bash tests/serve/test.sh && bash tests/openchamber/test.sh && bash tests/run-all.sh`
Expected: all pass, including the six new selection assertions. Existing Docker command assertions unchanged.

- [ ] **Step 10: Commit**

```bash
git add share/ai-sandbox/lib/host.sh share/ai-sandbox/lib/common.sh \
  share/ai-sandbox/lib/bwrap.sh bin/ai-sandbox bin/oc-sandbox \
  tests/launcher/test.sh tests/serve/test.sh tests/openchamber/test.sh install.sh
git commit -m "feat(runtime): detect platform and select the sandbox backend automatically"
```

---

### Task 3: Seatbelt interactive backend

**Files:**
- Create: `share/ai-sandbox/seatbelt/base.sbpl`
- Create: `share/ai-sandbox/lib/seatbelt.sh`
- Modify: `share/ai-sandbox/lib/host.sh` (`runtime_priority`, `runtime_supported`, `runtime_choices_text`)
- Modify: `bin/ai-sandbox:14-17, 41-46, 136-140, 233-250`
- Modify: `bin/oc-sandbox:14-17, 36-37, 154-157`
- Modify: `share/ai-sandbox/lib/common.sh` (`launcher_init` cleanup/trap for generated dir)
- Test: `tests/seatbelt/test.sh` (create)

**Interfaces:**
- Consumes: `PLATFORM`, `RUNTIME`, `host_platform`, `host_resolve_tool`, `host_canonicalize_path`, `host_write_grants`, `select_runtime`, `warn_ignored_version_pins`, existing `TOOL_*`/`GIT_*`/`EXTRA_MOUNT_*` arrays, `GENERATED_DIR`, `POLICY_FILE`, `MCP_CONFIG_FILE`, `SANDBOX_COMPOSE_DIR`.
- Produces:
  - globals `SEATBELT_EXEC`, `SEATBELT_PROFILE_FILE`, `SEATBELT_ALL_ARGS`, `SEATBELT_ENV_ASSIGNMENTS`, `SEATBELT_TMP_DIR`, `SEATBELT_WRITE_DIRS`, `SEATBELT_WRITE_FILES`, `SEATBELT_DENY_PATHS`;
  - functions `seatbelt_probe`, `seatbelt_available`, `seatbelt_sbpl_quote`, `seatbelt_regex_quote`, `seatbelt_collect_grants`, `seatbelt_generate_profile`, `seatbelt_collect_denies`, `seatbelt_prepare_git`, `seatbelt_prepare_env`, `seatbelt_assemble`, `seatbelt_export_env`, `run_seatbelt_agent`, all outside the main guard.

- [ ] **Step 1: Write the failing Seatbelt tests**

Create `tests/seatbelt/test.sh`:

```bash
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

# --- argv/env assembly: pinned binary, profile file, no secrets in argv ---
SEATBELT_WRITE_DIRS=(); SEATBELT_WRITE_FILES=(); SEATBELT_DENY_PATHS=()
seatbelt_collect_denies
seatbelt_prepare_git
SEATBELT_ENV_ASSIGNMENTS=()
seatbelt_prepare_env
seatbelt_assemble "/usr/local/bin/claude" --dangerously-skip-permissions

assert_eq "seatbelt argv executable" "$SEATBELT_EXEC" "${SEATBELT_ALL_ARGS[0]}"
assert_eq "seatbelt argv profile flag" "-f" "${SEATBELT_ALL_ARGS[1]}"
assert_eq "seatbelt argv profile path" "$GENERATED_DIR/profile.sb" "${SEATBELT_ALL_ARGS[2]}"
assert_eq "seatbelt argv tool path" "/usr/local/bin/claude" "${SEATBELT_ALL_ARGS[3]}"
env_joined="$(printf '<%s>' "${SEATBELT_ENV_ASSIGNMENTS[@]}")"
[[ "$env_joined" == *"<IS_SANDBOX=1>"* ]] && ok "seatbelt env sets IS_SANDBOX" || bad "seatbelt env IS_SANDBOX"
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
[[ "$(cat "$GENERATED_DIR/gitconfig")" == *"sshCommand"* ]] &&
  ok "seatbelt gitconfig blocks SSH pushes" || bad "seatbelt gitconfig"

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

unset TOOL_ENV_ARGS PROXY_ENV_ARGS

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
  export HOME="$REAL_HOME"
else
  skipmsg "real Seatbelt integration (not macOS)"
fi

echo "$pass passed, $fail failed, $skip skipped"
(( fail == 0 ))
```

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/seatbelt/test.sh`
Expected: FAIL; `seatbelt_collect_denies: command not found`.

- [ ] **Step 3: Create `seatbelt/base.sbpl`**

```scheme
(version 1)
(deny default (with message "ai-sandbox"))

; --- Process and identity ------------------------------------------------
(allow process-exec)
(allow process-fork)
(allow process-info* (target same-sandbox))
(allow mach-priv-task-port (target same-sandbox))
(allow signal (target same-sandbox))
(allow user-preference-read)
(allow distributed-notification-post)

; --- Mach services needed by real agents, TLS, Keychain, and logging -----
(allow mach-lookup
  (global-name "com.apple.audio.AudioComponentRegistrar")
  (global-name "com.apple.audio.audiohald")
  (global-name "com.apple.bsd.dirhelper")
  (global-name "com.apple.cfprefsd.agent")
  (global-name "com.apple.cfprefsd.daemon")
  (global-name "com.apple.CoreServices.coreservicesd")
  (global-name "com.apple.FontObjectsServer")
  (global-name "com.apple.fonts")
  (global-name "com.apple.logd")
  (global-name "com.apple.logd.events")
  (global-name "com.apple.lsd.mapdb")
  (global-name "com.apple.networkd")
  (global-name "com.apple.ocspd")
  (global-name "com.apple.PowerManagement.control")
  (global-name "com.apple.SecurityServer")
  (global-name "com.apple.securityd.xpc")
  (global-name "com.apple.system.DirectoryService.libinfo_v1")
  (global-name "com.apple.system.logger")
  (global-name "com.apple.system.notification_center")
  (global-name "com.apple.system.opendirectoryd.libinfo")
  (global-name "com.apple.system.opendirectoryd.membership")
  (global-name "com.apple.trustd")
  (global-name "com.apple.trustd.agent")
  (global-name "com.apple.xpc.activity.unmanaged"))

; --- POSIX IPC and IOKit ------------------------------------------------
(allow ipc-posix-shm)
(allow ipc-posix-sem)
(allow iokit-open
  (iokit-registry-entry-class "IOSurfaceRootUserClient")
  (iokit-registry-entry-class "RootDomainUserClient"))
(allow iokit-get-properties)

; --- Sockets and sysctls ------------------------------------------------
(allow system-socket (require-all (socket-domain AF_SYSTEM) (socket-protocol 2)))
(allow sysctl-read
  (sysctl-name-prefix "hw.")
  (sysctl-name-prefix "kern.")
  (sysctl-name-prefix "machdep.cpu.")
  (sysctl-name-prefix "net.routetable.")
  (sysctl-name-prefix "vm.")
  (sysctl-name "security.mac.lockdown_mode_state"))
(allow sysctl-write (sysctl-name "kern.tcsm_enable"))

; --- Devices and terminals ----------------------------------------------
(allow pseudo-tty)
(allow file-ioctl
  (literal "/dev/null")
  (literal "/dev/zero")
  (literal "/dev/random")
  (literal "/dev/urandom")
  (literal "/dev/tty")
  (literal "/dev/ptmx")
  (regex #"^/dev/ttys[0-9]+$"))
(allow file-read* file-write*
  (literal "/dev/null")
  (literal "/dev/zero")
  (literal "/dev/random")
  (literal "/dev/urandom")
  (literal "/dev/tty")
  (literal "/dev/ptmx")
  (regex #"^/dev/ttys[0-9]+$")
  (regex #"^/dev/fd/"))

; --- Network: parity with Docker/bwrap (no network isolation yet) -------
(allow network*)
```

- [ ] **Step 4: Create `lib/seatbelt.sh`**

```bash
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

# Reject paths SBPL cannot represent safely.
_seatbelt_check_path() {  # PATH
  case "$1" in
    *$'\n'*) launcher_error "cannot represent a path containing a newline in the Seatbelt profile: $1"; return 1 ;;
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
```

Then the profile generator:

```bash
# Collect writable roots from the -v specification arrays plus the built-ins.
seatbelt_collect_grants() {  # ARGS...
  host_write_grants "$@"
  _seatbelt_add_builtin_write_roots
  SEATBELT_WRITE_DIRS=("${GRANT_WRITE_DIRS[@]}")
  SEATBELT_WRITE_FILES=("${GRANT_WRITE_FILES[@]}")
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
```

Git, env, assembly, run:

```bash
# Install the git wrapper into a generated bin dir and write the push-blocking
# system gitconfig (the Seatbelt analogue of the bwrap rebind).
seatbelt_prepare_git() {
  local bin="$SEATBELT_GENERATED_DIR/bin" real_git
  mkdir -p "$bin" || { launcher_error "cannot create $bin"; return 1; }
  cp "$SANDBOX_COMPOSE_DIR/git-wrapper" "$bin/git" &&
    chmod 755 "$bin/git" ||
    { launcher_error "cannot install the git wrapper into $bin"; return 1; }
  real_git="$(command -v git 2>/dev/null)" || real_git=""
  if [[ -z "$real_git" || "$real_git" == "$SANDBOX_COMPOSE_DIR/git-wrapper" ]]; then
    [[ -x /usr/bin/git ]] && real_git=/usr/bin/git
  fi
  [[ -n "$real_git" ]] || { launcher_error "git is not installed on the host; --runtime seatbelt uses the host git"; return 1; }
  SEATBELT_REAL_GIT="$real_git"
  SEATBELT_GITCONFIG="$SEATBELT_GENERATED_DIR/gitconfig"
  cat > "$SEATBELT_GITCONFIG" <<'EOF'
[core]
	sshCommand = echo "[SECURITY] Remote push operations are prohibited inside this sandbox." && false
[url "https://prohibited/"]
	insteadOf = https://github.com/
[url "https://prohibited/"]
	insteadOf = git@github.com:
EOF
  chmod 644 "$SEATBELT_GITCONFIG"
  return 0
}

# Append a KEY=VALUE assignment without duplicates (last one wins).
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
  seatbelt_env_from_specs \
    "${TOOL_ENV_ARGS[@]}" "${GIT_ENV_ARGS[@]}" "${GIT_MODE_ENV_ARGS[@]}" \
    "${PROXY_ENV_ARGS[@]}" "${HOST_SETTINGS_ENV_ARGS[@]}" "${BROWSER_ENV_ARGS[@]}"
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
  SEATBELT_WRITE_DIRS=(); SEATBELT_WRITE_FILES=()
  seatbelt_collect_denies || return 1
  seatbelt_collect_grants \
    "${TOOL_VOLUME_ARGS[@]}" "${GIT_VOLUME_ARGS[@]}" \
    "${EXTRA_MOUNT_VOLUME_ARGS[@]}"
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
  seatbelt_assemble "$tool_path" "${tool_args[@]}" "${TOOL_USER_ARGS[@]}" || return 2
  seatbelt_export_env
  # Run as a child (not exec) so the exit trap can remove the generated
  # profile, wrapper, and gitconfig after the agent exits.
  "${SEATBELT_ALL_ARGS[@]}"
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
```

- [ ] **Step 5: Extend the runtime list to Seatbelt**

In `lib/host.sh`:

```bash
    linux) printf 'bwrap docker' ;;
    macos) printf 'seatbelt' ;;
    *)     printf 'docker' ;;
```

Add the platform support and name:

```bash
runtime_supported() {  # RUNTIME
  case "$1" in
    auto|docker) return 0 ;;
    bwrap)       [[ "$PLATFORM" == linux ]] ;;
    seatbelt)    [[ "$PLATFORM" == macos ]] ;;
    *)           return 1 ;;
  esac
}

runtime_choices_text() {
  printf 'auto docker bwrap seatbelt'
}
```

Update both entry scripts' parser error text to `"--runtime requires auto, docker, bwrap or seatbelt"`.

- [ ] **Step 6: Wire the backend into the launcher**

In both entry scripts' source loop:

```bash
for _mod in common mounts docker bwrap host seatbelt; do
```

`bin/ai-sandbox`:

- Parser error text: `"--runtime requires auto, docker, bwrap or seatbelt"`.
- Dispatch:

```bash
case "$RUNTIME" in
  docker)   run_docker_agent ;;
  bwrap)    run_bwrap_agent ;;
  seatbelt) run_seatbelt_agent ;;
esac
```

- Launch block before dispatch:

```bash
if runtime_is_host "$RUNTIME"; then
  if [[ "$RUNTIME" == bwrap ]]; then
    bwrap_available || exit 2
    SANDBOX_BWRAP_PASSTHROUGH="$(resolve_list SANDBOX_BWRAP_PASSTHROUGH .bwrap.passthrough)"
    SANDBOX_BWRAP_DENY="$(resolve_list SANDBOX_BWRAP_DENY .bwrap.deny)"
    progress_stop
    info_block "Launching $(tool_display_name "$SELECTED_TOOL")" \
      "Sandbox:   bwrap (host binary, private home layer)" \
      "Workspace: $WORKSPACE_DIR" >&2
  else
    seatbelt_available || exit 2
    SANDBOX_SEATBELT_DENY="$(resolve_list SANDBOX_SEATBELT_DENY .seatbelt.deny)"
    progress_stop
    info_block "Launching $(tool_display_name "$SELECTED_TOOL")" \
      "Sandbox:   seatbelt (host binary, workspace write lockdown)" \
      "Workspace: $WORKSPACE_DIR" >&2
  fi
  warn_ignored_version_pins
fi
```

Remove the old `if [[ "$RUNTIME" == bwrap ]]; then ... fi` block so this replaces it.

In `lib/common.sh`'s exit trap, add cleanup for the interactive generated dir. Add `SEATBELT_TMP_DIR=""` next to `BWRAP_GITCONFIG=""`, and extend the trap:

```bash
trap 'progress_stop; if [[ "$SERVE_STARTED" != true ]]; then if [[ -n "$POLICY_FILE" ]]; then rm -f -- "$POLICY_FILE"; fi; if [[ -n "$MCP_CONFIG_FILE" ]]; then rm -f -- "$MCP_CONFIG_FILE"; fi; if [[ -n "${BWRAP_GITCONFIG:-}" ]]; then rm -f -- "$BWRAP_GITCONFIG"; fi; if [[ -n "${SEATBELT_TMP_DIR:-}" ]]; then rm -rf -- "$SEATBELT_TMP_DIR"; fi; if [[ -n "$SERVE_STATE_DIR" ]]; then rmdir -- "$SERVE_STATE_DIR" 2>/dev/null || true; fi; fi' EXIT
```

- [ ] **Step 7: Finish the failing-test fixes**

Run `bash tests/seatbelt/test.sh`. Fix mismatches by adjusting the implementation, not the assertions, except:
- If the fake `sandbox-exec`'s probe branch is wrong, fix the fixture.
- If the profile balance check flags the `#"..."` raw strings, the checker is wrong: treat `#"` as entering a string and `"` as leaving it.

- [ ] **Step 8: Run the whole suite**

Run: `bash tests/seatbelt/test.sh && bash tests/run-all.sh`
Expected: seatbelt structural tests PASS, Darwin integration SKIP on Linux, all suites pass.

- [ ] **Step 9: Commit**

```bash
git add share/ai-sandbox/seatbelt/base.sbpl share/ai-sandbox/lib/seatbelt.sh \
  share/ai-sandbox/lib/host.sh share/ai-sandbox/lib/common.sh \
  bin/ai-sandbox bin/oc-sandbox tests/seatbelt/test.sh
git commit -m "feat(seatbelt): add the macOS host-native sandbox backend"
```

---

### Task 4: Seatbelt serve/OpenChamber parity

**Files:**
- Modify: `bin/oc-sandbox:411-662` (state/shape/probe/start/stop/attach), `:666-726` (list backend), `:818-1089` (dispatch/gating/pin warnings)
- Test: `tests/serve/test.sh` (Seatbelt cases), `tests/openchamber/test.sh` (Seatbelt gating)

**Interfaces:**
- Consumes: `runtime_is_host`, `host_resolve_tool`, `seatbelt_available`, `seatbelt_assemble`, `seatbelt_export_env`, `seatbelt_probe`; state keys `runtime`, `package`, `port`, `hostname`, `workspace`, `pgid`, `pw_var`.
- Produces: `serve_resolve_shape` host branch, `serve_pw_var`, `serve_probe_host`, `serve_start_host`, `serve_stop_host`, `serve_attach_host`; `serve.state` value `runtime=seatbelt`; `list` BACKEND column reading `runtime` from state.

- [ ] **Step 1: Write the failing Seatbelt serve tests**

Add to `tests/serve/test.sh` (after the bwrap cleanup helpers). Source the entry script first so the `host_detach` fallback can be exercised directly:

```bash
# shellcheck source=/dev/null
source "$LAUNCHER"
```

```bash
# --- seatbelt serve stubs ---
cat > "$TMP/bin/sandbox-exec" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
  case "$a" in
    *"(deny default)"*) exit 1 ;;
    *"(allow default)"*) exit 0 ;;
  esac
done
printf '%s\0' "$@" >> "$SEATBELT_CALLS"; printf '\n' >> "$SEATBELT_CALLS"
case " $* " in
  *" serve "*) exec sleep 60 ;;
esac
exit 0
EOF
chmod +x "$TMP/bin/sandbox-exec"

run_seatbelt() {  # ARGS...
  : > "$TMP/sbcalls"
  env HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" \
    PATH="$TMP/bin:$PATH" SEATBELT_CALLS="$TMP/sbcalls" \
    SANDBOX_PROGRESS=false SANDBOX_CLEANUP=false SANDBOX_UID=1234 SANDBOX_GID=20 \
    SANDBOX_USERNAME=tester SANDBOX_HOME=/Users/tester \
    OPENCODE_STUB_VERSION="${OPENCODE_STUB_VERSION:-2.0.26}" \
    NODE_STUB_RC="${NODE_STUB_RC:-0}" \
    OPENCODE_SERVER_PASSWORD="${TEST_SERVER_PASSWORD-test password}" \
    OPENCODE_PASSWORD="${TEST_PASSWORD-}" \
    SANDBOX_RUNTIME=seatbelt AI_SANDBOX_PLATFORM=macos \
    SEATBELT_EXEC="$TMP/bin/sandbox-exec" \
    AI_SANDBOX_DIR="$ROOT/share/ai-sandbox" \
    bash "$LAUNCHER" "$@" >"$TMP/out" 2>"$TMP/err"
}

cleanup_seatbelt() {
  local sf pgid
  sf="$(serve_state_path)"
  pgid="$(sed -n 's/^pgid=//p' "$sf" 2>/dev/null)"
  [[ -n "$pgid" ]] && kill -KILL -- "-$pgid" 2>/dev/null || true
  rm -rf "$TMP/home/.local/state"
}

# --- seatbelt serve start: detached, state records runtime=seatbelt ---
if run_seatbelt serve start --runtime seatbelt --tool opencode --hostname lo --port 4096 "$TMP/project"; then
  sf="$(serve_state_path)"; ok=1
  grep -qx 'runtime=seatbelt' "$sf" 2>/dev/null || ok=0
  grep -q '^pgid=' "$sf" 2>/dev/null || ok=0
  tr '\0' ' ' < "$TMP/sbcalls" | grep -q -- '-f ' || ok=0
  tr '\0' ' ' < "$TMP/sbcalls" | grep -q -- 'serve --hostname 127.0.0.1 --port 4096' || ok=0
  if [[ "$ok" == 1 ]]; then echo 'PASS: seatbelt serve start is detached with state'
  else echo "FAIL: seatbelt serve argv/state: $(tr '\0' ' ' < "$TMP/sbcalls") | $(cat "$sf" 2>/dev/null)"; fail=1; fi
else
  echo "FAIL: seatbelt serve start failed: $(cat "$TMP/err")"; fail=1
fi

if tr '\0' '\n' < "$TMP/sbcalls" | grep -q 'test password'; then
  echo 'FAIL: seatbelt server password leaked into argv'; fail=1
else
  echo 'PASS: seatbelt serve password is absent from argv'
fi
cleanup_seatbelt
```

Also add an attach test:

```bash
# seatbelt attach uses the recorded backend without --runtime.
if run_seatbelt serve start --runtime seatbelt --tool opencode "$TMP/project"; then
  : > "$TMP/sbcalls"
  if run_seatbelt serve attach --tool opencode "$TMP/project"; then
    tr '\0' ' ' < "$TMP/sbcalls" | grep -q -- '--server http://127.0.0.1:4096' &&
      echo 'PASS: seatbelt attach builds an interactive sandbox' ||
      { echo "FAIL: seatbelt attach argv: $(tr '\0' ' ' < "$TMP/sbcalls")"; fail=1; }
  else
    echo "FAIL: seatbelt attach failed: $(cat "$TMP/err")"; fail=1
  fi
else
  echo "FAIL: seatbelt attach setup failed: $(cat "$TMP/err")"; fail=1
fi
cleanup_seatbelt
```

And an idempotent-stop test:

```bash
# stop after the recorded process is already gone is a successful no-op.
if run_seatbelt serve start --runtime seatbelt --tool opencode "$TMP/project"; then
  state_dir="$(dirname "$(serve_state_path)")"
  cleanup_seatbelt
  mkdir -p "$state_dir"
  printf 'runtime=seatbelt\npgid=999999\n' > "$state_dir/serve.state"
  run_seatbelt serve stop --tool opencode "$TMP/project" ||
    { echo "FAIL: seatbelt stop of a dead server failed: $(cat "$TMP/err")"; fail=1; }
fi
```

```bash
# --- host_detach fallback (macOS has no setsid) ---
mkdir -p "$TMP/nosetsid"
ln -sf "$(command -v bash)" "$TMP/nosetsid/bash"
ln -sf /bin/sh "$TMP/nosetsid/sh"
pgfile="$TMP/hd.pgid"; logfile="$TMP/hd.log"
PATH="$TMP/nosetsid" host_detach "$pgfile" "$logfile" /bin/sleep 30
for i in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$pgfile" ]] && break; sleep 0.1; done
hd_pg="$(cat "$pgfile" 2>/dev/null)"
if [[ -n "$hd_pg" ]] && kill -0 -- "-$hd_pg" 2>/dev/null; then
  echo 'PASS: host_detach fallback records a live process group'
  kill -TERM -- "-$hd_pg" 2>/dev/null || true
else
  echo 'FAIL: host_detach fallback did not record a live process group'; fail=1
fi
```

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/serve/test.sh 2>&1 | grep -E 'seatbelt|FAIL'`
Expected: FAIL; Seatbelt requests are handled as Docker (or rejected), no `runtime=seatbelt` row.

- [ ] **Step 3: Generalize the shape/probe names**

In `bin/oc-sandbox`:

- `serve_resolve_shape()`: change `case "$RUNTIME" in bwrap)` to `case "$RUNTIME" in bwrap|seatbelt)`.
- Rename `serve_bwrap_pw_var` to `serve_pw_var` (function and call site).
- Rename `serve_probe_bwrap` to `serve_probe_host` (function and call site). Keep its logic.
- Rename `serve_start_bwrap` to `serve_start_host`, `serve_stop_bwrap` to `serve_stop_host`, `serve_attach_bwrap` to `serve_attach_host` (function names and every call site).
- In `tests/oc-sandbox/test.sh`, update the sourcing assertion from `declare -F serve_start_bwrap` to `declare -F serve_start_host`.

Add a portable detach helper to `lib/host.sh` (macOS has no `setsid`):

```bash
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
```

- [ ] **Step 4: Implement the backend-agnostic start**

Replace the opening of `serve_start_host`:

```bash
serve_start_host() {
  [[ "$RUNTIME" == bwrap ]] && { bwrap_available || return 1; }
  [[ "$RUNTIME" == seatbelt ]] && { seatbelt_available || return 1; }
  local tool_path
  tool_path="$(host_resolve_tool opencode "$RUNTIME")" || return 1
  serve_resolve_shape
```

Password handling stays as is, except the `serve_bwrap_pw_var` call becomes `serve_pw_var`.

Replace the bwrap-only assemble+launch block with:

```bash
  local -a host_args=() host_env=()
  case "$RUNTIME" in
    bwrap)
      SANDBOX_BWRAP_PASSTHROUGH="$(resolve_list SANDBOX_BWRAP_PASSTHROUGH .bwrap.passthrough)"
      SANDBOX_BWRAP_DENY="$(resolve_list SANDBOX_BWRAP_DENY .bwrap.deny)"
      BWRAP_DETACHED=true
      BWRAP_GENERATED_DIR="$SERVE_STATE_DIR"
      BWRAP_SERVER_PASSWORD_FILE="$pwfile"
      bwrap_assemble /bin/sh -c \
        "export $pw_var=\"\$(cat /run/ai-sandbox/server-password)\"; exec \"\$0\" \"\$@\"" \
        "$tool_path" "$SERVER_COMMAND" --hostname "$SERVE_HOSTNAME" --port "$SERVE_PORT" ||
        return 1
      host_args=(bwrap "${BWRAP_ALL_ARGS[@]}")
      ;;
    seatbelt)
      SANDBOX_SEATBELT_DENY="$(resolve_list SANDBOX_SEATBELT_DENY .seatbelt.deny)"
      seatbelt_assemble /bin/sh -c \
        "pwfile=\"\$1\"; shift; export $pw_var=\"\$(cat \"\$pwfile\")\"; exec \"\$@\"" \
        _ "$pwfile" \
        "$tool_path" "$SERVER_COMMAND" --hostname "$SERVE_HOSTNAME" --port "$SERVE_PORT" ||
        return 1
      host_args=("${SEATBELT_ALL_ARGS[@]}")
      host_env=("${SEATBELT_ENV_ASSIGNMENTS[@]}")
      ;;
    *) launcher_error "serve_start_host: unsupported runtime $RUNTIME"; return 1 ;;
  esac

  local log="$SERVE_STATE_DIR/server.log" pgidfile="$SERVE_STATE_DIR/server.pgid"
  rm -f "$pgidfile"
  local assignment
  for assignment in "${host_env[@]}"; do export "$assignment"; done
  host_detach "$pgidfile" "$log" "${host_args[@]}"
  local i
  for ((i=0; i<100; i++)); do [[ -s "$pgidfile" ]] && break; sleep 0.02; done
  SERVE_PGID="$(cat "$pgidfile" 2>/dev/null || true)"
```

Keep the rest (error, `SERVE_STARTED=true`, state write, probe) unchanged, but the state write becomes:

```bash
  if ! serve_state_write \
    "runtime=$RUNTIME" \
    "package=$SERVER_PACKAGE" \
    "port=$SERVE_PORT" \
    "hostname=$SERVE_HOSTNAME" \
    "workspace=$WORKSPACE_DIR" \
    "pgid=$SERVE_PGID" \
    "pw_var=$pw_var"; then
```

and the readiness probe call becomes `serve_probe_host "$pw"`.

- [ ] **Step 5: Implement backend-aware attach**

In `serve_attach_host`, keep the current body for bwrap under a case:

```bash
serve_attach_host() {
  local attach_host="$SERVE_HOSTNAME"
  [[ "$attach_host" == "0.0.0.0" ]] && attach_host=127.0.0.1
  local -a attach_args
  case "$SERVE_PACKAGE" in
    opencode-ai*)   attach_args=(attach "http://$attach_host:$SERVE_PORT") ;;
    @opencode/cli*) attach_args=(--server "http://$attach_host:$SERVE_PORT") ;;
    *) launcher_error "server package metadata is missing"; return 2 ;;
  esac

  local tool_path pwfile="$SERVE_STATE_DIR/server-password"
  tool_path="$(host_resolve_tool opencode "$SERVE_RUNTIME")" || return 2

  case "$SERVE_RUNTIME" in
    bwrap)
      bwrap_available || return 2
      SANDBOX_BWRAP_PASSTHROUGH="$(resolve_list SANDBOX_BWRAP_PASSTHROUGH .bwrap.passthrough)"
      SANDBOX_BWRAP_DENY="$(resolve_list SANDBOX_BWRAP_DENY .bwrap.deny)"
      BWRAP_DETACHED=false
      if [[ -n "${SERVE_PW_VAR:-}" && -f "$pwfile" ]]; then
        BWRAP_SERVER_PASSWORD_FILE="$pwfile"
        bwrap_assemble /bin/sh -c \
          "export ${SERVE_PW_VAR}=\"\$(cat /run/ai-sandbox/server-password)\"; exec \"\$0\" \"\$@\"" \
          "$tool_path" "${attach_args[@]}"
      else
        bwrap_assemble "$tool_path" "${attach_args[@]}"
      fi
      progress_stop
      exec bwrap "${BWRAP_ALL_ARGS[@]}"
      ;;
    seatbelt)
      seatbelt_available || return 2
      SANDBOX_SEATBELT_DENY="$(resolve_list SANDBOX_SEATBELT_DENY .seatbelt.deny)"
      GENERATED_DIR="$SERVE_STATE_DIR"
      if [[ -n "${SERVE_PW_VAR:-}" && -f "$pwfile" ]]; then
        seatbelt_assemble /bin/sh -c \
          "pwfile=\"\$1\"; shift; export ${SERVE_PW_VAR}=\"\$(cat \"\$pwfile\")\"; exec \"\$@\"" \
          _ "$pwfile" "$tool_path" "${attach_args[@]}"
      else
        seatbelt_assemble "$tool_path" "${attach_args[@]}"
      fi
      seatbelt_export_env
      progress_stop
      exec "${SEATBELT_ALL_ARGS[@]}"
      ;;
    *) launcher_error "unknown host server runtime '$SERVE_RUNTIME'"; return 2 ;;
  esac
}
```

In the attach dispatch block, read the recorded runtime before calling:

```bash
    SERVE_RUNTIME="$(serve_state_get runtime 2>/dev/null || true)"
    [[ -n "$SERVE_RUNTIME" ]] || SERVE_RUNTIME=bwrap
    ...
    serve_attach_host
```

- [ ] **Step 6: Update start/stop dispatch, gating, and the optional-selection flag**

- In `bin/oc-sandbox`'s main, after `resolve_workspace`/list handling and before `launcher_init`, set:

```bash
if [[ "$SERVE_ACTION" == stop || "$SERVE_ACTION" == attach ]]; then
  SANDBOX_RUNTIME_OPTIONAL=true
fi
```

so `launcher_init` does not reject an unavailable configured backend for operations that never start a sandbox.

- `stop` error text: "could not stop the host OpenCode server".
- Start: replace `if [[ "$RUNTIME" == bwrap ]]; then serve_start_bwrap` with `if runtime_is_host "$RUNTIME"; then serve_start_host`.
- Pin warning: replace the bwrap-only condition with `if runtime_is_host "$RUNTIME"; then warn_ignored_version_pins; fi`.
- `openchamber_prepare_start`: replace both `"$RUNTIME" == bwrap` tests with `runtime_is_host "$RUNTIME"`; the v1 error message becomes `"--runtime $RUNTIME"`.

- [ ] **Step 7: Show the recorded backend in `list`**

Add `be` to the `local` declaration in `oc_sandbox_list` (next to `pkg bind port`), then replace the hard-coded backend in the host-server row:

```bash
      be="$(_state_get "$st" runtime 2>/dev/null || true)"
      [[ -n "$be" ]] || be=bwrap
      srv_rows+=("${name}|server|${ws}|${be}|${pkg:--}|${bind:--}|${port:--}|${st_status}")
```

- [ ] **Step 8: Run the serve and openchamber tests**

Run: `bash tests/serve/test.sh && bash tests/openchamber/test.sh && bash tests/oc-sandbox/test.sh`
Expected: all PASS, including the new seatbelt cases.

- [ ] **Step 9: Add a Seatbelt list assertion**

In `tests/oc-sandbox/test.sh`, the `list` setup already creates one bwrap record. Add a second record with `runtime=seatbelt`:

```bash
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
```

and assert:

```bash
[[ "$lout" == *seatbelt* && "$lout" == */tmp/ws-seatbelt* && "$lout" == *4717* ]] \
  && ok "list: shows the seatbelt backend row" || bad "list: seatbelt row ($lout)"
```

- [ ] **Step 10: Commit**

```bash
git add bin/oc-sandbox tests/serve/test.sh tests/openchamber/test.sh tests/oc-sandbox/test.sh
git commit -m "feat(serve): support the Seatbelt backend for serve and OpenChamber"
```

---

### Task 5: CLI surface, completions, and config example

**Files:**
- Modify: `bin/ai-sandbox:41-46` (help)
- Modify: `bin/oc-sandbox:36-37` (help)
- Modify: `share/ai-sandbox/completions/ai-sandbox.bash:26-29`
- Modify: `share/ai-sandbox/completions/_ai-sandbox:14`
- Modify: `share/ai-sandbox/completions/oc-sandbox.bash` (runtime list)
- Modify: `share/ai-sandbox/completions/_oc-sandbox` (runtime list)
- Modify: `share/ai-sandbox/config.example.yaml`
- Test: `tests/oc-sandbox/test.sh` (help/completion assertions)

**Interfaces:**
- Consumes: nothing.
- Produces: documented `auto`/`seatbelt` values in both commands and both shells; `runtime`/`seatbelt.deny` comments in the config template.

- [ ] **Step 1: Write the failing help/completion assertions**

In `tests/oc-sandbox/test.sh`, add:

```bash
help_out="$(bash "$LAUNCHER" --help 2>&1)"
[[ "$help_out" == *"auto|docker|bwrap|seatbelt"* ]] &&
  ok "help: oc-sandbox lists every runtime" || bad "help: oc-sandbox runtime list"
comp="$(cat "$ROOT/share/ai-sandbox/completions/oc-sandbox.bash")"
[[ "$comp" == *"seatbelt"* && "$comp" == *"auto"* ]] &&
  ok "completion: oc-sandbox bash lists every runtime" || bad "completion: oc-sandbox runtime list"
```

Add the equivalent to `tests/launcher/test.sh` for `ai-sandbox`:

```bash
ai_help="$(bash "$LAUNCHER" --help 2>&1)"
[[ "$ai_help" == *"auto|docker|bwrap|seatbelt"* ]] &&
  ok "help: ai-sandbox lists every runtime" || bad "help: ai-sandbox runtime list"
for comp in "$SCRIPT_DIR/../../share/ai-sandbox/completions/ai-sandbox.bash" \
            "$SCRIPT_DIR/../../share/ai-sandbox/completions/_ai-sandbox"; do
  grep -q 'seatbelt' "$comp" && grep -q 'auto' "$comp" &&
    ok "completion: $(basename "$comp") lists every runtime" ||
    bad "completion: $(basename "$comp") runtime list"
done
```

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/launcher/test.sh 2>&1 | grep -E 'help:|completion:'` and `bash tests/oc-sandbox/test.sh 2>&1 | grep -E 'help:|completion:'`
Expected: FAIL for the new assertions.

- [ ] **Step 3: Update help text**

`bin/ai-sandbox`:

```text
  --runtime <auto|docker|bwrap|seatbelt>
                                   Sandbox backend (default: auto). auto uses
                                   seatbelt on macOS and bwrap, then docker, on
                                   Linux. bwrap and seatbelt run the host's own
                                   toolchain; Docker re-acquires it in an image.
```

`bin/oc-sandbox`:

```text
  --runtime <auto|docker|bwrap|seatbelt>
                                   Sandbox backend (default: auto; see
                                   ai-sandbox --help).
```

- [ ] **Step 4: Update completions**

bash (`ai-sandbox.bash` and `oc-sandbox.bash`): replace the `--runtime` word list:

```bash
            COMPREPLY=($(compgen -W "auto docker bwrap seatbelt" -- "$cur"))
```

zsh (`_ai-sandbox` and `_oc-sandbox`):

```zsh
        '--runtime=[Sandbox backend]:backend:(auto docker bwrap seatbelt)'
```

- [ ] **Step 5: Update `config.example.yaml`**

Replace the existing runtime comment block with:

```yaml
# Sandbox backend: auto | docker | bwrap | seatbelt.
# auto uses seatbelt on macOS and bwrap, then docker, on Linux.
# Env override: SANDBOX_RUNTIME. CLI: --runtime.
# runtime: auto
```

and add the seatbelt section (keep the file's existing comment style):

```yaml
# Sandbox backend: auto | docker | bwrap | seatbelt.
# auto uses seatbelt on macOS and bwrap, then docker, on Linux.
# runtime: auto

seatbelt:
  # Extra host paths to deny (read and write) inside the macOS Seatbelt
  # sandbox. Entries are ADDED to the built-in secret list (~/.ssh, ~/.aws,
  # ~/.gnupg, ~/.config/gh, ~/.netrc, ~/.docker). macOS only.
  deny: []
```

- [ ] **Step 6: Run the tests**

Run: `bash tests/launcher/test.sh && bash tests/oc-sandbox/test.sh && bash tests/run-all.sh`
Expected: all PASS.

- [ ] **Step 7: Commit**

```bash
git add bin/ai-sandbox bin/oc-sandbox share/ai-sandbox/config.example.yaml \
  share/ai-sandbox/completions tests/launcher/test.sh tests/oc-sandbox/test.sh
git commit -m "feat(cli): expose auto and seatbelt runtime values"
```

---

### Task 6: Installation and packaging

**Files:**
- Modify: `install.sh:34-37, 63-80`
- Modify: `packaging/PKGBUILD` (`package()` file list)
- Test: `install.sh` dry inspection is manual; `tests/portability/test.sh` covers shell syntax.

**Interfaces:**
- Consumes: new files from Tasks 3 and 4.
- Produces: installed `lib/host.sh`, `lib/seatbelt.sh`, `seatbelt/base.sbpl`; Linux-only systemd unit install.

- [ ] **Step 1: Update `install.sh`'s library loop**

```bash
# Shared shell library sourced by bin/ai-sandbox and bin/oc-sandbox.
mkdir -p "$DATA_DIR/lib"
for _lib in common mounts docker bwrap host seatbelt; do
    install -m644 "$SCRIPT_DIR/share/ai-sandbox/lib/$_lib.sh" "$DATA_DIR/lib/$_lib.sh"
done

# Fixed Seatbelt baseline profile (macOS backend).
mkdir -p "$DATA_DIR/seatbelt"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/seatbelt/base.sbpl" "$DATA_DIR/seatbelt/base.sbpl"
```

- [ ] **Step 2: Make the systemd unit Linux-only**

Wrap the existing unit-install block:

```bash
if [[ "$(uname -s)" == Linux ]] && command -v systemctl >/dev/null 2>&1; then
    USER_UNIT_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/systemd/user"
    mkdir -p "$USER_UNIT_DIR"
    sed "s|@PLAYWRIGHT_MCP_BIN@|$DATA_DIR/playwright-mcp|g" \
        "$SCRIPT_DIR/share/ai-sandbox/systemd/ai-sandbox-playwright.service" \
        > "$USER_UNIT_DIR/ai-sandbox-playwright.service"
    chmod 644 "$USER_UNIT_DIR/ai-sandbox-playwright.service"
    echo "Installed systemd user unit to $USER_UNIT_DIR"
    echo "Enable the browser service (optional, once):"
    echo "  systemctl --user daemon-reload && systemctl --user reenable --now ai-sandbox-playwright"
    echo "  (reenable also migrates an older default.target enablement)"
    echo "  This copy shadows a package-installed unit; remove $USER_UNIT_DIR/ai-sandbox-playwright.service"
    echo "  if you switch to the package-managed one."
else
    echo "Skipping the systemd browser-service unit (not a systemd Linux host)."
    echo "On macOS the browser service must be started manually; see README."
fi
```

- [ ] **Step 3: Update `packaging/PKGBUILD`**

In `package()` change the library loop and add the profile:

```bash
    for _lib in common mounts docker bwrap host seatbelt; do
        install -Dm644 "$_repodir/share/ai-sandbox/lib/$_lib.sh" "$pkgdir/usr/share/ai-sandbox/lib/$_lib.sh"
    done
    install -Dm644 "$_repodir/share/ai-sandbox/seatbelt/base.sbpl" "$pkgdir/usr/share/ai-sandbox/seatbelt/base.sbpl"
```

- [ ] **Step 4: Verify installs into a temporary prefix**

Run:

```bash
PREFIX="$(mktemp -d)" ./install.sh
test -f "$PREFIX/share/ai-sandbox/lib/host.sh" &&
test -f "$PREFIX/share/ai-sandbox/lib/seatbelt.sh" &&
test -f "$PREFIX/share/ai-sandbox/seatbelt/base.sbpl" && echo OK
```

Expected: `OK`, and the script reports skipping the systemd unit on this non-systemd/container host (or installs it on a systemd Linux host).

- [ ] **Step 5: Run the full suite**

Run: `bash tests/run-all.sh`
Expected: all suites pass.

- [ ] **Step 6: Commit**

```bash
git add install.sh packaging/PKGBUILD
git commit -m "feat(install): ship the host/seatbelt libraries and profile"
```

---

### Task 7: Documentation

**Files:**
- Modify: `README.md` (Requirements, Installation, Usage/Runtimes, serve/OpenChamber, Features checklist)
- Modify: `docs/configuration.md` (schema + `runtime` + `seatbelt.deny`)
- Modify: `docs/architecture.md` (three-backend table, Seatbelt model)
- Modify: `docs/tradeoffs.md` (replace "macOS (future)")
- Modify: `docs/development.md` (invariants, defaults, tests, manual checklist)

**Interfaces:**
- Consumes: the implemented behavior from Tasks 1–6.
- Produces: user-facing docs consistent with the shipped CLI and config.

- [ ] **Step 1: README**

- Requirements: remove the implication that macOS is untested; state that macOS needs only the agent CLI and built-in `sandbox-exec`, and Docker Desktop is optional/explicit.
- Installation: note `install.sh` works on macOS, the systemd browser unit is Linux-only, and stock bash 3.2 is supported.
- Runtimes: document `auto`, the per-platform priority, `bwrap`, `seatbelt`, Docker caveats on macOS, the Seatbelt write model (workspace/temp/tool dirs writable, reads open except secrets), `--read-home` being bwrap-only, and `--runtime` examples.
- serve/OpenChamber: document `--runtime seatbelt`, native host-interface binding, `list` showing `BACKEND=seatbelt`, and the manual browser service on macOS.
- Features: tick the macOS/Seatbelt item and change the "Network isolation and macOS (Seatbelt) remain future work" line to name only network isolation.
- Remove the now-resolved macOS item from the README's open-items section.

- [ ] **Step 2: configuration.md**

- Schema block: `runtime: auto` and the `seatbelt.deny` list.
- `runtime` section: accepted values, precedence, per-platform default, probe/fallback semantics, fail-closed rule, explicit Docker-on-macOS caveat.
- `seatbelt.deny` section: default list, additive semantics, `~` expansion, path canonicalization, missing paths skipped, macOS-only.
- Add an explicit limitations subsection: on Seatbelt the tool's own config passthrough is automatic (the host tool reads its real config); `config_passthrough: false` does **not** hide those files because reads are open, so credential isolation requires Docker or bwrap. `git.host_config_passthrough: false` is honored through `GIT_CONFIG_GLOBAL=/dev/null`. `sandbox.home` is not remapped on macOS (`HOME` is the real home).
- `SANDBOX_SEATBELT_DENY` env var; update `SANDBOX_RUNTIME`'s description and default.
- Cross-reference `--read-home` as bwrap-only (already documented).

- [ ] **Step 3: architecture.md**

- Add the Seatbelt row/back-end description: `/usr/bin/sandbox-exec -f`, base+generated profile, last-match-wins ordering, generated files (`profile.sb`, `bin/git`, `gitconfig`, policy/MCP files), inherited host env vs cleared container env.
- Extend the backend/compatibility tables and the server lifecycle section (`runtime=seatbelt` state, PGID stop, attach).

- [ ] **Step 4: tradeoffs.md**

Replace the "macOS (future)" section with:
- chosen: write-lockdown/read-open Seatbelt profile, hand-written pure-shell (not `srt`), full parity including serve;
- rejected: private home layer, strict read allowlist, Docker-only macOS, `sandbox-exec` delegation to a Node tool;
- risks: deprecated CLI, weaker read isolation than bwrap, writable `/tmp`/`$TMPDIR`, global caches read-only.

- [ ] **Step 5: development.md**

- Invariants: `SEATBELT_EXEC` pin, `seatbelt/base.sbpl` path contract, denies emitted last, generated profile/wrapper/gitconfig cleanup, no credentials in argv, `runtime=seatbelt` state key, `runtime_is_host` gating, `host_detach` portability, `SANDBOX_RUNTIME_OPTIONAL` for stop/attach, `host.sh`/`seatbelt.sh` functions outside the main guard, renamed `serve_*_host` functions, `AI_SANDBOX_PLATFORM`/`SEATBELT_EXEC` test seams, bash 3.2 guard.
- Config defaults: `runtime: auto`, `SANDBOX_SEATBELT_DENY` empty.
- Automated tests list: add `tests/seatbelt`, `tests/portability`; update serve/launcher descriptions.
- Manual checklist: append items (numbering continues from 73):
  74. macOS auto backend: plain `asb` reports `Sandbox: seatbelt`; `--runtime docker` warns and uses Docker Desktop.
  75. macOS write lockdown: workspace write and `git commit` succeed; `touch ~/ai-sandbox-escape` fails; a write through a workspace symlink pointing outside fails.
  76. macOS secrets: `cat ~/.ssh/*` fails; `seatbelt.deny` additions are also unreadable.
  77. macOS tool persistence: Claude/Codex/OpenCode session and config writes persist under the real home; `~/.claude.json` lock/temp files work.
  78. macOS mounts: `--mount DIR:rw` writes succeed; default `ro` writes fail; `:ro` auto mounts remain read-only.
  79. macOS git: `which git` is the generated wrapper; `git push` blocked; `git status`/`commit` work; `REAL_GIT` resolves a Homebrew git.
  80. macOS serve: `serve start/attach/stop` and `list` work with `runtime=seatbelt`; the URL is reachable from another device on the LAN; the password never appears in `ps`.
  81. Linux auto: with bwrap usable, plain `asb` uses bwrap; with userns blocked, it warns and falls back to Docker; with neither, it exits non-zero listing both.
  82. Cross-platform explicit values: `--runtime bwrap` on macOS and `--runtime seatbelt` on Linux both fail with a native-backend pointer.
  83. bash 3.2: `oc-sandbox list`, both `--help` outputs, and completions work under `/bin/bash` 3.2.
  84. macOS install: `install.sh` installs the new libs/profile and skips the systemd unit with a message.

- [ ] **Step 6: Check the docs-sync checklist**

Verify every new env var/knob/file appears in README, `config.example.yaml`, configuration, architecture, development, install and PKGBUILD. Grep for `seatbelt`, `SANDBOX_SEATBELT_DENY`, `runtime_is_host`, `serve_*_host`, and `AI_SANDBOX_PLATFORM`; confirm `--help` and completions match the parser.

- [ ] **Step 7: Commit**

```bash
git add README.md docs/configuration.md docs/architecture.md docs/tradeoffs.md docs/development.md
git commit -m "docs: document macOS Seatbelt support and automatic backend selection"
```

---

### Task 8: Final verification and handoff

**Files:** none (verification only).

- [ ] **Step 1: Syntax-check every shipped script**

Run:

```bash
for f in bin/ai-sandbox bin/oc-sandbox install.sh share/ai-sandbox/lib/*.sh \
         share/ai-sandbox/git-wrapper share/ai-sandbox/playwright-mcp; do
  bash -n "$f" || echo "SYNTAX FAIL: $f"
done
```

Expected: no output.

- [ ] **Step 2: Run all tests**

Run: `bash tests/run-all.sh`
Expected: every suite passes; `tests/seatbelt` reports `SKIP` only for the Darwin integration line.

- [ ] **Step 3: Run the Docker regression explicitly**

Run: `bash tests/launcher/test.sh` and confirm the captured Docker command assertions pass unchanged. Optionally diff one captured argv against `git show HEAD:tests/launcher/test.sh` expectations (the tests are the lock).

- [ ] **Step 4: Install into a temp prefix and smoke-test resolution**

Run:

```bash
PREFIX="$(mktemp -d)" ./install.sh
PREFIX="$PREFIX" bash -c 'source "$PREFIX/share/ai-sandbox/lib/common.sh"; source "$PREFIX/share/ai-sandbox/lib/host.sh"; PLATFORM=linux; RUNTIME=""; echo "$(runtime_priority)"'
```

Expected: `bwrap docker`; the installed tree contains `lib/host.sh`, `lib/seatbelt.sh`, `seatbelt/base.sbpl`.

- [ ] **Step 5: Report macOS verification status honestly**

State in the final report: structural tests and the Darwin-only integration test are in place, but no real macOS execution was possible in this Linux environment; items 74–80 and 83–84 of the manual checklist remain to be run on a Mac before release.

- [ ] **Step 6: Review the branch**

Inspect `git log --oneline main..HEAD` and `git diff --stat main...HEAD`. Confirm coherent commits and no stray research artifacts (`PLAN.md`, `PROGRESS.md`, `sources/` are excluded via `.git/info/exclude` in the worktree, not committed).

---

## Self-review notes (author)

- Spec coverage: platform/selection (Task 2), Seatbelt profile/assembly/git/env/MCP (Task 3), serve/OpenChamber/list (Task 4), CLI/completions/config (Task 5), packaging (Task 6), docs (Task 7), portability (Task 1), verification (Task 8). Network isolation is explicitly a non-goal.
- Type consistency: `select_runtime` produces `RUNTIME`; `runtime_is_host` gates both backends; `host_write_grants` fills `GRANT_WRITE_DIRS`/`GRANT_WRITE_FILES`; `seatbelt_assemble` fills `SEATBELT_ALL_ARGS`/`SEATBELT_ENV_ASSIGNMENTS`; serve functions are `serve_*_host`.
- No placeholders: every code step carries concrete code, and the test fixtures use the exact helper names from the existing suites.
- Refinements made while self-reviewing: explicit Docker is validated but not pre-probed (preserves Docker ordering and the "password rejected before Docker" invariant); `stop`/`attach` skip runtime selection (`SANDBOX_RUNTIME_OPTIONAL`); `host_detach` replaces `setsid` (absent on macOS); `seatbelt.deny` built-ins resolve the current `HOME` at call time; `git.host_config_passthrough: false` maps to `GIT_CONFIG_GLOBAL=/dev/null`; paths with spaces/quotes and symlinked writes have explicit tests.