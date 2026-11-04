# Split `ai-sandbox` into `ai-sandbox` + `oc-sandbox` (shared library)

**Date:** 2026-10-14
**Status:** Draft, pending review
**Scope:** Split the overloaded `bin/ai-sandbox` (one 2,240-line script serving two
lifecycles) into two commands — a lean interactive launcher and an OpenCode
server/UI manager — over a shared shell library. No behavior or
config/env/volume/contract changes beyond the CLI surface.

## Goal

`bin/ai-sandbox` today does two unrelated jobs in one file and one CLI:

1. **One-shot sandbox launch** — run `claude` / `codex` / `opencode`
   interactively (`ai-sandbox [opts] [workspace] [-- args]`).
2. **Long-lived OpenCode server + host UI** — `serve start|stop|attach` and
   `openchamber start|stop`.

The two share most of the engine (config resolution, mounts, git policy,
docker/bwrap rendering, progress) but have nothing else to do with each other.
We split the *command surface* and the *code* along that seam while keeping a
single shared engine:

- `ai-sandbox` — interactive launch only.
- `oc-sandbox` — OpenCode server + OpenChamber only (OpenCode is its only tool).
- A shared `share/ai-sandbox/lib/` sourced by both.

## Non-goals

- No change to container names (`ai-sandbox-serve-<uid>-<hash>`), the
  `~/.local/state/ai-sandbox/serve/...` state dir, the compose project
  (`ai-sandbox-<uid>`), the compose file, or any config/env knob.
- No behavior change to `serve`/`openchamber` semantics, options, defaults, or
  output contracts.
- No new runtime or tool; interactive OpenCode stays under `ai-sandbox`.
- Not implementing the pending `workspace:` invocation-dir spec
  (`2026-10-13-invocation-config-workspace-design.md`); this refactor only moves
  workspace/config resolution into a shared function so that spec can later
  touch one place.
- No `oc-sandbox` interactive launch (decided: server/UI manager only).

## Commands

### `ai-sandbox` (aliases `asb`, `asb-claude`, `asb-codex`, `asb-opencode`)

```
ai-sandbox [OPTIONS] [WORKSPACE] [-- TOOL_ARGS...]
ai-sandbox serve <start|stop|attach> ...        # deprecated forwarder
ai-sandbox openchamber <start|stop> ...         # deprecated forwarder
ai-sandbox oc <...>                             # temporary alias for `oc-sandbox`
```

Options: `--tool`, `--allow-local-git`, `--git-preset`, `--runtime`,
`--read-home`, `--mount`, `-h/--help`, `-V/--version`. The server/UI options
(`--hostname`, `--port`, `--headless`, `--ui-port`, `--ui-host`,
`--keep-server`) are **removed** from `ai-sandbox` and moved to `oc-sandbox`.

### `oc-sandbox` (alias `ocs`)

```
oc-sandbox serve <start|stop|attach> [OPTIONS] [WORKSPACE]
oc-sandbox openchamber <start|stop> [OPTIONS] [WORKSPACE]
```

Options: `--tool opencode[@version]` (any other tool is rejected with a pointer
to `ai-sandbox`), `--runtime docker|bwrap`, `--read-home`, `--mount`,
`--allow-local-git`, `--git-preset`, `--hostname`, `--port`, `--headless`,
`--ui-port`, `--ui-host`, `--keep-server`, `-h/--help`, `-V/--version`.

- Same subcommand grammar and behavior as today's `ai-sandbox serve|openchamber`,
  including `-h/--help` accepted after the subcommand/action and the
  `--` → "serve does not accept tool arguments" rejection.
- No subcommand → usage error (print help to stderr, exit 2).
- No `serve`/`openchamber` action → the existing "requires start, stop, attach
  / start, stop" errors.

## File layout and function placement

```
bin/ai-sandbox                     # interactive CLI + forwarding + main
bin/oc-sandbox                     # serve/openchamber CLI + main
share/ai-sandbox/lib/common.sh     # version, UI, config, tools, env, orchestration
share/ai-sandbox/lib/mounts.sh     # mounts + symlink/worktree detection
share/ai-sandbox/lib/docker.sh     # docker compose run helper + interactive renderer
share/ai-sandbox/lib/bwrap.sh      # bwrap assembler + interactive renderer
share/ai-sandbox/lib/              # installed to <prefix>/share/ai-sandbox/lib
```

Each `bin/*` script resolves the data dir and sources **all four modules at the
top, outside the main guard**:

```bash
PROG=ai-sandbox                    # oc-sandbox sets PROG=oc-sandbox
if [[ -n "${AI_SANDBOX_DIR:-}" ]]; then
  SANDBOX_COMPOSE_DIR="$AI_SANDBOX_DIR"
else
  _script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  SANDBOX_COMPOSE_DIR="$(cd "$_script_dir/../share/ai-sandbox" && pwd)"
fi
for _mod in common mounts docker bwrap; do
  source "$SANDBOX_COMPOSE_DIR/lib/$_mod.sh"
done
```

Consequences:

- `source bin/ai-sandbox` and `source bin/oc-sandbox` both define every shared
  function (the source-level tests keep working).
- `SANDBOX_COMPOSE_DIR` is resolved at source time, so it is available to both
  the module sourcing and the fully-sourced tests. The name is retained (it is
  still the compose dir; it now also holds `lib/`).

### Placement

| Module | Functions |
|---|---|
| `lib/common.sh` | `PROG`/`VERSION`; `launcher_error`, `warn_msg`, `progress_start`, `progress_stop`, `browser_endpoint_reachable`; `check_config`, `resolve`, `resolve_list`, `resolve_version`; `expand_home`, `canonicalize`, `detect_host_version`; `configure_tool`; `resolve_tool`, `resolve_allow_local`, `resolve_git_preset`, `resolve_runtime`, `resolve_read_home`; `configure_proxy_env`, `configure_host_settings`; `resolve_workspace`, `launcher_init`, `launcher_prepare_run` |
| `lib/mounts.sh` | `_add_extra_mount_spec`, `configure_extra_mounts`, `configure_cli_mounts`, `_auto_add_mount`, `detect_git_worktree_mount`, `detect_symlink_mounts`, `detect_workspace_symlink_mounts`, `_init_symlink_roots`, `resolve_symlinks`, `_normalize_symlinks_node`, `_normalize_symlinks_workspace`, `configure_auto_mounts` |
| `lib/docker.sh` | `docker_compose_run` (shared `-p`/`-f` prefix + array ordering), `run_docker_agent` |
| `lib/bwrap.sh` | `bwrap_resolve_host_tool`, `bwrap_prepare_env`, `bwrap_assemble`, `bwrap_available`, `bwrap_rewrite_cont_path`, `bwrap_translate_mounts`, `bwrap_translate_env`, `bwrap_home_layer_path`, `bwrap_prepare_base`, `bwrap_prepare_git`, `run_bwrap_agent` |
| `bin/ai-sandbox` | `print_help`, `parse_launcher_args`, forwarding dispatch, entrypoint-tool detection, interactive main |
| `bin/oc-sandbox` | `print_help`, `parse_oc_args`, `openchamber_ui_host`, `OPENCHAMBER_DEFAULT_*`, `openchamber_load_config`, `openchamber_prepare_start`, `openchamber_start_ui`, `openchamber_stop_ui`, `serve_state_write`, `serve_state_get`, `serve_resolve_shape`, `serve_bwrap_pw_var`, `serve_probe_bwrap`, `serve_start_bwrap`, `serve_stop_bwrap`, `serve_attach_bwrap`, serve/openchamber main |

### Why `docker.sh` and `bwrap.sh` are peers

bwrap has no runtime behind it, so the launcher *assembles* the sandbox from
argv (`bwrap_prepare_base`/`_git`, `bwrap_assemble`, the mount/env translators),
and both the interactive run and the detached server reuse that assembler.

Docker's shape lives in `docker-compose.yml`; there is no assembler — only flag
arrays plus a fixed `docker compose -p … -f … run` prefix. That prefix and the
`-p "$COMPOSE_PROJECT"` invariant are what `docker_compose_run` now owns, and the
interactive run, the warm-up, and the serve run all go through it. So each
runtime gets one module, and the previously duplicated compose prefix gets a
single home.

## Shared orchestration seam

The prepare sequence currently written inline in the single main is extracted
into shared functions so `ai-sandbox` and `oc-sandbox` cannot drift:

- `resolve_workspace` — validate/canonicalize `WORKSPACE_ARG` (or `pwd`), set
  `WORKSPACE_DIR` and `WORKSPACE_CONFIG`. Extracted verbatim; the future
  invocation-dir spec then has one place to change.
- `launcher_init` — config discovery/validation (`WORKSPACE_CONFIG_VALID`,
  `USER_CONFIG_VALID`), install the cleanup trap and initialize its globals
  (`POLICY_FILE`, `MCP_CONFIG_FILE`, `BWRAP_GITCONFIG`, `SERVE_STARTED`,
  `SERVE_STATE_DIR`, `GENERATED_DIR`), resolve progress (`SANDBOX_PROGRESS`) and
  `progress_start`, mirror identity (`SANDBOX_UID/GID/USERNAME/HOME`), resolve and
  configure the selected tool, resolve `RUNTIME`/`READ_HOME`, build
  `PROXY_ENV_ARGS`/`HOST_SETTINGS_*`, build extra/auto mounts, resolve git
  identity knobs, resolve `SANDBOX_CLEANUP`, and set `COMPOSE_PROJECT`.
- `launcher_prepare_run` — the per-run generated/environment bits:
  `GIT_VOLUME_ARGS` + `GIT_ENV_ARGS`, git policy (`POLICY_FILE`,
  `GIT_POLICY_VOLUME_ARGS`), local-override + preset (`GIT_MODE_ENV_ARGS`), the
  browser MCP config (`MCP_CONFIG_FILE`, `BROWSER_*`), and the npx warm-up. It
  reads `GENERATED_DIR` (empty → `mktemp`, set → the serve state dir) in place of
  the current `SERVE_ACTION == start` branching, and honors `SERVE_REUSE`.

Call sites:

- `ai-sandbox`: `resolve_workspace` → `launcher_init` → `launcher_prepare_run` →
  interactive run (`run_docker_agent` / `run_bwrap_agent`).
- `oc-sandbox`: `resolve_workspace` → `launcher_init` → compute
  `SERVE_HASH`/`SERVE_NAME`/`SERVE_STATE_DIR` → handle `stop`/`attach` early
  exits → `start` pre-checks (openchamber prep, `serve_resolve_shape`, password
  checks, duplicate detection which may set `SERVE_REUSE`, `mkdir` state dir) →
  set `GENERATED_DIR="$SERVE_STATE_DIR"` → `launcher_prepare_run` → serve start.

The `-v`/`-e` specification arrays remain the backend seam. `run_docker_agent`
must reproduce today's interactive `docker compose run` byte-for-byte (the
capture tests are the regression lock), and `run_bwrap_agent` must never invoke
`docker`.

## Back-compat and forwarding

`ai-sandbox` dispatches before normal parsing:

- `ai-sandbox oc <...>` → shift `oc`, `exec` the `oc-sandbox` script.
- `ai-sandbox serve <...>` / `ai-sandbox openchamber <...>` → print one
  deprecation line via `warn_msg` naming both `oc-sandbox serve ...` and
  `ai-sandbox oc serve ...`, then `exec` the `oc-sandbox` script with the
  original arguments unchanged.

Forwarding target resolution: prefer `oc-sandbox` in the same directory as the
running script (`$(dirname "${BASH_SOURCE[0]}")/oc-sandbox`, so a repo-checkout
`./bin/ai-sandbox oc …` uses the repo copy), else `command -v oc-sandbox`; error
clearly if neither exists.

`-h/--help`/`-V/--version` given as the *first* argument are still handled by
`ai-sandbox` itself. The subcommand is recognized only as the first argument
(unchanged from today: `--tool opencode serve` has never grouped).

## Version and message prefix

- `VERSION` moves to `lib/common.sh` as its single source. `--version` prints
  `"$PROG $VERSION"` (`oc-sandbox 0.9.0`).
- `PROG` defaults to `ai-sandbox`; `oc-sandbox` sets `oc-sandbox`, so
  `progress_start`/`warn_msg`/`launcher_error` read `oc-sandbox: …`.
- `scripts/bump-version.sh` and `tests/bump-version/test.sh` are retargeted from
  `bin/ai-sandbox` to `share/ai-sandbox/lib/common.sh`, and the "Version bumps"
  doc section is updated (still exactly two placeholders: the lib `VERSION=` and
  `packaging/PKGBUILD` `pkgver=`).

## Packaging and completions

- `install.sh` + `packaging/PKGBUILD`: install `bin/oc-sandbox` (755) and the
  `ocs` symlink; install `lib/common.sh`, `lib/mounts.sh`, `lib/docker.sh`,
  `lib/bwrap.sh` (644); install the new completions.
- Completions:
  - `ai-sandbox.bash` / `_ai-sandbox`: drop `serve`/`openchamber` subcommand and
    option completion; offer only the interactive surface (and `oc` as a
    temporary subcommand). `#compdef` keeps the existing alias set.
  - new `oc-sandbox.bash` / `_oc-sandbox`: offer `serve start|stop|attach` and
    `openchamber start|stop`, `--tool` → `opencode`, the serve/UI options, and
    directory completion for `WORKSPACE`; install to
    `share/bash-completion/completions/oc-sandbox` (+ `ocs` symlink) and
    `share/zsh/site-functions/_oc-sandbox`.

## Tests

- `tests/launcher/test.sh`: keeps sourcing `bin/ai-sandbox`; **moves** the
  serve/openchamber parsing assertions (currently lines ~175–180) and the
  serve/openchamber/`--tool`-after-serve completion assertions (currently
  ~1736–1789) to the new suite, and updates the `serve --help`/`openchamber`
  subhelp assertions (currently ~285–299) to the forwarder behavior.
- `tests/serve/test.sh`, `tests/openchamber/test.sh`: retarget `LAUNCHER` to
  `bin/oc-sandbox` (invocation is already `bash "$LAUNCHER" serve …`). All
  existing captures stay unchanged; they remain the regression lock.
- New `tests/oc-sandbox/test.sh`:
  - `--help`/`--version` for `oc-sandbox`; no-subcommand usage error.
  - serve/openchamber argument parsing (`--hostname` shorthand, `--port`,
    `--ui-*`, `--keep-server` gating, `--` rejection, `-h` after subcommand).
  - `--tool opencode` accepted; `--tool claude|codex` rejected with a pointer to
    `ai-sandbox`.
  - Forwarding: `bash bin/ai-sandbox --version` unaffected; `bash bin/ai-sandbox
    oc --version` runs `oc-sandbox`; `bash bin/ai-sandbox serve --help` warns and
    runs oc-sandbox's help.
  - Sourcing `bin/oc-sandbox` defines the shared functions (no main run).
- `tests/config/test.sh` and `tests/bwrap/test.sh`: unchanged (still source
  `bin/ai-sandbox`; the interactive surface is intact).

## Docs

- `README.md`: rewrite `serve`/`openchamber` examples to `oc-sandbox`; document
  the two commands + `ocs`; note `ai-sandbox oc` is a temporary alias; update the
  alias and completion sections and the Features checklist.
- `docs/configuration.md`: update any `asb serve` invocation examples.
- `docs/architecture.md`: add the two-command + shared-lib structure.
- `docs/development.md`: update the file table, the "functions outside the main
  guard" invariant list (now split across `bin/ai-sandbox`, `bin/oc-sandbox`,
  and `lib/*`), the "Version bumps" section, the "Keeping docs in sync" file
  list, and the manual-testing checklist items for bwrap serve / OpenChamber
  (retarget to `oc-sandbox`) plus a new forwarding item.
- `CLAUDE.md`: add `bin/oc-sandbox` and `share/ai-sandbox/lib/` to the file table.

## Invariants (added / changed)

- `ai-sandbox` and `oc-sandbox` both source all four `lib/` modules at the top,
  outside any main guard; every function listed above stays defined on `source`.
- `VERSION` lives only in `share/ai-sandbox/lib/common.sh` (and `pkgver` in
  `packaging/PKGBUILD`).
- `docker_compose_run` is the only place that builds the
  `docker compose -p "$COMPOSE_PROJECT" -f "$SANDBOX_COMPOSE_DIR/docker-compose.yml" run`
  prefix; the interactive run, the warm-up, the serve run, and the post-exit
  cleanup container all go through it.
- `run_docker_agent`'s emitted argv stays byte-identical (capture tests).
- `GENERATED_DIR` replaces `SERVE_ACTION == start` as the generated-file
  location switch; `SERVE_REUSE` still suppresses regenerating the policy.
- Forwarding: `ai-sandbox serve|openchamber` and `ai-sandbox oc` `exec` the
  sibling `oc-sandbox`; no serve/openchamber logic remains in `bin/ai-sandbox`.

## Migration and compatibility

- Existing `ai-sandbox`/`asb` interactive usage: unchanged.
- Existing `ai-sandbox serve …` / `openchamber …` usage: still works (a
  deprecation line is printed); scripts keep functioning.
- Existing `--tool opencode` on a server command: still accepted.
- Version numbering: no bump is included in this change — `VERSION` keeps its
  current value and only moves files; release-time bumps continue via
  `scripts/bump-version.sh` (retargeted to the lib).

## Testing (manual)

1. `bash tests/run-all.sh` passes (the pre-existing `bwrap` host-resolv.conf
   environmental failures aside).
2. `bash bin/ai-sandbox --help` shows the interactive surface and the
   `oc-sandbox` note; `bash bin/oc-sandbox --help` shows the serve/OpenChamber
   surface.
3. `bash bin/ai-sandbox serve --help` prints the deprecation line and then
   oc-sandbox's help; `bash bin/ai-sandbox oc --version` prints `oc-sandbox …`.
4. `bash bin/oc-sandbox serve start --tool opencode <ws>` behaves exactly as
   `bash bin/ai-sandbox serve start …` did (docker stub or real).
5. `bash bin/oc-sandbox serve start --tool codex <ws>` refuses with a pointer to
   `ai-sandbox`.

## Open questions

None outstanding. Confirmed during brainstorming: full code split into a shared
library; `oc-sandbox` is server/UI-only; four modules with `docker`/`bwrap` as
peers; `serve`/`openchamber` are deprecated forwarders; a temporary
`ai-sandbox oc` alias; `oc-sandbox` accepts `--tool opencode` and rejects others.