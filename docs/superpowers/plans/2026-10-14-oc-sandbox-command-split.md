# oc-sandbox Command Split Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Split `bin/ai-sandbox` into an interactive-only `ai-sandbox` and an OpenCode server/UI `oc-sandbox`, both built on a shared `share/ai-sandbox/lib/` library, with no behavior or contract changes beyond the CLI surface.

**Architecture:** Extract today's single-script engine into four sourced modules (`common`, `mounts`, `docker`, `bwrap`) and a shared orchestration seam (`resolve_workspace` → `launcher_init` → `launcher_prepare_run`). Then move the serve/OpenChamber code and CLI into a new `bin/oc-sandbox`, leaving `ai-sandbox` interactive-only plus deprecated forwarders.

**Tech Stack:** Bash 4+, Docker Compose, bubblewrap, the repo's shell test harness (`bash tests/run-all.sh`).

**Spec:** `docs/superpowers/specs/2026-10-14-oc-sandbox-command-split-design.md`

## Global Constraints

- Bash only; no new runtime dependency.
- `share/ai-sandbox/docker-compose.yml` stays at `share/ai-sandbox/`; the `ai-agent` service name, `IS_SANDBOX=1`, the git wrapper bind, the workspace/home/config binds, and every `docker compose` `-p "$COMPOSE_PROJECT"` all remain.
- Container name `ai-sandbox-serve-<uid>-<hash>`, state dir `~/.local/state/ai-sandbox/serve/...`, compose project `ai-sandbox-<uid>`, and all config/env knob names are unchanged.
- `run_docker_agent`'s emitted `docker compose run` argv must stay byte-identical; `run_bwrap_agent` must never invoke `docker`.
- Both `bin/*` scripts must `source` all four lib modules at the top, outside the main guard, so source-level tests see every function.
- Message prefix is `"$PROG: "`; `PROG` is `ai-sandbox` for the interactive script and `oc-sandbox` for the serve script.
- Run every test from the repo root with `bash tests/run-all.sh`. Baselines: the three `bwrap` integration tests (`launcher sandbox run`, `sandbox cwd`, `bwrap serve start`) already fail in this environment because `/run/systemd/resolve/stub-resolv.conf` cannot be bind-mounted. Treat those three as pre-existing, environment-only failures; every other suite must stay green.

## Review Focus

- **Function name/array drift while moving code.** A moved function that loses or renames a global (e.g. `TOOL_VOLUME_ARGS`, `GIT_MODE_ENV_ARGS`) silently breaks the exact `docker compose run` argv. The launcher capture tests are the lock; run them after every move.
- **`GENERATED_DIR` vs `SERVE_REUSE` in `launcher_prepare_run`.** Interactive must still `mktemp` free-standing policy/MCP files; serve must write them under the state dir and skip them when reusing a server. A wrong branch leaks temp files or overwrites a live server's policy.
- **Forwarder argument fidelity.** `ai-sandbox oc …` / `ai-sandbox serve …` must pass arguments through verbatim (including `--`, spaces, and `=`-forms) and locate the sibling `bin/oc-sandbox`, not an unrelated `PATH` copy.
- **`--tool` handling in `oc-sandbox`.** An omitted `--tool` must force OpenCode (not fall back to the config default `claude`); a non-OpenCode `--tool` must be rejected before any container.
- **`source` side effects.** Sourcing either `bin/*` script must define functions and source the modules without running `main` or emitting output; the existing source-level suites must keep passing.

---

### Task 1: Extract `lib/common.sh` (config, UI, utils, tools, env)

Pure code move; behavior unchanged. Introduces the shared library and the `PROG` prefix.

**Files:**
- Create: `share/ai-sandbox/lib/common.sh`
- Modify: `bin/ai-sandbox`

**Interfaces:**
- Consumes: nothing new.
- Produces: all functions listed below, defined at source time from `bin/ai-sandbox` and `share/ai-sandbox/lib/common.sh`; global `PROG` (default `ai-sandbox`).

- [ ] **Step 1: Create `share/ai-sandbox/lib/common.sh` and move the config/UI/utils/tools/env functions verbatim**

Move these functions **verbatim** (cut the whole function, including its comments) from `bin/ai-sandbox` into the new file, in this order: `check_config`, `resolve`, `resolve_list`, `resolve_version`, `launcher_error`, the progress block (`PROGRESS_MSG`/`PROGRESS_ACTIVE`/`PROGRESS_PID` globals plus `progress_start`, `progress_stop`), `warn_msg`, `browser_endpoint_reachable`, `detect_host_version`, `configure_tool`, `resolve_tool`, `resolve_allow_local`, `resolve_git_preset`, `resolve_runtime`, `resolve_read_home`, `configure_proxy_env`, `configure_host_settings`, `expand_home`, `canonicalize`.

Add this header at the top of the new file:

```bash
#!/usr/bin/env bash
# Shared launcher engine, sourced by bin/ai-sandbox and bin/oc-sandbox.
# Define-only: no top-level side effects, no main. See docs/development.md.

# Message prefix for progress/warnings/errors. The entry scripts set PROG
# before sourcing (ai-sandbox or oc-sandbox); default keeps source-level tests
# and standalone use working.
PROG="${PROG:-ai-sandbox}"
```

Change every literal `ai-sandbox:` in the moved progress/warn/error output to `"$PROG:"` (in `launcher_error`, `progress_start`'s spinner/static lines, and `warn_msg`). Keep the `browser_endpoint_reachable` code unchanged (no prefix).

- [ ] **Step 2: Source the module from `bin/ai-sandbox`**

At the very top of `bin/ai-sandbox`, after `VERSION="0.8.0"`, add the data-dir resolution and module sourcing (this replaces the later inline `AI_SANDBOX_DIR` block and is the pattern `bin/oc-sandbox` will reuse):

```bash
PROG=ai-sandbox
if [[ -n "${AI_SANDBOX_DIR:-}" ]]; then
  SANDBOX_COMPOSE_DIR="$AI_SANDBOX_DIR"
else
  _script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  SANDBOX_COMPOSE_DIR="$(cd "$_script_dir/../share/ai-sandbox" && pwd)"
fi
# shellcheck source=/dev/null
source "$SANDBOX_COMPOSE_DIR/lib/common.sh"
```

Then delete the now-duplicated inline `SANDBOX_COMPOSE_DIR` resolution inside the main guard (originally the `if [[ -n "$AI_SANDBOX_DIR" ]]` block around the old line 1838).

- [ ] **Step 3: Run the suite**

Run: `bash tests/run-all.sh`
Expected: no new failures; only the three known `bwrap` environment failures. Specifically `tests/launcher`, `tests/config`, `tests/serve`, `tests/openchamber` must pass.

- [ ] **Step 4: Commit**

```bash
git add bin/ai-sandbox share/ai-sandbox/lib/common.sh
git commit -m "refactor: extract the launcher's shared engine into lib/common.sh"
```

---

### Task 2: Extract `lib/mounts.sh`

**Files:**
- Create: `share/ai-sandbox/lib/mounts.sh`
- Modify: `bin/ai-sandbox`

**Interfaces:**
- Consumes: `warn_msg`, `canonicalize`, `expand_home`, `resolve_symlinks`'s callers see `PROG`.
- Produces: `_add_extra_mount_spec`, `configure_extra_mounts`, `configure_cli_mounts`, `_auto_add_mount`, `detect_git_worktree_mount`, `detect_symlink_mounts`, `detect_workspace_symlink_mounts`, `_init_symlink_roots`, `resolve_symlinks`, `_normalize_symlinks_node`, `_normalize_symlinks_workspace`, `configure_auto_mounts`.

- [ ] **Step 1: Create the file and move the mount functions verbatim**

Move these functions verbatim from `bin/ai-sandbox` into `share/ai-sandbox/lib/mounts.sh` (keep their existing comments): `_add_extra_mount_spec`, `configure_extra_mounts`, `configure_cli_mounts`, `_auto_add_mount`, `detect_git_worktree_mount`, `detect_symlink_mounts`, `detect_workspace_symlink_mounts`, `_init_symlink_roots`, `resolve_symlinks`, `_normalize_symlinks_node`, `_normalize_symlinks_workspace`, `configure_auto_mounts`.

Header:

```bash
#!/usr/bin/env bash
# Mount detection and assembly (manual --mount/mounts.extra plus auto-detected
# git-worktree and symlink mounts). Sourced by both entry scripts.
```

- [ ] **Step 2: Source it from `bin/ai-sandbox`**

Add the module to the source list (after `common.sh`):

```bash
for _mod in common mounts; do
  # shellcheck source=/dev/null
  source "$SANDBOX_COMPOSE_DIR/lib/$_mod.sh"
done
```

- [ ] **Step 3: Run the suite**

Run: `bash tests/run-all.sh`
Expected: only the three known `bwrap` environment failures.

- [ ] **Step 4: Commit**

```bash
git add bin/ai-sandbox share/ai-sandbox/lib/mounts.sh
git commit -m "refactor: extract mount detection into lib/mounts.sh"
```

---

### Task 3: Extract `lib/docker.sh` and `lib/bwrap.sh`; add `docker_compose_run`

**Files:**
- Create: `share/ai-sandbox/lib/docker.sh`, `share/ai-sandbox/lib/bwrap.sh`
- Modify: `bin/ai-sandbox`

**Interfaces:**
- Produces:
  - `docker_compose_run [ARGS...]` — emits `docker compose -p "$COMPOSE_PROJECT" -f "$SANDBOX_COMPOSE_DIR/docker-compose.yml" run "$@"`.
  - `run_docker_agent`, `run_bwrap_agent`, and every `bwrap_*` function (unchanged signatures).

- [ ] **Step 1: Create `lib/docker.sh` with the shared prefix helper and move `run_docker_agent`**

```bash
#!/usr/bin/env bash
# Docker backend rendering. Sourced by both entry scripts.

# Every `docker compose ... run` goes through here so the per-user project name
# (-p "$COMPOSE_PROJECT") is always passed (see docs/development.md invariants).
docker_compose_run() {
  docker compose -p "$COMPOSE_PROJECT" -f "$SANDBOX_COMPOSE_DIR/docker-compose.yml" run "$@"
}

# Render and run the selected agent in a one-shot Docker container.
# The emitted argv is the regression lock in tests/launcher/test.sh.
run_docker_agent() {
  docker_compose_run \
    --rm \
    -e HOME="${SANDBOX_HOME}" \
    "${PROXY_ENV_ARGS[@]}" \
    "${HOST_SETTINGS_ENV_ARGS[@]}" \
    "${HOST_SETTINGS_VOLUME_ARGS[@]}" \
    "${TOOL_ENV_ARGS[@]}" \
    "${GIT_ENV_ARGS[@]}" \
    "${GIT_MODE_ENV_ARGS[@]}" \
    "${GIT_VOLUME_ARGS[@]}" \
    "${TOOL_VOLUME_ARGS[@]}" \
    "${GIT_POLICY_VOLUME_ARGS[@]}" \
    "${BROWSER_ENV_ARGS[@]}" \
    "${BROWSER_VOLUME_ARGS[@]}" \
    "${EXTRA_MOUNT_VOLUME_ARGS[@]}" \
    -it ai-agent \
    npx --yes "$TOOL_PACKAGE" "${TOOL_DEFAULT_ARGS[@]}" "${TOOL_USER_ARGS[@]}"
}
```

- [ ] **Step 2: Create `lib/bwrap.sh` and move every `bwrap_*` function plus `run_bwrap_agent` verbatim**

Move verbatim from `bin/ai-sandbox`: `bwrap_resolve_host_tool`, `bwrap_prepare_env`, `bwrap_assemble`, `run_bwrap_agent`, `bwrap_available`, `bwrap_rewrite_cont_path`, `bwrap_translate_mounts`, `bwrap_translate_env`, `bwrap_home_layer_path`, `bwrap_prepare_base`, `bwrap_prepare_git`.

Header:

```bash
#!/usr/bin/env bash
# bubblewrap backend: sandbox assembly and the detached-server plumbing shared
# by the interactive run and `oc-sandbox serve`. Sourced by both entry scripts.
```

- [ ] **Step 3: Route the three inline Docker invocations through `docker_compose_run`**

In `bin/ai-sandbox` main, replace the warm-up command
`docker compose -p "$COMPOSE_PROJECT" -f "$SANDBOX_COMPOSE_DIR/docker-compose.yml" run --rm -T …`
with `docker_compose_run --rm -T …`, the serve `run -d -T …` with `docker_compose_run -d -T …`, and the cleanup `run --rm cleanup` with `docker_compose_run --rm cleanup`. Keep every other flag and argument in the same order.

- [ ] **Step 4: Source the modules from `bin/ai-sandbox`**

```bash
for _mod in common mounts docker bwrap; do
  # shellcheck source=/dev/null
  source "$SANDBOX_COMPOSE_DIR/lib/$_mod.sh"
done
```

- [ ] **Step 5: Run the suite**

Run: `bash tests/run-all.sh`
Expected: only the three known `bwrap` environment failures. The launcher capture tests confirm the interactive argv is unchanged.

- [ ] **Step 6: Commit**

```bash
git add bin/ai-sandbox share/ai-sandbox/lib/docker.sh share/ai-sandbox/lib/bwrap.sh
git commit -m "refactor: extract Docker/bwrap rendering and add docker_compose_run"
```

---

### Task 4: Extract the shared orchestration seam

**Files:**
- Modify: `share/ai-sandbox/lib/common.sh`, `bin/ai-sandbox`

**Interfaces:**
- Produces:
  - `resolve_workspace` — reads `WORKSPACE_ARG`; sets/exports `WORKSPACE_DIR`, `USER_CONFIG`, `WORKSPACE_CONFIG`, `WORKSPACE_CONFIG_VALID`, `USER_CONFIG_VALID`; returns non-zero (2) on a bad workspace.
  - `launcher_init` — reads the parsed `CLI_*` globals; installs the EXIT trap; initializes `POLICY_FILE`, `MCP_CONFIG_FILE`, `BWRAP_GITCONFIG`, `SERVE_STARTED`, `SERVE_STATE_DIR`, `GENERATED_DIR`; sets `SANDBOX_PROGRESS`, `SANDBOX_UID/GID/USERNAME/HOME`, `SELECTED_TOOL`, `TOOL_*`, `RUNTIME`, `READ_HOME`, `PROXY_ENV_ARGS`, `HOST_SETTINGS_*`, `EXTRA_MOUNT_VOLUME_ARGS`, `SANDBOX_GIT_IDENTITY_*`, `SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH`, `SANDBOX_CLEANUP`, `COMPOSE_PROJECT`; returns non-zero (2) on a bad runtime.
  - `launcher_prepare_run` — sets `GIT_VOLUME_ARGS`, `GIT_ENV_ARGS`, `GIT_POLICY_VOLUME_ARGS`, `GIT_MODE_ENV_ARGS`, `BROWSER_ENV_ARGS`, `BROWSER_VOLUME_ARGS`, `POLICY_FILE`, `MCP_CONFIG_FILE`; honors `GENERATED_DIR` (empty → `mktemp`, set → that dir) and `SERVE_REUSE`; runs the warm-up.

- [ ] **Step 1: Add `resolve_workspace` to `lib/common.sh` (verbatim extraction)**

```bash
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
  return 0
}
```

- [ ] **Step 2: Add `launcher_init` to `lib/common.sh`**

Move the identity/tool/runtime/proxy/mounts/git-identity/cleanup/compose-project block from `bin/ai-sandbox` main (originally lines ~1747–1833) into this function, in the same order. The trap and its globals go first, then `SANDBOX_PROGRESS` + `progress_start`, then the rest. Do **not** include the serve-only tool check or the `SANDBOX_COMPOSE_DIR` block (the latter moved to source time in Task 1). Body:

```bash
# One-time launcher setup shared by both commands. Consumes the CLI_* globals
# set by the entry script's parser. Returns 2 on an unsupported runtime.
launcher_init() {
  POLICY_FILE=""
  MCP_CONFIG_FILE=""
  BWRAP_GITCONFIG=""
  SERVE_STARTED=false
  SERVE_STATE_DIR=""
  GENERATED_DIR=""
  trap 'progress_stop; if [[ "$SERVE_STARTED" != true ]]; then if [[ -n "$POLICY_FILE" ]]; then rm -f -- "$POLICY_FILE"; fi; if [[ -n "$MCP_CONFIG_FILE" ]]; then rm -f -- "$MCP_CONFIG_FILE"; fi; if [[ -n "${BWRAP_GITCONFIG:-}" ]]; then rm -f -- "$BWRAP_GITCONFIG"; fi; if [[ -n "$SERVE_STATE_DIR" ]]; then rmdir -- "$SERVE_STATE_DIR" 2>/dev/null || true; fi; fi' EXIT

  SANDBOX_PROGRESS="$(resolve SANDBOX_PROGRESS .progress.enabled true)"
  progress_start "Preparing sandbox"

  export SANDBOX_UID="$(resolve SANDBOX_UID .sandbox.uid "$(id -u)")"
  export SANDBOX_GID="$(resolve SANDBOX_GID .sandbox.gid "$(id -g)")"
  export SANDBOX_USERNAME="$(resolve SANDBOX_USERNAME .sandbox.username "$(id -un)")"
  export SANDBOX_HOME="$(resolve SANDBOX_HOME .sandbox.home "/home/$SANDBOX_USERNAME")"

  resolve_tool "$CLI_TOOL" >/dev/null
  SELECTED_TOOL="$CLI_RESOLVED_TOOL"
  configure_tool "$SELECTED_TOOL"

  RUNTIME="$(resolve_runtime "$CLI_RUNTIME")"
  case "$RUNTIME" in
    docker|bwrap) ;;
    *) launcher_error "unsupported runtime '$RUNTIME'; supported runtimes: docker, bwrap"; return 2 ;;
  esac
  READ_HOME="$(resolve_read_home "$CLI_READ_HOME")"
  if [[ "$RUNTIME" == docker && "$CLI_READ_HOME" == true ]]; then
    warn_msg "--read-home has no effect with --runtime docker (it is ignored)."
  fi
  SANDBOX_PROXY_ENV_PASSTHROUGH="$(resolve SANDBOX_PROXY_ENV_PASSTHROUGH .proxy.env_passthrough true)"
  configure_proxy_env
  configure_host_settings

  SANDBOX_EXTRA_MOUNTS="$(resolve_list SANDBOX_EXTRA_MOUNTS .mounts.extra)"
  SANDBOX_EXTRA_MOUNTS_ENABLED="$(resolve SANDBOX_EXTRA_MOUNTS_ENABLED .mounts.enabled true)"
  SANDBOX_AUTO_GIT_WORKTREE="$(resolve SANDBOX_AUTO_GIT_WORKTREE .mounts.auto.git_worktree true)"
  configure_extra_mounts
  configure_cli_mounts
  configure_auto_mounts

  SANDBOX_GIT_IDENTITY_NAME="$(resolve SANDBOX_GIT_IDENTITY_NAME .git.identity.name "")"
  SANDBOX_GIT_IDENTITY_EMAIL="$(resolve SANDBOX_GIT_IDENTITY_EMAIL .git.identity.email "")"
  SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH="$(resolve SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH .git.host_config_passthrough true)"

  SANDBOX_CLEANUP="$(resolve SANDBOX_CLEANUP .sandbox.cleanup true)"
  COMPOSE_PROJECT="ai-sandbox-${SANDBOX_UID}"
  return 0
}
```

- [ ] **Step 3: Add `launcher_prepare_run` to `lib/common.sh`**

Extract the git-volumes/policy/local-override/browser/warm-up block from `bin/ai-sandbox` main (originally lines ~1963–2113). Replace the two `if [[ "$SERVE_ACTION" == start ]]` branch points with `if [[ -n "$GENERATED_DIR" ]]`, and keep the `[[ "${SERVE_REUSE:-false}" != true ]]` guard around the policy file. Signature and the two changed branch points:

```bash
# Per-run generated files and environment: git host-config mounts + identity
# env, git policy/preset, browser MCP config, and the npx warm-up.
# GENERATED_DIR (empty => mktemp, set => that dir) replaces the old serve
# branching; SERVE_REUSE skips regenerating the policy when reusing a server.
launcher_prepare_run() {
  # ... GIT_VOLUME_ARGS / GIT_ENV_ARGS verbatim ...
  # ... policy allow/block + resolve_allow_local + resolve_git_preset ...
  GIT_POLICY_VOLUME_ARGS=()
  if [[ "${SERVE_REUSE:-false}" != true && ( -n "$SANDBOX_GIT_POLICY_ALLOW" || -n "$SANDBOX_GIT_POLICY_BLOCK" ) ]]; then
    if [[ -n "$GENERATED_DIR" ]]; then
      POLICY_FILE="$(mktemp "$GENERATED_DIR/policy.XXXXXX")"
    else
      POLICY_FILE="$(mktemp)"
    fi
    {
      echo "[allow]"
      printf '%s\n' "$SANDBOX_GIT_POLICY_ALLOW"
      echo "[block]"
      printf '%s\n' "$SANDBOX_GIT_POLICY_BLOCK"
    } > "$POLICY_FILE"
    GIT_POLICY_VOLUME_ARGS+=(-v "$POLICY_FILE:/etc/ai-sandbox/git-policy.conf:ro")
  fi
  # ... GIT_MODE_ENV_ARGS + local-override warning verbatim ...

  # browser MCP config: same GENERATED_DIR branch for MCP_CONFIG_FILE
  # ... warm-up uses docker_compose_run, verbatim body otherwise ...
  return 0
}
```

- [ ] **Step 4: Rewrite `bin/ai-sandbox` main to call the seam**

Replace the extracted inline blocks with calls, keeping the serve/interactive branches (still in this file until Task 5):

```bash
resolve_workspace || exit 2
launcher_init || exit 2
# ... existing SERVE_NAME/SERVE_STATE_DIR + serve stop/attach/start blocks ...
#   (for a serve start, set GENERATED_DIR="$SERVE_STATE_DIR" before prepare)
launcher_prepare_run
# ... existing serve-start run / interactive run + cleanup ...
```

For now, set `GENERATED_DIR="$SERVE_STATE_DIR"` immediately before `launcher_prepare_run` when `[[ -n "$SERVE_ACTION" ]]` (this preserves today's serve behavior until Task 5 moves it).

- [ ] **Step 5: Run the suite**

Run: `bash tests/run-all.sh`
Expected: only the three known `bwrap` environment failures.

- [ ] **Step 6: Commit**

```bash
git add bin/ai-sandbox share/ai-sandbox/lib/common.sh
git commit -m "refactor: extract the shared prepare seam into launcher_init/launcher_prepare_run"
```

---

### Task 5: Create `bin/oc-sandbox` and make `ai-sandbox` interactive-only

**Files:**
- Create: `bin/oc-sandbox`
- Modify: `bin/ai-sandbox`
- Modify: `tests/serve/test.sh`, `tests/openchamber/test.sh`
- Modify: `tests/launcher/test.sh`

**Interfaces:**
- Consumes: `resolve_workspace`, `launcher_init`, `launcher_prepare_run`, the four lib modules.
- Produces: `bin/oc-sandbox` with `print_help`, `parse_oc_args`, the moved `openchamber_*`/`serve_*` functions, and a `main` that supports `serve start|stop|attach` and `openchamber start|stop`.

- [ ] **Step 1: Create `bin/oc-sandbox` skeleton**

```bash
#!/usr/bin/env bash

VERSION="0.8.0"   # moved to lib/common.sh in Task 7

PROG=oc-sandbox
if [[ -n "${AI_SANDBOX_DIR:-}" ]]; then
  SANDBOX_COMPOSE_DIR="$AI_SANDBOX_DIR"
else
  _script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  SANDBOX_COMPOSE_DIR="$(cd "$_script_dir/../share/ai-sandbox" && pwd)"
fi
for _mod in common mounts docker bwrap; do
  # shellcheck source=/dev/null
  source "$SANDBOX_COMPOSE_DIR/lib/$_mod.sh"
done

# OpenCode server + OpenChamber UI management.
print_help() { cat <<'EOF'
oc-sandbox - manage an OpenCode server and the host-side OpenChamber UI

USAGE:
  oc-sandbox serve <start|stop|attach> [OPTIONS] [WORKSPACE]
  oc-sandbox openchamber <start|stop> [OPTIONS] [WORKSPACE]

OPTIONS:
  --tool <opencode[@version]>  OpenCode only (optional; other tools are refused).
  --allow-local-git            Block only git push (the local-override mode).
  --git-preset <strict|daily|relaxed>  Git policy preset (default: daily).
  --runtime <docker|bwrap>     Sandbox backend (default: docker).
  --read-home                  bwrap only: make the whole real home readable.
  --mount <HOST[:CONTAINER[:FLAGS]]>   Extra sandbox path (repeatable).
  --hostname <ADDRESS|all|lo>  Server bind address (default: all / 0.0.0.0).
  --port <PORT>                Server port (default: 4096).
  --headless                   API-only server (OpenCode v1 only; no-op for v2).
  --ui-port <PORT>             openchamber only: UI port (default 3000/free).
  --ui-host <ADDRESS|all|lo>   openchamber only: UI bind (default all).
  --keep-server                openchamber stop only: stop the UI, keep the server.
  -h, --help                   Show this help and exit.
  -V, --version                Show the version and exit.

ARGUMENTS:
  WORKSPACE   Directory to sandbox (defaults to the current directory).

See docs/configuration.md; server/UI management was split out of ai-sandbox.
EOF
}
```

- [ ] **Step 2: Add `parse_oc_args` (based on the current `parse_launcher_args`)**

Copy `parse_launcher_args` into `bin/oc-sandbox` as `parse_oc_args`, then: keep the `--opt=value` expansion and the serve/openchamber dispatch; **delete** the interactive `--` handling (replace with `--` → `launcher_error "serve does not accept tool arguments"; return`); keep `--allow-local-git`, `--git-preset`, `--runtime`, `--read-home`, `--mount`, `--tool`, `--hostname`, `--port`, `--headless`, `--ui-port`, `--ui-host`, `--keep-server`; add a no/unknown-subcommand branch before the option loop:

```bash
    case "${1:-}" in
      -h|--help) CLI_HELP=true; return 0 ;;
      "") launcher_error "oc-sandbox requires a subcommand: serve or openchamber"; return ;;
      serve|openchamber) ;;   # handled by the dispatch above this case
      *) launcher_error "unsupported subcommand '$1'; use serve or openchamber"; return ;;
    esac
```

Keep the existing `serve`/`openchamber` dispatch block (action parsing and `SERVE_ACTION`/`OPENCHAMBER_ACTION` mapping) above the option loop.

- [ ] **Step 3: Move `openchamber_*` and `serve_*` into `bin/oc-sandbox`**

Cut verbatim from `bin/ai-sandbox` into `bin/oc-sandbox` (after `parse_oc_args`, before main): `openchamber_ui_host`, `OPENCHAMBER_DEFAULT_SERVER_PASSWORD`/`OPENCHAMBER_DEFAULT_UI_PASSWORD`, `openchamber_load_config`, `openchamber_prepare_start`, `openchamber_start_ui`, `openchamber_stop_ui`, `serve_state_write`, `serve_state_get`, `serve_resolve_shape`, `serve_bwrap_pw_var`, `serve_probe_bwrap`, `serve_start_bwrap`, `serve_stop_bwrap`, `serve_attach_bwrap`.

- [ ] **Step 4: Add `bin/oc-sandbox` main**

Move the serve stop/attach/start blocks (originally lines ~1845–2206) out of `bin/ai-sandbox` main into the new `bin/oc-sandbox` main guard, using the shared seam:

```bash
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
set -e

if [[ "${1:-}" == "--version" || "${1:-}" == "-V" ]]; then
  echo "oc-sandbox $VERSION"
  exit 0
fi
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  print_help
  exit 0
fi

parse_oc_args "$@"
if [[ "${CLI_HELP:-false}" == true ]]; then
  print_help
  exit 0
fi

# OpenCode only: refuse other tools before touching config or containers.
case "${CLI_TOOL%%@*}" in
  opencode|"") ;;
  *) launcher_error "oc-sandbox manages OpenCode only; use 'ai-sandbox --tool ${CLI_TOOL%%@*}'"; exit 2 ;;
esac
[[ -n "$CLI_TOOL" ]] || CLI_TOOL=opencode

resolve_workspace || exit 2
launcher_init || exit 2
[[ "$SELECTED_TOOL" == opencode ]] || { launcher_error "oc-sandbox manages OpenCode only"; exit 2; }

# Per-workspace server identity and state dir (contract: see docs/development.md).
SERVE_HASH="$(printf '%s' "$WORKSPACE_DIR" | git hash-object --stdin)"
SERVE_NAME="ai-sandbox-serve-${SANDBOX_UID}-${SERVE_HASH:0:12}"
SERVE_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/ai-sandbox/serve/$SERVE_NAME"
GENERATED_DIR="$SERVE_STATE_DIR"

# ... moved serve stop / attach / start blocks, with:
#     - every `docker compose -p ... -f ... run` replaced by docker_compose_run
#     - the duplicate-server/SERVE_REUSE logic unchanged
#     - `launcher_prepare_run` called in place of the old inline git/browser/warm-up
#     - `exit 0` at the end of the start branch (no fallthrough to interactive)
fi
```

In the moved start block, replace the old inline prepare with `launcher_prepare_run` and drop the temporary `GENERATED_DIR` assignment added in Task 4 Step 4 (it now lives here).

- [ ] **Step 5: Make `bin/ai-sandbox` interactive-only with forwarders**

In `bin/ai-sandbox`, remove `serve`/`openchamber` from `parse_launcher_args` (dispatch block, `SERVE_*`/`OPENCHAMBER_*` initializers, and the `--hostname/--port/--headless/--ui-port/--ui-host/--keep-server` cases), remove the serve stop/attach/start blocks from main, and add the forwarding dispatch right after the `--help`/`--version` fast paths:

```bash
# Forward the OpenCode server/UI subcommands to the sibling oc-sandbox script.
_oc_sandbox_bin() {
  local dir
  dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [[ -x "$dir/oc-sandbox" ]]; then printf '%s' "$dir/oc-sandbox"
  else command -v oc-sandbox 2>/dev/null
  fi
}
case "${1:-}" in
  oc)
    shift
    OC_BIN="$(_oc_sandbox_bin)"; [[ -n "$OC_BIN" ]] || { launcher_error "oc-sandbox not found on PATH"; exit 2; }
    exec "$OC_BIN" "$@"
    ;;
  serve|openchamber)
    OC_BIN="$(_oc_sandbox_bin)"; [[ -n "$OC_BIN" ]] || { launcher_error "oc-sandbox not found on PATH"; exit 2; }
    warn_msg "'$1' now lives in oc-sandbox; use 'oc-sandbox $1 ...' (or 'ai-sandbox oc $1 ...')"
    exec "$OC_BIN" "$@"
    ;;
esac
```

Remove the now-unused `if [[ -n "$SERVE_ACTION" ]]` tool check and `GENERATED_DIR` line from the interactive path.

- [ ] **Step 6: Retarget the serve/openchamber tests**

In `tests/serve/test.sh` and `tests/openchamber/test.sh`, change `LAUNCHER="$ROOT/bin/ai-sandbox"` to `LAUNCHER="$ROOT/bin/oc-sandbox"`. In `tests/launcher/test.sh`, delete the serve/openchamber parsing assertions (the `parse_launcher_args serve start …` block around line 175) and the serve/openchamber subhelp loop around line 285 (a dedicated suite is added in Task 6); leave the interactive assertions.

- [ ] **Step 7: Run the suite**

Run: `bash tests/run-all.sh`
Expected: only the three known `bwrap` environment failures. `tests/serve` and `tests/openchamber` pass against `bin/oc-sandbox`; `tests/launcher` passes with the moved assertions removed.

- [ ] **Step 8: Commit**

```bash
git add bin/ai-sandbox bin/oc-sandbox tests/serve/test.sh tests/openchamber/test.sh tests/launcher/test.sh
git commit -m "feat(cli): split oc-sandbox out of ai-sandbox"
```

---

### Task 6: Completions and the `tests/oc-sandbox` suite

**Files:**
- Modify: `share/ai-sandbox/completions/ai-sandbox.bash`, `share/ai-sandbox/completions/_ai-sandbox`
- Create: `share/ai-sandbox/completions/oc-sandbox.bash`, `share/ai-sandbox/completions/_oc-sandbox`
- Create: `tests/oc-sandbox/test.sh`
- Modify: `tests/launcher/test.sh`

**Interfaces:**
- Consumes: `bin/ai-sandbox`, `bin/oc-sandbox`, the completion files.
- Produces: `oc-sandbox` bash/zsh completion; a `tests/oc-sandbox/test.sh` suite.

- [ ] **Step 1: Write the failing `tests/oc-sandbox/test.sh`**

```bash
#!/usr/bin/env bash
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

# help / version
out="$(bash "$ROOT/bin/oc-sandbox" --help 2>&1)" && code=0 || code=$?
[[ $code -eq 0 && "$out" == *"oc-sandbox serve"* && "$out" == *"openchamber"* ]] \
  && ok "help: lists serve and openchamber" || bad "help: output ($out)"
out="$(bash "$ROOT/bin/oc-sandbox" --version 2>&1)"
[[ "$out" == oc-sandbox\ * ]] && ok "version: prefix" || bad "version: '$out'"

# no subcommand errors
if bash "$ROOT/bin/oc-sandbox" >/dev/null 2>&1; then bad "no subcommand should fail"; else ok "no subcommand errors"; fi

# --tool gating
if bash "$ROOT/bin/oc-sandbox" serve start --tool codex /tmp >/dev/null 2>&1; then
  bad "--tool codex should be refused"
else ok "--tool codex refused"; fi

# forwarding from ai-sandbox
out="$(bash "$ROOT/bin/ai-sandbox" oc --version 2>&1)"
[[ "$out" == oc-sandbox\ * ]] && ok "ai-sandbox oc forwards" || bad "ai-sandbox oc -> '$out'"
out="$(bash "$ROOT/bin/ai-sandbox" serve --help 2>&1)"
[[ "$out" == *"oc-sandbox"* && "$out" == *"openchamber"* ]] \
  && ok "ai-sandbox serve --help forwards with deprecation" || bad "ai-sandbox serve --help -> '$out'"

# sourcing oc-sandbox defines shared functions without running main
( set -u; source "$ROOT/bin/oc-sandbox"; declare -F serve_start_bwrap >/dev/null && declare -F resolve >/dev/null ) \
  && ok "sourcing oc-sandbox defines shared functions" || bad "sourcing oc-sandbox"

echo ""
echo "Results: $((fail==0 ? 1 : 0)) ok, $((fail)) failed"
exit "$fail"
```

- [ ] **Step 2: Run it to confirm it fails**

Run: `bash tests/oc-sandbox/test.sh`
Expected: FAIL (the file is new; ensure it reports failures, e.g. before the completion/refactor it would fail `--tool codex` if unimplemented). Confirm the suite itself is wired and reports.

- [ ] **Step 3: Split the completions**

- `ai-sandbox.bash` / `_ai-sandbox`: delete the `serve`/`openchamber` branches (the `serve)`/`openchamber)` cases, the `COMP_WORDS[1] == serve|openchamber` guards, and the server/UI options). Keep the interactive options, the `--tool` → `claude codex opencode` completion, `--git-preset`, `--runtime`, `--read-home`, `--mount`, and the workspace directory completion; add `oc` to the offered subcommands.
- New `oc-sandbox.bash` (`_oc_sandbox` + `complete -F _oc_sandbox oc-sandbox ocs`) and `_oc-sandbox` (`#compdef oc-sandbox ocs`): complete `serve start|stop|attach` / `openchamber start|stop`, `--tool` → `opencode`, `--git-preset`, `--runtime`, `--hostname`/`--ui-host` → `all lo`, `--mount` and workspace paths.

- [ ] **Step 4: Move the completion tests into the new suite**

Move the serve/openchamber completion assertions out of `tests/launcher/test.sh` (around lines 1736–1789) into `tests/oc-sandbox/test.sh`, sourcing `completions/oc-sandbox.bash` and using `COMP_WORDS=("oc-sandbox" …)`; add an assertion that `completions/ai-sandbox.bash` no longer offers `serve`/`openchamber` but does offer `oc`.

- [ ] **Step 5: Run the suite**

Run: `bash tests/oc-sandbox/test.sh && bash tests/run-all.sh`
Expected: `tests/oc-sandbox` passes; the full run shows only the three known `bwrap` environment failures.

- [ ] **Step 6: Commit**

```bash
git add share/ai-sandbox/completions bin tests/oc-sandbox tests/launcher/test.sh
git commit -m "feat(completion): add oc-sandbox completion and its test suite"
```

---

### Task 7: Move `VERSION` into the shared library

**Files:**
- Modify: `share/ai-sandbox/lib/common.sh`, `bin/ai-sandbox`, `bin/oc-sandbox`
- Modify: `scripts/bump-version.sh`, `tests/bump-version/test.sh`

**Interfaces:**
- Produces: `VERSION` defined once in `lib/common.sh`; both scripts print `"$PROG $VERSION"`.

- [ ] **Step 1: Move the constant and the print**

Delete `VERSION="0.8.0"` from `bin/ai-sandbox` and the placeholder in `bin/oc-sandbox`, and add `VERSION="0.8.0"` to `lib/common.sh` (top, under `PROG`). Change both scripts' `--version` output to `echo "$PROG $VERSION"`.

- [ ] **Step 2: Retarget `scripts/bump-version.sh`**

Change `BIN_REL="bin/ai-sandbox"` to `LIB_REL="share/ai-sandbox/lib/common.sh"`, and update `BIN_FILE`/`BIN_REL` references, the comments, and the `usage()` text to say the version lives in `share/ai-sandbox/lib/common.sh` and `packaging/PKGBUILD`.

- [ ] **Step 3: Retarget `tests/bump-version/test.sh`**

In `make_fixture`, write `share/ai-sandbox/lib/common.sh` with `VERSION="$ver"` (instead of `bin/ai-sandbox`); change `bin_version()` to read `"$1/share/ai-sandbox/lib/common.sh"`; update the header comment and the "dirty" case (append to the lib file).

- [ ] **Step 4: Update the "Version bumps" doc**

In `docs/development.md`, change the two placeholder locations to `share/ai-sandbox/lib/common.sh` (`VERSION=`) and `packaging/PKGBUILD` (`pkgver=`), leaving everything else the same.

- [ ] **Step 5: Run the suite**

Run: `bash tests/run-all.sh`
Expected: only the three known `bwrap` environment failures; `tests/bump-version` passes; `--version` still works for both commands.

- [ ] **Step 6: Commit**

```bash
git add bin/ai-sandbox bin/oc-sandbox share/ai-sandbox/lib/common.sh scripts/bump-version.sh tests/bump-version/test.sh docs/development.md
git commit -m "refactor: single-source VERSION in lib/common.sh"
```

---

### Task 8: Packaging and installation

**Files:**
- Modify: `install.sh`, `packaging/PKGBUILD`

**Interfaces:**
- Consumes: `bin/oc-sandbox`, `share/ai-sandbox/lib/*.sh`, the new completion files.
- Produces: installed `oc-sandbox` (+ `ocs`), `lib/*.sh`, and completions.

- [ ] **Step 1: Update `install.sh`**

Add `install -m755 "$SCRIPT_DIR/bin/oc-sandbox" "$BIN_DIR/oc-sandbox"` and `ln -sf oc-sandbox "$BIN_DIR/ocs"`. Add a loop installing `lib/common.sh`, `lib/mounts.sh`, `lib/docker.sh`, `lib/bwrap.sh` with `install -m644` into `$DATA_DIR/lib`. Install `oc-sandbox.bash` into `$DATA_DIR/completions`, `$PREFIX/share/bash-completion/completions/oc-sandbox` (plus `ln -sf oc-sandbox …/ocs`), and `_oc-sandbox` into `$PREFIX/share/zsh/site-functions`.

- [ ] **Step 2: Update `packaging/PKGBUILD`**

Mirror the same additions in `package()`, using `$_repodir` and `$pkgdir` (install `bin/oc-sandbox`, `ocs` symlink, the four lib files under `/usr/share/ai-sandbox/lib`, and the oc-sandbox bash/zsh completions).

- [ ] **Step 3: Verify an unprivileged install**

Run:
```bash
PREFIX=/tmp/opencode/asb-install tmp=$(mktemp -d) && PREFIX="$tmp" ./install.sh
ls "$tmp/bin/oc-sandbox" "$tmp/bin/ocs" "$tmp/share/ai-sandbox/lib/common.sh" \
   "$tmp/share/bash-completion/completions/oc-sandbox" "$tmp/share/zsh/site-functions/_oc-sandbox"
"$tmp/bin/oc-sandbox" --version
rm -rf "$tmp"
```
Expected: all paths exist; `--version` prints `oc-sandbox 0.8.0`.

- [ ] **Step 4: Commit**

```bash
git add install.sh packaging/PKGBUILD
git commit -m "chore(packaging): install oc-sandbox, lib modules, and completions"
```

---

### Task 9: Documentation

**Files:**
- Modify: `README.md`, `docs/architecture.md`, `docs/configuration.md`, `docs/development.md`, `CLAUDE.md`

**Interfaces:**
- Consumes: the implemented behavior.
- Produces: synced human docs.

- [ ] **Step 1: `README.md`**

Replace every `asb serve …` / `asb openchamber …` example with `oc-sandbox serve …` / `oc-sandbox openchamber …`; document the two commands, the `ocs` alias, and that `ai-sandbox oc …` (and `ai-sandbox serve|openchamber …`) are temporary/deprecated forwarders. Update the alias list, the completion section, and the Features checklist entry for OpenChamber.

- [ ] **Step 2: `docs/architecture.md`**

Add the two-command layout and the shared `lib/` modules; note that serve/openchamber now live in `bin/oc-sandbox`.

- [ ] **Step 3: `docs/configuration.md`**

Update any `asb serve` invocation examples to `oc-sandbox`.

- [ ] **Step 4: `docs/development.md`**

Update the file table; split the "must remain defined outside the main guard" invariant list across `bin/ai-sandbox`, `bin/oc-sandbox`, and `lib/*`; add the `docker_compose_run` invariant and the `GENERATED_DIR`/`SERVE_REUSE` invariant; update the "Keeping docs in sync" file list; retarget manual-testing items 67–68 to `oc-sandbox` and add a forwarding item (e.g. `bash bin/ai-sandbox serve --help` prints a deprecation line and oc-sandbox help).

- [ ] **Step 5: `CLAUDE.md`**

Add `bin/oc-sandbox` and `share/ai-sandbox/lib/` to the file table.

- [ ] **Step 6: Full verification**

Run:
```bash
bash tests/run-all.sh
bash bin/ai-sandbox --help
bash bin/oc-sandbox --help
```
Expected: only the three known `bwrap` environment failures; both help screens show their own surface with no leakage.

- [ ] **Step 7: Commit**

```bash
git add README.md docs/architecture.md docs/configuration.md docs/development.md CLAUDE.md
git commit -m "docs: describe the ai-sandbox / oc-sandbox split"
```

---

## Self-Review

- **Spec coverage:** command split (Tasks 5–6), four lib modules (Tasks 1–3), `docker_compose_run` (Task 3), shared orchestration seam with `GENERATED_DIR`/`SERVE_REUSE` (Task 4), deprecated forwarders + `ai-sandbox oc` (Task 5), `--tool` gating (Task 5), `VERSION` relocation + bump-version (Task 7), packaging/completions (Tasks 6, 8), docs (Tasks 7, 9). Every spec section maps to a task.
- **Placeholder scan:** new code and tests are shown in full; pure moves name the exact functions and original locations rather than restating 2,000 lines. The `echo "Results"` line in the new test is a summary, with `exit "$fail"` as the real signal.
- **Type/name consistency:** `resolve_workspace`/`launcher_init`/`launcher_prepare_run`/`docker_compose_run`/`GENERATED_DIR`/`SERVE_REUSE`/`PROG`/`VERSION` keep the same names and roles across every task that references them.
- **Review Focus → tests:** argv drift is locked by the existing launcher capture tests (Tasks 1–4); `GENERATED_DIR`/`SERVE_REUSE` by `tests/serve` (Tasks 4–5); forwarder fidelity by Task 6's forwarding tests; `--tool` gating by Task 6; source side effects by the source-level suites (Tasks 1–2, 6).