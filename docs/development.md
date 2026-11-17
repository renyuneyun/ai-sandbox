# Internals

## Key invariants

These must not be broken without updating all affected documentation:

- `share/ai-sandbox/docker-compose.yml` must stay at `share/ai-sandbox/` relative to the repo root (dev-mode detection depends on it).
- The `ai-agent` service name must not change without updating every `docker compose run` call in the script.
- `IS_SANDBOX=1` must remain set in the container environment.
- The git push-blocking entrypoint must remain.
- The `git-wrapper` bind mount (`./git-wrapper:/usr/local/bin/git:ro` in `ai-agent.volumes`) must remain. Removing it disables the git operation policy.
- `share/ai-sandbox/git-wrapper` must be executable (mode 755). `install.sh` and `packaging/PKGBUILD` must install it with mode 755.
- `/usr/local/bin` must precede `/usr/bin` in the container's `PATH` (true for `node:22-bookworm` by default). If the base image changes, verify this.
- The conditional `~/.gitconfig` and `~/.config/git/` mounts built by `launcher_prepare_run` (in `share/ai-sandbox/lib/common.sh`) must check existence before mounting (avoids Docker creating empty stub dirs on the host).
- The entrypoint's `git config --system` calls must use `/usr/bin/git` (not `git`). The wrapper at `/usr/local/bin/git` blocks `config`, which would break the `&&` chain and skip `runuser`, leaving Claude Code running as root.
- The workspace bind, per-UID home named volume, and selected-tool config bind must remain.
- `WORKSPACE_DIR` must be exported before `docker compose up` — the compose file interpolates it.
- `SANDBOX_UID`, `SANDBOX_GID`, `SANDBOX_USERNAME`, and `SANDBOX_HOME` must be exported before `docker compose up` — the compose file interpolates them for volume paths and the user-creation entrypoint.
- `SANDBOX_GIT_IDENTITY_NAME`, `SANDBOX_GIT_IDENTITY_EMAIL`, and `SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH` are launcher-side only — they are NOT exported and NOT interpolated by the compose file. The launcher reads them to build `-e` and `-v` flags for `docker compose run`. Do not add them to the "must be exported" list above.
- `SANDBOX_TOOL`, all `CLAUDE_*`, all `CODEX_*`, and all `OPENCODE_*` profile knobs, `SANDBOX_PROXY_ENV_PASSTHROUGH`, `SANDBOX_CLEANUP`, `SANDBOX_GIT_POLICY_ALLOW`, `SANDBOX_GIT_POLICY_BLOCK`, `SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS`, `SANDBOX_GIT_PRESET`, `SANDBOX_BROWSER_ENABLED`, `SANDBOX_BROWSER_MCP_URL`, `SANDBOX_EXTRA_MOUNTS`, `SANDBOX_EXTRA_MOUNTS_ENABLED`, `SANDBOX_AUTO_GIT_WORKTREE`, `SANDBOX_AUTO_SYMLINKS`, `SANDBOX_AUTO_SYMLINKS_CONFIG`, `SANDBOX_AUTO_SYMLINKS_DEPTH`, and `SANDBOX_PROGRESS` are launcher-side only — they are NOT exported and NOT interpolated by the compose file. The launcher reads them to choose/configure a profile and build `-e` and `-v` flags for `docker compose run`. `GIT_MODE_ENV_ARGS` follows the same conditional-fill pattern as `GIT_ENV_ARGS` and `PROXY_ENV_ARGS`: `SANDBOX_GIT_ALLOW_LOCAL_OPERATIONS` is only added when `true`, while `SANDBOX_GIT_PRESET` is always added (the wrapper itself defaults to `daily`, but the launcher stays explicit).
- Selected-profile config mounts are in the launcher (`TOOL_VOLUME_ARGS`), not in `docker-compose.yml`. `TOOL_VOLUME_ARGS` replaces the former `CLAUDE_VOLUME_ARGS`; the compose file must not mount tool config paths.
- Tool API keys are forwarded dynamically through `TOOL_ENV_ARGS` only when present. Do not add `ANTHROPIC_API_KEY` or `OPENAI_API_KEY` as static Compose environment entries.
- OpenCode maps its resolved version to the right npm package: `1.x` (including the no-host-CLI default) → `opencode-ai`, `2.x` or `latest` → `@opencode/cli`. Both host v1 and v2 versions are mirrored. v2 launches with `--standalone` so each TUI gets a private server on the shared host network; v1 keeps `--auto` only.
- Proxy variables are forwarded through generic `PROXY_ENV_ARGS`, not through a tool profile or static Compose entries. When enabled, collect only non-empty `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY` and lowercase equivalents; preserve each name and value exactly. `configure_proxy_env` must remain outside the main guard for source-level tests.
- Host time and locale are forwarded through `HOST_SETTINGS_ENV_ARGS` and `HOST_SETTINGS_VOLUME_ARGS` for every agent run. Forward non-empty `TZ`, `LANG`, `LANGUAGE`, and standard `LC_*` variables; mount `/etc/localtime` and `/etc/timezone` read-only only when they exist. `configure_host_settings` must remain outside the main guard for source-level tests.
- `GIT_VOLUME_ARGS` remains the conditional read-only host git-config mounts. `GIT_POLICY_VOLUME_ARGS` remains the optional one-invocation generated policy bind.
- The `GIT_POLICY_FILE` path (`/etc/ai-sandbox/git-policy.conf`) is the contract between the launcher and the wrapper. Changing it requires updating both.
- The browser MCP config path (`/etc/ai-sandbox/mcp-config.json`) is the contract between the launcher and the Claude `--mcp-config`; it is generated only when `SANDBOX_BROWSER_ENABLED=true`. Changing it requires updating the launcher and this doc.
- `resolve_list`, `resolve_extra_mounts`, `_serialize_extra_mounts`, `resolve_version`, `resolve_allow_local`, `resolve_git_preset`, `parse_launcher_args`, `resolve_tool`, `detect_host_version`, `configure_tool`, `configure_proxy_env`, `configure_host_settings`, `configure_extra_mounts`, `configure_cli_mounts`, `_add_extra_mount_spec`, `configure_auto_mounts`, `expand_home`, `canonicalize`, `_auto_add_mount`, `detect_git_worktree_mount`, `detect_symlink_mounts`, `detect_workspace_symlink_mounts`, `detect_extra_symlink_mounts`, `_mount_symlink_targets`, `_inside_mounted_root`, `_record_extra_mount_host`, `_init_symlink_roots`, `resolve_symlinks`, `_normalize_symlinks_node`, `_normalize_symlinks_workspace`, `progress_start`, `progress_next`, `progress_stop`, `progress_total_steps`, `warn_msg`, `launcher_error`, `tool_display_name`, `info_block`, and `print_help` must remain defined outside the main guard (for testability), same as `check_config` and `resolve`. After the split, config/UI/utils/tool/orchestration live in `share/ai-sandbox/lib/common.sh`, mount detection in `lib/mounts.sh`, the Docker renderer in `lib/docker.sh`, and the bwrap assembler in `lib/bwrap.sh`; `bin/ai-sandbox` and `bin/oc-sandbox` source all four at the top (outside their main guards), so sourcing either entry script must define the shared functions without running main.
- The generated-file cleanup trap (`trap 'progress_stop; if [[ -n "$POLICY_FILE" ]]; then rm -f -- "$POLICY_FILE"; fi; if [[ -n "$MCP_CONFIG_FILE" ]]; then rm -f -- "$MCP_CONFIG_FILE"; fi' EXIT`, installed unconditionally) must remain. The `progress_stop` call restores the terminal (clears the progress line, shows the cursor) on any exit path; the `if`-guarded `rm` calls keep the trap from changing the script's exit status. Without the `rm`s, temp git-policy and MCP-config files leak in `/tmp`.
- Startup progress semantics: `progress_start`/`progress_next`/`progress_stop`/`progress_total_steps`/`warn_msg` implement a single self-erasing stderr line (spinner on a TTY, static lines otherwise), disabled by `SANDBOX_PROGRESS=false` / `progress.enabled: false`. Each phase is prefixed with a `[step/total]` counter; `progress_total_steps` counts only the phases that apply (the browser probe and the Docker warm-up are conditional). When progress is disabled the launcher must keep the legacy behavior exactly: no progress output AND no warm-up container run. Mid-prepare warnings and launcher errors must go through `warn_msg` / `launcher_error` (which print `warning:` / `error:` labels and suspend the spinner) so they cannot garble an active line. The warm-up keeps a short phase message so the spinner's elapsed seconds stay visible on one line; it captures Docker/npm output and prints it only on failure. The warm-up is best-effort except for SIGINT: docker reporting 130 during the warm-up must abort the launcher instead of falling through to the interactive session. Stop commands reset `PROGRESS_STEP`/`PROGRESS_TOTAL` before their own `Stopping ...` spinner, so a stop never shows a startup `[step/total]` plan. The post-exit cleanup container is captured the same way and warns (with its captured output) only when it fails.
- `WORKSPACE_DIR` must be resolved to an absolute path before `WORKSPACE_CONFIG` is derived from it (the workspace config path is `$WORKSPACE_DIR/.ai-sandbox.yaml`).
- Config file functions (`check_config`, `resolve`) must remain defined outside the main execution guard so tests can source the launcher and call them directly.
- All `docker compose` invocations must pass `-p "$COMPOSE_PROJECT"` (set to `ai-sandbox-${SANDBOX_UID}`) — this namespaces containers and volumes per user, preventing conflicts on multi-user machines.
- Every `docker compose run` must pass `--remove-orphans`. The detached `serve` container is a long-lived one-off in that shared project; once it exits (a crash or reboot, or a never-ready start left for `docker logs` inspection) Compose reports it as an orphan on later runs — e.g. a normal `ai-sandbox` launch prints `Found orphan containers (ai-sandbox-serve-…) for this project`. `--remove-orphans` reclaims exactly those exited/dead one-offs (the set Compose's own orphan check selects, see `isOrphaned` in Compose's `pkg/compose/containers.go`); a running server is never an orphan and is never touched. Both entry scripts inherit this through `docker_compose_run`.
- The names `ai-agent-home`, `ai-sandbox-${SANDBOX_UID}`, and `ai-agent`, plus all installed `ai-sandbox` paths, are stable contracts and must remain unchanged.
- The compose file resolution order must not be reordered without updating the section below.
- The `-v`/`-e` specification arrays are the backend seam: the `docker` renderer (`run_docker_agent`) must reproduce the pre-seam `docker compose run` command — with `--remove-orphans` applied by `docker_compose_run` as the one deliberate addition (see the orphan invariant above) — and the capture tests in `tests/launcher/test.sh` are the regression lock. The `bwrap` renderer must never invoke `docker`.
- `run_docker_agent`, `run_bwrap_agent`, `bwrap_assemble`, `resolve_runtime`, `resolve_read_home`, `bwrap_available`, `bwrap_rewrite_cont_path`, `bwrap_translate_mounts`, `bwrap_translate_env`, `bwrap_home_layer_path`, `bwrap_prepare_base`, `bwrap_prepare_git`, `bwrap_resolve_host_tool`, `bwrap_prepare_env`, `serve_state_write`, `serve_state_get`, `serve_resolve_shape`, `serve_bwrap_pw_var`, `serve_probe_bwrap`, `serve_start_bwrap`, `serve_stop_bwrap`, `serve_running_url`, and `serve_attach_bwrap` must remain defined outside the main guard (source-level tests call them directly). `run_docker_agent` lives in `lib/docker.sh`; the `bwrap_*` functions and `run_bwrap_agent` in `lib/bwrap.sh`; the `serve_*` functions and the `openchamber_*` functions in `bin/oc-sandbox`. `oc_sandbox_list` and `_state_get` (read by `list`) are also in `bin/oc-sandbox` and must stay outside its main guard.
- `share/ai-sandbox/lib/common.sh` is the single source of `VERSION` (and `PROG`); `bin/ai-sandbox` and `bin/oc-sandbox` print `"$PROG $VERSION"`. `scripts/bump-version.sh` rewrites the lib's `VERSION=` and `packaging/PKGBUILD`'s `pkgver=`.
- `docker_compose_run` (in `lib/docker.sh`) is the only place that builds the `docker compose -p "$COMPOSE_PROJECT" -f "$SANDBOX_COMPOSE_DIR/docker-compose.yml" run --remove-orphans` prefix; the interactive run, the warm-up, the serve run, and the post-exit cleanup container all go through it.
- `GENERATED_DIR` selects where `launcher_prepare_run` writes its one-per-run files: empty means `mktemp` (interactive), non-empty means that directory (the OpenCode server's state dir). `SERVE_REUSE=true` suppresses regenerating the git policy. These replace the old `SERVE_ACTION == start` branching.
- `ai-sandbox serve`, `ai-sandbox openchamber`, and `ai-sandbox oc` must `exec` the sibling `oc-sandbox` (located next to the running script, else on `PATH`); no serve/OpenChamber logic may remain in `bin/ai-sandbox`.
- `BWRAP_GITCONFIG` is a one-invocation generated file removed by the launcher exit trap; it must be initialized empty and cleaned alongside `POLICY_FILE` and `MCP_CONFIG_FILE`.
- The bwrap home-layer path (`${XDG_STATE_HOME:-$HOME/.local/state}/ai-sandbox/runtime/bwrap/<hash>/home`) is a stable contract: per-workspace persistence depends on it.
- `SANDBOX_RUNTIME`, `SANDBOX_BWRAP_PASSTHROUGH`, `SANDBOX_BWRAP_DENY`, and `SANDBOX_BWRAP_READ_HOME` are launcher-side only (not exported, not interpolated by the compose file).
- The serve runtime seam: `$SERVE_STATE_DIR/serve.state` is written **only** by the bwrap server; its presence marks a bwrap server, and its absence keeps the Docker `stop`/`attach`/duplicate path byte-identical (container labels). Do not make Docker write it — that would make every later start look like a live/stopped server.
- The serve metadata contract: a Docker server container carries the labels `ai-sandbox.serve.{port,hostname,package,workspace}`, and a bwrap server the matching `serve.state` keys (plus `pgid`/`pw_var`); `oc-sandbox list` reads these. A host OpenChamber UI started by `openchamber start` records `openchamber.state` (`port`, `host`, `workspace`, `server`, optional `data_dir`) in the same per-workspace dir and is removed by `openchamber stop`; `list` shows it as an `openchamber` row linked to its server. Adding or renaming a key requires updating `start`, `list`, and this doc.
- `BWRAP_DETACHED=true` omits `--die-with-parent` (detached server). It is set **only** for the bwrap server start; every interactive run (including `serve attach`) keeps `--die-with-parent`. The detached server is stopped by signalling its recorded process group, not the monitor PID.
- Credentials must never appear in argv: Docker forwards `-e NAME`; bwrap writes a `0600` file in `$SERVE_STATE_DIR`, binds it read-only at `/run/ai-sandbox/server-password`, and reads it into the env via an inner `sh -c` before `exec`. The readiness probe supplies the password through the environment (Node) or `curl --netrc-file`, never argv.
- Generated files a detached bwrap server depends on (`gitconfig`, `server-password`, `server.log`, `server.pgid`) live under `$SERVE_STATE_DIR` so `serve stop` removes them; `bwrap_prepare_git` uses `BWRAP_GENERATED_DIR` for this.
- Website content is generated for the reference docs only: the pages for `docs/configuration.md`, `docs/architecture.md`, and `docs/tradeoffs.md` come from `website/scripts/sync-docs.mjs` and are gitignored. `README.md` is the GitHub front page and `docs/development.md` is contributor-only; neither is published, and links to them point at GitHub. The landing pages and `quickstart.mdx` are site-owned. Adding a docs page or a local link requires updating `PAGES`/`SITE_LINKS`; an unmapped local link must fail the sync rather than silently ship a broken page. The sync also removes previously generated pages that are no longer in `PAGES`.
- `site` and `base` in `website/site.config.mjs` are a contract with the Pages URL (`https://renyuneyun.github.io` + `/ai-sandbox`); `astro.config.mjs` and the sync script import them. Renaming the repository, adding a custom domain, or serving from a user site requires updating that file. Internal links are emitted as base-absolute URLs (generated pages) or built from `import.meta.env.BASE_URL` (site-owned pages), so they do not depend on the URL's trailing slash.

## Keeping docs in sync

Any change to behavior, the CLI, volumes, config/env knobs, or the install layout must keep the human-facing docs accurate — **committed in the same change**, not left for the user to verify afterwards. Run this checklist before finishing.

- [ ] `README.md` — Features checklist, Usage/CLI examples, and any summary of behavior or vision. It is the GitHub front page and is not republished on the site.
- [ ] `website/src/content/docs/index.mdx` + `website/src/content/docs/zh-cn/index.mdx` — landing highlights, cards, and install snippet still match the behavior they summarize.
- [ ] `website/src/content/docs/quickstart.mdx` + `website/src/content/docs/zh-cn/quickstart.mdx` — both quick starts still match Requirements, Installation, Usage, and the default git preset (translations may lag the English docs, but must not contradict them).
- [ ] Generated English reference pages need no manual edit; `npm run build` in `website/` regenerates them from the canonical Markdown.
- [ ] `share/ai-sandbox/config.example.yaml` — every new config key and env var (in the `#` comments) with its default and a one-line purpose.
- [ ] `docs/configuration.md` — the Schema block plus a per-knob section for every new knob/env var (default, precedence, semantics).
- [ ] `docs/architecture.md` — Volume-layout table, Container-environment table, and lifecycle/security-model sections that touch mounts, volumes, env, or network.
- [ ] `docs/development.md` — Key invariants (launcher-side-only knobs, functions that must stay outside the main guard), the config-resolution defaults, and the Manual testing checklist (add/refresh numbered items).
- [ ] `install.sh` + `packaging/PKGBUILD` — add any new installed file (launcher, data file, systemd unit, completion file) to both.
- [ ] `--help` + shell completions — when a CLI option, supported tool, or alias changes, update the relevant `print_help()` (`bin/ai-sandbox` for the interactive surface, `bin/oc-sandbox` for serve/OpenChamber) **and** the matching completion pair (`share/ai-sandbox/completions/ai-sandbox.bash` + `_ai-sandbox`, `oc-sandbox.bash` + `_oc-sandbox`) so each stays in sync with its parser (`parse_launcher_args` / `parse_oc_args`).

**Drift audit** — do this even when you did not author the change:

- Extract every `resolve`/`resolve_list` knob (and the `resolve_symlinks` two-knob result) from `bin/ai-sandbox`, `bin/oc-sandbox`, and `share/ai-sandbox/lib/` and diff the set against `docs/` + `config.example.yaml`. Every knob must appear somewhere.
- Grep for new env vars, CLI flags, or mount-behavior changes and confirm each is documented.
- Diff the `--help` option list and the completion files against the flags `parse_launcher_args` / `parse_oc_args` (and the entrypoint aliases) actually handle; any divergence means a feature shipped without updating `--help`/completions.
- If an older commit shipped a feature without its doc update, fold that doc fix into this change rather than leaving it.
- `docs/superpowers/specs/` and `docs/superpowers/plans/` are historical planning artifacts (they may reference old names like `bin/claude-sandboxed`, `CLAUDE_VOLUME_ARGS`) and are intentionally **not** kept in sync — do not "fix" them as part of the audit.

## Commit granularity

Landing a unit of work includes committing it: make these commits yourself as
you go, without waiting for a manual instruction to commit. A commit should be a
coherent, reviewable **unit of work** — a feature, its
tests, its docs, a refactor — not a step of the process. How you split those
units is a judgment call: one commit carrying the feature, its tests, and its
docs is fine; so is a small set of separate commits (feature / tests / docs).
What matters is that each commit stands on its own and the total stays small.

- **Don't commit the editing trail.** Write the failing test, watch it fail,
  implement, watch it pass — but do not leave a commit per step or per tiny fix.
  While working, fold follow-up edits into the commit that owns the change with
  `git commit --amend`, or `git commit --fixup <sha>` + `git rebase --autosquash`.
- **No trailing `fix:`/`wip:` commits** for something already committed on the
  branch — amend it into its commit instead.
- **Splitting feature / tests / docs into separate commits is fine** when each is
  substantial enough to review on its own. Docs still land in the same piece of
  work (branch/PR) as the behavior, per "Keeping docs in sync" above — they do
  not have to share a commit.
- **Planning artifacts** (`docs/superpowers/`) stay their own `docs:` commit.
- **A separate commit is warranted when a reviewer could accept one and reject
  the other** — e.g. a mechanical seam refactor that lands before the feature
  built on it.
- **Expect a handful of commits per feature, not a dozen — and not one
  mega-commit mixing unrelated changes either.**

The measure is what the history looks like to a reviewer or `git bisect`: a few
logical commits, not a transcript of the editing session.

## Version bumps

The project version is one value duplicated in exactly two places:

- `share/ai-sandbox/lib/common.sh` — the `VERSION="X.Y.Z"` constant (printed by
  `--version` for both `ai-sandbox` and `oc-sandbox`).
- `packaging/PKGBUILD` — `pkgver=X.Y.Z` (with `pkgrel` reset to `1`).

Neither `README.md` nor `docs/` embeds the version, so a bump never needs a docs
update. `scripts/bump-version.sh` rewrites both placeholders and, by default,
commits the change (`chore: bump version to vX.Y.Z`) and creates the matching
lightweight tag `vX.Y.Z`:

```sh
scripts/bump-version.sh minor            # 0.7.1 -> 0.8.0
scripts/bump-version.sh patch            # 0.7.1 -> 0.7.2
scripts/bump-version.sh major            # 0.7.1 -> 1.0.0
scripts/bump-version.sh 0.9.3            # explicit version
scripts/bump-version.sh minor --no-tag   # commit, but no tag
scripts/bump-version.sh minor --no-commit # edit the files only
scripts/bump-version.sh minor --dry-run  # preview, change nothing
```

It reads the current version from `share/ai-sandbox/lib/common.sh` and refuses to run when a
`vX.Y.Z` tag already exists, when the target equals the current version, or
(unless `--no-commit`/`--dry-run`) when the working tree is dirty. Keep the two
placeholders in sync (the script only reads and writes them; it does not
reconcile them if they disagree). The script is dev-only: `install.sh` and
`packaging/PKGBUILD` do **not** install it, so it needs no packaging changes.

## Config resolution

Identity, git, proxy, cleanup, policy, browser, mounts, and tool-profile knobs (`SANDBOX_TOOL`, all `CLAUDE_*`, all `CODEX_*`, and all `OPENCODE_*`) are resolved per-knob from four sources in priority order:

1. **Env var** (`SANDBOX_UID`, etc.) - if set and non-empty.
2. **Workspace config** (`$WORKSPACE_DIR/.ai-sandbox.yaml`) - if the key is present and non-null.
3. **User config** (`${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox/config.yaml`) - if the key is present and non-null.
4. **Default** - identity knobs: `$(id -u)`, `$(id -g)`, `$(id -un)`, `/home/$SANDBOX_USERNAME`. Git identity knobs: `""`, `""`. `SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH`: `true`. `SANDBOX_TOOL`: `claude`. Claude and Codex versions use the host CLI version or npm's latest if absent. OpenCode uses the host version or v1 if absent, maps `1.x` → `opencode-ai` and `2.x` → `@opencode/cli`, and launches v2 with `--auto --standalone` (v1 with `--auto` only). All config/data/cache passthrough toggles: `true`. Claude paths: `$HOME/.claude` and `$HOME/.claude.json`; Codex path: `$HOME/.codex`; OpenCode paths: `$HOME/.config/opencode`, `$HOME/.local/share/opencode`, and `$HOME/.cache/opencode`. `SANDBOX_PROXY_ENV_PASSTHROUGH`: `true`. `SANDBOX_CLEANUP`: `true`. `SANDBOX_GIT_POLICY_ALLOW` / `SANDBOX_GIT_POLICY_BLOCK`: empty. `SANDBOX_GIT_PRESET`: `daily` (`strict`/`daily`/`relaxed`; unknown names fall back to `strict`). `SANDBOX_BROWSER_ENABLED`: `false`. `SANDBOX_BROWSER_MCP_URL`: `http://localhost:8931/mcp` (must use the `localhost` hostname — playwright-mcp rejects `127.0.0.1` Host headers with 403). `SANDBOX_EXTRA_MOUNTS`: empty. `SANDBOX_EXTRA_MOUNTS_ENABLED`: `true`. `SANDBOX_AUTO_GIT_WORKTREE`: `true`. `mounts.auto.symlinks` resolves via the polymorphic `resolve_symlinks` (not the scalar `resolve`) into two knobs: `SYMLINKS_CONFIG_ENABLED: true` (config-dir symlink scan on) and `SYMLINKS_WORKSPACE_DEPTH: 3` (default workspace and `mounts.extra` symlink scan depth; each `mounts.extra` map may override it per root; `0` = off unless a root sets its own depth). `SANDBOX_PROGRESS`: `true`. OpenChamber UI knobs: `SANDBOX_OPENCHAMBER_BIN`: `openchamber`; `SANDBOX_OPENCHAMBER_UI_PORT`: unset (OpenChamber then uses 3000 or the next free port); `SANDBOX_OPENCHAMBER_UI_HOST`: `all` (`0.0.0.0`); `SANDBOX_OPENCHAMBER_DATA_DIR`: unset (OpenChamber's own default, `~/.config/openchamber`). The UI password is read from `OPENCHAMBER_UI_PASSWORD` (no config knob); the server password forwarded to the UI is `OPENCODE_PASSWORD` or, failing that, `OPENCODE_SERVER_PASSWORD`. When unset, `openchamber start` falls back to the insecure defaults `opencode` (server) and `openchamber` (UI), printing them with a warning; `serve start` still requires a server password.

These bash functions implement this (config/UI/utils in `share/ai-sandbox/lib/common.sh`, mounts in `lib/mounts.sh`, and the OpenChamber helpers in `bin/oc-sandbox`):

- `check_config FILE` - returns 0 if the file exists, `yq` is on `PATH`, and the YAML parses; returns 1 (with a stderr warning) otherwise. Missing files return 1 silently.
- `resolve ENV_NAME YQ_PATH DEFAULT` - checks the env var, then the validated workspace config, then the validated user config, then the default. Consults `WORKSPACE_CONFIG_VALID` / `USER_CONFIG_VALID` flags set by up-front `check_config` calls.
- `resolve_list ENV_NAME YQ_PATH` - like `resolve` but for YAML arrays. Returns newline-joined values. Used for `git.policy.allow` and `git.policy.block`. No default parameter (empty if nothing set).
- `resolve_extra_mounts` - resolves `mounts.extra`, whose entries may be spec strings or `{path, sandbox_path, mode, symlinks}` maps, into newline-separated spec lines. Maps append `,symlinks=N` (or `symlinks=0` for `false`/`off`); `_serialize_extra_mounts` performs that conversion from a unit-separator-delimited `yq` result. Env `SANDBOX_EXTRA_MOUNTS` (specs) > workspace config > user config; an empty list falls through to the next source, matching `resolve_list`.
- `resolve_symlinks` - resolves the polymorphic `mounts.auto.symlinks` node (bool | int | `{config, workspace}` map) into two globals, `SYMLINKS_CONFIG_ENABLED` (bool) and `SYMLINKS_WORKSPACE_DEPTH` (int: workspace and `mounts.extra` scan depth, `0` = off). Whole-node precedence (workspace beats user), then flat env overrides: `SANDBOX_AUTO_SYMLINKS` (bool/int shorthand — keeps the old boolean's meaning), `SANDBOX_AUTO_SYMLINKS_CONFIG` (bool), `SANDBOX_AUTO_SYMLINKS_DEPTH` (int), the specific ones winning over the shorthand. Defaults: `config: true`, `workspace: 3`.
- `openchamber_load_config` - resolves the OpenChamber UI knobs (`bin`, `ui_port`, `ui_host`, `data_dir`) and the two passwords (with insecure defaults) into `OC_*` globals; CLI flag > env > workspace config > user config > default. `openchamber_ui_host` maps the `all`/`lo` shorthand to a bind address. `openchamber_prepare_start` refuses a missing binary or an OpenCode v1 tool **before** any container starts, and prints the default-password warnings. `openchamber_start_ui` launches the host UI (`OPENCODE_HOST` + `OPENCODE_SKIP_START=true` + `OPENCODE_PASSWORD` + `OPENCHAMBER_UI_PASSWORD`) and records the resolved port; `openchamber_stop_ui` stops that one instance by port. All stay outside the main guard.

`yq` is a host-only dependency. Either mikefarah's Go `yq` or kislyuk's Python `yq` works - the spec uses only `yq '.' file` (validation) and `yq -r '.path' file` (key lookup), which are common-denominator operations.

## Compose file location resolution

Priority order (first match wins), resolved at load time in both `bin/ai-sandbox` and `bin/oc-sandbox`:

1. `$AI_SANDBOX_DIR` — explicit override (must be a full data dir: `docker-compose.yml` + `lib/`)
2. `<script-dir>/../share/` — dev/repo checkout (`bin/` → `share/`)
3. `<script-prefix>/share/ai-sandbox` — installed package

The resolved directory also holds `lib/`, which the entry scripts source; a missing `lib/common.sh` fails fast with an actionable error instead of undefined functions.

## PKGBUILD notes

- `arch=('any')` — no compiled code, pure shell + config.
- PKGBUILD lives in `packaging/`; run `cd packaging && makepkg -si` to build.
- `source=()` is empty — no fetching step. `_repodir="$(realpath ..)"` is evaluated at parse time (CWD is `packaging/`) and captures the repo root; `package()` installs from there directly.
- Adding new files to `bin/` or `share/` requires updating both `package()` and `install.sh`.
- `url=` points at the GitHub repository; update it if the project moves (for example to a custom website domain). Switch to `source=("git+https://...")` with `sha256sums=('SKIP')` and a proper `pkgver()` function before publishing to AUR.

## Website

The website in `website/` is an [Astro Starlight](https://starlight.astro.build/) site deployed to GitHub Pages at <https://renyuneyun.github.io/ai-sandbox/>. It lives in this repository so documentation changes and their published form land together.

**Content sources.** The reference pages for `docs/configuration.md`, `docs/architecture.md`, and `docs/tradeoffs.md` are generated by `website/scripts/sync-docs.mjs`, which prepends Starlight frontmatter, strips the leading H1, and rewrites links. The generated files are gitignored; never edit them. Page titles match their output filenames, so the sidebar label and URL agree. `README.md` is the GitHub front page, not a site page: it carries the feature checklist, TODO, and testing instructions. `docs/development.md` is contributor-only. Links to either file point at GitHub, and the sync removes any previously generated copy. The landing pages (`index.mdx` and `zh-cn/index.mdx`), both quick starts (`quickstart.mdx` and `zh-cn/quickstart.mdx`), `src/assets/`, and `public/` are site-owned and edited directly; the quick starts summarize requirements, installation, usage, and the git preset and must be reviewed when those change. The sync script fails on an unmapped local link, so adding a docs page means adding it to `PAGES` and `SITE_LINKS`.

**Local development.** `website/.nvmrc` pins Node 26 (used by CI and `nvm`); Astro 7 requires Node 22.23.4+:

```sh
cd website
npm ci
npm run dev      # http://localhost:4321/ai-sandbox/
npm run sync     # regenerate English pages while the dev server runs
npm run build    # production output in website/dist/
npm run check    # validate internal links and anchors (after build)
npm run preview  # serve the built output
```

`npm run dev` and `npm run build` run `sync` first. A running dev server does not watch `README.md`/`docs/`, so run `npm run sync` (or restart) after editing the canonical Markdown.

**i18n.** English is the root locale (`/`); Simplified Chinese is `/zh-cn/`. Starlight translates the UI chrome itself; `src/content/i18n/*.json` only overrides the fallback notice. Pages without a `zh-cn` counterpart are generated as English fallbacks with a notice, so translation can lag deliberately. Only `zh-cn/index.mdx` and `zh-cn/quickstart.mdx` are translated today, so the Chinese sidebar lists the English titles of the fallback pages.

**Deployment.** `.github/workflows/pages.yml` runs on pushes to `main`, on pull requests (build only), and on manual dispatch. The build job installs with `npm ci`, runs `tests/site/test.sh`, builds the site, runs `npm run check` (internal links and anchors), and uploads `website/dist`; the deploy job publishes that artifact. The workflow declares the required `pages: write` / `id-token: write` permissions. GitHub Pages must use **Source: GitHub Actions** (Settings → Pages); the first push to `main` after enabling it publishes the site, and the environment shows the deployed URL. `site` (`https://renyuneyun.github.io`) and `base` (`/ai-sandbox`) live in `website/site.config.mjs` and must match the published URL; a custom domain requires setting `SITE_URL` to the domain and `BASE_PATH` to `/` (then adding the domain in Pages), while a renamed repository requires updating `BASE_PATH`. Internal links are base-absolute or built from `import.meta.env.BASE_URL`, so they work even on the extensionless `/ai-sandbox` URL that `astro dev` serves.

## Manual testing checklist

1. **Dev mode:** run `./bin/ai-sandbox` from the repo root — should pick up `share/ai-sandbox/docker-compose.yml`.
2. **Installed mode:** run `cd packaging && makepkg -si`, then run `ai-sandbox` from an unrelated directory — should pick up `/usr/share/ai-sandbox/docker-compose.yml`.
3. **Override mode:** `AI_SANDBOX_DIR=/some/path ai-sandbox` — should use that path regardless.
4. **Push protection:** inside the container, `git push` should fail with the security message.
5. **Git wrapper:** inside the container, `which git` shows `/usr/local/bin/git`.
6. **Git policy - blocked:** inside the container, `git push`, `git reset --hard`, `git rebase`, `git clean -fd`, `git config --get user.name`, `git commit-tree`, `git update-ref`, `git worktree prune`, `git worktree remove --force` all fail with `[SECURITY]` messages (under the default `daily` preset; the full preset matrix is in items 56-58).
7. **Git policy - allowed:** inside the container, `git status`, `git log`, `git add`, `git commit -m test` (in a repo), `git switch`, `git fetch`, `git worktree remove <path>` (in a repo with a second worktree; the `--force` form stays blocked) all work.
8. **Git config inheritance:** with `~/.gitconfig` on the host, commits inside the container use the host user's identity. Without `~/.gitconfig`, the container starts and git uses defaults.
9. **Automated tests:** run `bash tests/run-all.sh` from the repo root — all test suites pass.
10. **Git identity override:** with `git.identity.name`/`email` set in workspace config, `git commit` inside the container uses the overridden identity. Verify: `git log -1 --format='%an <%ae>'` shows the configured name/email, not host's.
11. **Host passthrough off:** with `git.host_config_passthrough: false`, `/usr/bin/git config user.name` inside the container returns nothing (or git's compiled default), not host's value. `cat ~/.gitconfig` fails (file doesn't exist). Note: `git config` (without `/usr/bin/`) is blocked by the wrapper — use `/usr/bin/git` to introspect.
12. **Identity + passthrough off:** both `git.identity` set and `host_config_passthrough: false`. `git commit` inside the container uses the sandbox identity. `git log -1 --format='%an <%ae>'` shows the configured name/email.
13. **Identity + passthrough on (default):** `git.identity` set, `host_config_passthrough` unset (default true). `git commit` uses the env-var identity. `git config user.name` (via `/usr/bin/git`) still reports host's value (env vars don't affect `git config --get`).
14. **Claude version:** with `claude.version: "2.1.152"` in workspace config, the container runs that version (verify with `claude --version` inside).
15. **Claude config passthrough off:** with `claude.config_passthrough: false`, `~/.claude` is not mounted. `ls ~/.claude` inside the container shows nothing (or the volume's empty dir). Claude starts with `ANTHROPIC_API_KEY` set.
16. **Claude config custom paths:** with `claude.config_dir: /shared/claude` and `claude.config_file: /shared/claude.json`, the container mounts those host paths at `${SANDBOX_HOME}/.claude` and `${SANDBOX_HOME}/.claude.json`. Verify: `ls ~/.claude` inside shows the custom dir's contents, not the host default.
17. **Cleanup off:** with `sandbox.cleanup: false`, no `cleanup` container runs after exit. Stub dirs may remain in the volume (harmless). With cleanup enabled, a `Cleaning up sandbox` progress line appears after the agent exits; Compose's success output is suppressed, and a failure prints `warning: sandbox cleanup failed (exit N)` plus the captured detail without failing the agent's exit status.
18. **Git policy allow:** with `git.policy.allow: ["^reset"]`, `git reset --hard HEAD~1` works inside the container.
19. **Git policy block:** with `git.policy.block: ["^stash pop"]`, `git stash pop` is blocked with a "[SECURITY]" message.
20. **Git policy file:** `cat /etc/ai-sandbox/git-policy.conf` inside the container shows the effective policy.
21. **Git policy doesn't affect unmatched commands:** with `git.policy.allow: ["^reset"]`, `git push` is still blocked.
22. **Git local-override:** with `--allow-local-git`, inside the container `git push` is blocked but `git reset --hard`, `git commit --amend`, `git config user.name X`, `git clean -fd`, `git rebase` all work.
23. **Git local-override config:** with `git.allow_local_operations: true` in workspace config, the same behavior as `--allow-local-git` applies.
24. **Git local-override warning:** with `--allow-local-git` and `git.policy.block: ["^stash pop"]` both set, the launcher prints a warning to stderr about policy rules being ignored.
25. **Git local-override policy ignored:** with `--allow-local-git` and a policy file that blocks `git status`, `git status` still works inside the container.
26. **Default Claude:** `ai-sandbox` launches Claude with its autonomy flag.
27. **Codex host login:** `ai-sandbox --tool codex` uses host `~/.codex` and the Codex autonomy flag.
28. **Codex API-key isolation:** with passthrough disabled and `OPENAI_API_KEY` set, Codex starts without mounting host config.
29. **Pinned versions:** verify both Claude and Codex YAML/env version knobs select the requested releases.
30. **Exact passthrough:** arguments after `--`, including spaces and option-looking values, arrive unchanged.
31. **Unsupported tool:** an unsupported `--tool` exits non-zero and lists Claude, Codex, and OpenCode.
32. **Concurrent profiles:** Claude and Codex containers are independent, their config binds differ, and they share only the documented per-UID `ai-agent-home` named volume.
33. **Proxy passthrough:** set uppercase and lowercase proxy variables to distinct sentinel values; verify all non-empty values are visible inside both Claude and Codex containers and available to `npx`.
34. **Proxy passthrough off:** set `proxy.env_passthrough: false` (and no environment override); verify none of the eight supported proxy variables is present inside the container.
35. **OpenCode host login:** `ai-sandbox --tool opencode` uses host `~/.config/opencode` and `~/.local/share/opencode` (auth + sessions) and the `--auto` autonomy flag.
36. **OpenCode API-key isolation:** with both passthroughs disabled and `OPENAI_API_KEY` (or `ANTHROPIC_API_KEY`) set, OpenCode starts without mounting host config or data.
37. **OpenCode custom paths:** with `opencode.config_dir` / `opencode.data_dir` pointing at custom host paths, the container mounts them at `${SANDBOX_HOME}/.config/opencode` / `${SANDBOX_HOME}/.local/share/opencode`.
38. **Browser disabled (default):** with no browser config, the container has no `PLAYWRIGHT_MCP_URL` env, no `/etc/ai-sandbox/mcp-config.json` mount, and Claude gets no `--mcp-config` arg.
39. **Browser enabled (Claude):** with `browser.enabled: true`, `PLAYWRIGHT_MCP_URL` is passed, the mcp-config is mounted read-only, and Claude's Docker args include `--mcp-config /etc/ai-sandbox/mcp-config.json`.
40. **Browser enabled (Codex/OpenCode):** with `browser.enabled: true` and `--tool codex`, `PLAYWRIGHT_MCP_URL` is still passed but no `--mcp-config` arg is added.
41. **Browser URL override:** with `browser.mcp_url` (or `SANDBOX_BROWSER_MCP_URL`) set, the injected `PLAYWRIGHT_MCP_URL` and the mcp-config `url` both use that value; the default is `http://localhost:8931/mcp` (`localhost`, not `127.0.0.1` — playwright-mcp rejects `127.0.0.1` Host headers with 403).
42. **Browser unstarted hint:** with `browser.enabled: true` and a non-reachable endpoint, the launcher prints the `systemctl --user enable --now ai-sandbox-playwright` hint to stderr. With a reachable endpoint (or browser disabled) it does not.
43. **Extra mount host-only:** with `mounts.extra: ["~/.some-dir"]` pointing at an existing host dir, the dir appears read-only at the same path inside the container (host `/home/<user>/.some-dir` → container `${SANDBOX_HOME}/.some-dir:ro`). Verify with `ls` and attempt a write (should fail).
44. **Extra mount explicit path and rw:** with `mounts.extra: ["/tmp/x:/opt/x:rw"]`, the container sees `/opt/x` read-write (write succeeds in the sandbox and is visible on the host). The map form `{path: /tmp/x, sandbox_path: /opt/x, mode: rw}` produces the same mount, and `SANDBOX_EXTRA_MOUNTS` / `--mount` accept the equivalent `/tmp/x:/opt/x:rw` spec.
45. **Extra mount disabled:** with `mounts.extra` set and `mounts.enabled: false`, no extra `-v` args reach `docker compose run`.
46. **Git worktree auto-mount:** in a linked worktree (`.git` file with `gitdir: <path>`), both the COMMON git dir (`<repo>/.git`, objects/refs) and the worktree git-dir (`<repo>/.git/worktrees/<name>`, HEAD/index) are mounted read-write at the same paths. Verify: `git status`/`git log` work and `git checkout`/`git commit` succeed inside the sandbox. In a normal checkout (`.git` is a dir) nothing extra is mounted.
47. **Submodule auto-mount:** from inside a submodule, its module git-dir (target of the `.git` file, `<repo>/.git/modules/<name>`) is itself the common dir and is mounted rw (a single mount) so git works without the superproject being reachable.
48. **Config-dir symlink auto-mount:** with a skill symlink in `~/.claude/skills` pointing elsewhere, the target is mounted read-only at its real path and `ls -L ~/.claude/skills/<name>` resolves. Symlinks staying inside `~/.claude` are not duplicated.
49. **Auto disabled:** with `mounts.auto.git_worktree: false` (or `mounts.enabled: false`), linked-worktree/submodule git dirs are not auto-mounted.
50. **Browser display detection (Wayland/X11):** with the `ai-sandbox-playwright` unit running on a Wayland session, its startup log reports `using Wayland display: <wl>` and the generated config includes `--ozone-platform=wayland`. On an X11-only box (no `WAYLAND_DISPLAY`/`wayland-0` socket, but `DISPLAY` set) it reports `using X11 display` and passes no ozone arg. Headed with no display at all (no Wayland socket and no `DISPLAY`) exits non-zero with `no display found`, so the unit's `Restart=on-failure` retries; `PLAYWRIGHT_MCP_HEADLESS=true` still launches with no display.
51. **Browser bundled-chromium fallback:** with the unit running where no system chromium/firefox validates against the installed Playwright, its startup log reports `using Playwright's own chromium` and auto-installs it on first need (no crash on the first agent `browser_*` call). With a valid system browser it logs `using system chromium/firefox` and makes no install.
52. **Browser MCP handshake:** with the `ai-sandbox-playwright` service running, `bash tests/browser-mcp/test.sh` passes — the launcher's default URL accepts an MCP `initialize` request with HTTP 200 (a `403 - Access is only allowed at localhost:8931` response means the URL uses a hostname the server rejects, e.g. `127.0.0.1`).
53. **Startup progress:** launching on a terminal shows a self-erasing spinner with elapsed seconds and a `[step/total]` counter that advances through the phases (checking tool and version, preparing host mounts, preparing git protection, checking the browser service when enabled, preparing the tool package under Docker). The total is smaller for bwrap (no warm-up) and when the browser is disabled. The warm-up uses a short `Preparing <tool> (first launch may download it)` message so the spinner's elapsed seconds stay on one line; its Docker/npm diagnostics are captured and appear only if it fails, together with a warning naming the package, exit code, and retry behavior. Warnings (e.g. the browser systemd hint with `browser.enabled: true` and a down endpoint) print as `warning:` lines without garbling the spinner, which resumes after. Ctrl-C during the warm-up aborts the launch instead of starting the interactive session. The final launch block names the tool and backend (`Docker`, or `bwrap` with host binary/private home layer/no image); a missing `Workspace:` line or wrong path is a bug. With `SANDBOX_PROGRESS=false` (or `progress.enabled: false`), there is no progress output and no warm-up container (legacy behavior). Piping stderr to a file shows plain text without ANSI escapes.
54. **OpenCode v1/v2 package mapping:** an installed host OpenCode v1 or v2 is mirrored; without a host CLI or explicit pin, the default is v1. With `OPENCODE_VERSION=1.18.x` the container runs `opencode-ai@1.18.x` with `--auto` only; with `OPENCODE_VERSION=2.x` it runs `@opencode/cli` with `--auto --standalone`. A version bundled into the `--tool` spec (e.g. `--tool opencode@v2.0.18`) is the highest-precedence pin, winning over the env vars and config. Verify that two v2 sandboxes in different workspaces can start while a host-side v2 session is running, and check for shared data-store contention; no per-workspace XDG paths are set by this launcher.
55. **Host time and locale:** with host `TZ` and locale variables set, inspect the warm-up and interactive containers for the same values; when host `/etc/localtime` exists, `date` inside the container uses its timezone. Verify `/etc/localtime` and `/etc/timezone` mounts are read-only when present. Repeat with `oc-sandbox serve start` for the OpenCode server.
56. **OpenCode v2 serve:** `OPENCODE_PASSWORD=<pw> oc-sandbox serve start --tool opencode@2.x --hostname lo --port <p>` starts `@opencode/cli serve` (web UI + API); `curl -u opencode:<pw> http://127.0.0.1:<p>/api/info` returns 200 while missing or wrong auth returns 401/403; `oc-sandbox serve attach --tool opencode@2.x` opens a TUI over `--server`; a phone/browser links via `opencode pair`. `--headless` is accepted and ignored for v2.
57. **Workspace / extra-mount symlink auto-mount:** with a symlink in the workspace pointing outside it (e.g. `ws/link -> ../outside`), the target is mounted read-only at its own path and `ls -L ws/link` resolves inside the sandbox; a symlink pointing inside the workspace is not re-mounted (already resolved). A symlink inside a `mounts.extra` host dir gets the same treatment when its target lies outside every mounted root (workspace, tool config dirs, other extra mounts); a target inside another mounted root is not re-mounted. Each extra entry may set its own depth with the map form (`symlinks: N`, `0`/`false` = off for that root) or with the `,symlinks=N` spec suffix; without it the entry inherits `symlinks.workspace`. Explicit `mounts.extra` / `--mount` entries are applied after auto-detected mounts, so a broad auto ro bind of a symlink target does not shadow an explicitly mounted rw subdirectory. With `symlinks.workspace: 0` (or `SANDBOX_AUTO_SYMLINKS_DEPTH=0`) the workspace and unconfigured extra mounts are not scanned (roots with their own depth still are); with a larger depth a nested link deeper than the default is discovered. `SANDBOX_AUTO_SYMLINKS=false` disables the config scan and the default depth for workspace/extra roots.
58. **Default git preset (daily):** with no `git.policy.preset` set, inside the container `git checkout -- <file>`, `git switch --discard-changes`, `git restore --worktree`, and `git commit --amend` work; `git reset --hard`, `git rebase`, `git checkout -B`, `git switch -C`/`--force-create`, `git branch -f`, `git clean -fd`, `git branch -D`, `git tag -f`, `git stash drop`, `git rm <file>`, `git push`, and `git config --get user.name` are still blocked.
59. **strict preset:** with `git.policy.preset: strict` (or `--git-preset strict`), inside the container `git checkout -- <file>`, `git commit --amend`, and `git restore --worktree` are blocked, while `git status` and `git log` work.
60. **relaxed preset:** with `git.policy.preset: relaxed` (or `--git-preset relaxed`), inside the container `git branch -D <branch>`, `git tag -f`, `git stash drop`, `git clean -fd`, and `git rm <file>` work, but `git reset --hard`, `git rebase`, `git branch -f <branch>`, `git push`, and the plumbing commands stay blocked.
61. **Unknown preset fails safe:** with `SANDBOX_GIT_PRESET=banana` (or `git.policy.preset: banana`), the wrapper behaves as `strict`: `git checkout -- <file>` is blocked.
62. **Preset per repo:** with one workspace using `.ai-sandbox.yaml` `git.policy.preset: strict` and another using `relaxed`, each container enforces its own preset (verify `git checkout -- <file>` blocked in the strict repo and allowed in the relaxed repo).
63. **bwrap backend:** with `bubblewrap` installed and unprivileged user namespaces available, `asb --runtime bwrap <workspace>` runs the host CLI with `IS_SANDBOX=1`, `which git` resolves to the wrapper, `git push` is blocked, and writes succeed in the workspace while failing outside it (e.g. `touch "$HOME/../escape"` fails). The per-workspace home layer persists a file across two runs, and the real `$HOME` is unchanged.
64. **bwrap read-home:** with `--read-home`, files under the real `$HOME` are readable inside the sandbox but a write to one fails or lands only in the layer; without it, an untracked host home path is not readable.
65. **bwrap userns error:** on a host where unprivileged user namespaces are restricted (e.g. Ubuntu 24.04 default), `asb --runtime bwrap` exits non-zero with the AppArmor/sysctl remediation and does not fall back to an unsandboxed run.
66. **bwrap vs docker dispatch:** `asb --runtime bwrap` never invokes `docker`; `asb` (default) still produces the `docker compose run` command (which now includes `--remove-orphans`, see the orphan invariant above).
67. **OpenChamber UI subcommand:** with the host `openchamber` binary on `PATH`, `oc-sandbox openchamber start --tool opencode@2.x <workspace>` starts the sandboxed server and then the host UI; it ends with one compact `OpenChamber ready` block naming the UI URL, server URL, and the `openchamber stop` command. The printed URL loads and shows that workspace's sessions. Without `OPENCODE_PASSWORD` / `OPENCHAMBER_UI_PASSWORD` it prints and warns about the insecure defaults (`opencode` / `openchamber`) and still works; setting them (or `--ui-host lo`) changes the password/bind. `oc-sandbox openchamber stop --tool opencode@2.x <workspace>` shows `Stopping OpenChamber UI` then `Stopping OpenCode server` status lines and ends with an `OpenChamber stopped` block (`UI`, `Server`, `Workspace`). `--keep-server` leaves the server running and prints its URL plus the `serve stop` command. Stopping an already-stopped UI/server is a successful no-op. An explicit `--ui-port` that is already in use fails; without `--ui-port`, an occupied 3000 is reported with the reassigned port. A non-OpenCode tool, or OpenCode v1, is refused before Docker. A separate OpenChamber instance sharing the data dir is untouched by `stop`; `--keep-server` stops only the UI.
68. **bwrap serve / openchamber:** with `bubblewrap` and unprivileged user namespaces available, `oc-sandbox serve start --runtime bwrap --tool opencode <workspace>` finishes with an `OpenCode server ready` block (URL, login variable, attach command, `opencode pair` for v2, and stop command) and the server is reachable at `http://127.0.0.1:4096` (v2: `curl -u opencode:<password> http://127.0.0.1:4096/api/info`). The server survives the launching shell exiting (running `serve start` again reports "server already exists"). `oc-sandbox serve attach --tool opencode <workspace>` opens a TUI in a second sandbox. `oc-sandbox serve stop --tool opencode <workspace>` (no `--runtime` needed — the bwrap server is detected from its recorded state) shows `Stopping OpenCode server`, stops it, leaves no process (`pgrep -af 'opencode serve'` is empty), removes the state dir, and ends with an `OpenCode server stopped` block. A stale record whose process already exited is cleaned up as `already stopped`; stopping again is also a successful no-op. A `--tool opencode@x` pin is warned as ignored, and the server logs to its own `<data-dir>/log/opencode.log`. `oc-sandbox openchamber start --runtime bwrap …` brings up the server and the host UI; a v1 host OpenCode is refused with the 2.0.20+ message.
69. **Browser service upgrade:** after installing over a pre-0.8.1 release, `systemctl --user reenable --now ai-sandbox-playwright` leaves no `default.target.wants` entry, creates `graphical-session.target.wants/ai-sandbox-playwright.service`, and the fresh start logs `using Wayland display`/`using X11 display` (not a pre-session retry loop). A leftover `~/.local/share/systemd/user/ai-sandbox-playwright.service` from `install.sh` shadows the package unit until removed or regenerated. On a host that never reaches `graphical-session.target`, the documented `default.target` drop-in plus `PLAYWRIGHT_MCP_HEADLESS=true` keeps it starting.
70. **Split forwarders:** `asb serve --help` prints a deprecation line naming `oc-sandbox serve …` / `ai-sandbox oc serve …` and then `oc-sandbox`'s help; `asb oc --version` prints `oc-sandbox <version>`; `asb openchamber bogus` forwards and fails with `openchamber requires start or stop`. `asb` and `oc-sandbox` each source the shared library, so sourcing either script defines the shared functions without running a container.
71. **Server listing:** after `oc-sandbox serve start` and `oc-sandbox openchamber start`, `oc-sandbox list` (and `ls`) shows one row per server and one per OpenChamber UI, each with its workspace, backend, package, bind, port, `LINKED` (a server↔openchamber cross-reference), and status; stopping a server or UI removes its row; with nothing running it prints `no servers or OpenChamber UIs` and exits 0. A server started before the workspace path was recorded shows `unknown`, and a recorded UI that no longer answers is `stale`. The listing is read-only and needs no Docker daemon for bwrap rows.
72. **CLI extra mount (`--mount`):** `asb --mount ~/.cache/opencode:rw <workspace>` makes that host dir available read-write at the same path in the sandbox (Docker `-v` / bwrap `--bind`); a bare `--mount DIR` mounts read-only. Repeat the flag for several dirs. A CLI `--mount` is appended after `mounts.extra`, so it wins on same-path overlap. With `mounts.enabled: false` (or `SANDBOX_EXTRA_MOUNTS_ENABLED=false`) it is ignored with a warning; `asb --mount` without a value errors before any container starts.
73. **Stopped server reclamation (no orphan warning):** with an `oc-sandbox serve` server running, stop its container without removing it (`docker stop ai-sandbox-serve-<uid>-<hash>`), then run `asb` (or `oc-sandbox serve start` for another workspace). The launcher must **not** print `Found orphan containers … for this project`, and the stopped container must be gone afterwards (`docker ps -a` no longer lists it) — Compose reclaims it through `docker_compose_run`'s `--remove-orphans`. A *running* server in the same project is left untouched by a concurrent `asb`.
74. **Website build:** with Node 22.23.4+ installed (see `website/.nvmrc`), `cd website && npm ci && npm run build` succeeds and writes `dist/`; `npm run check` reports no broken internal links or anchors. `npm run preview` serves it under `/ai-sandbox/`; the landing page's links resolve, the language picker switches between `/` and `/zh-cn/`, and an untranslated Chinese URL shows the English fallback with the translated notice. `docs/configuration.md` edits appear on `/configuration/` after `npm run sync`, while quickstart and landing edits reload in `npm run dev`.

## Automated tests

Automated tests live in `tests/`. Each subdirectory contains a `test.sh` script for one component. The runner (`tests/run-all.sh`) discovers and executes all `tests/*/test.sh` scripts.

Run all tests from the repo root:

```sh
bash tests/run-all.sh
```

Current test suites:

- `tests/git-wrapper/test.sh` — unit tests for the git wrapper script (policy enforcement, argument parsing). Uses a stubbed real git binary so tests run on the host without Docker.
- `tests/config/test.sh` — unit tests for config resolution (`check_config`, `resolve`). Sources the launcher directly. Requires `yq` on `PATH`; skipped if `yq` is not installed.
- `tests/launcher/test.sh` — unit tests for launcher argument parsing, tool selection, version detection, proxy environment collection, final Docker command assembly, Claude/Codex/OpenCode profile configuration, and startup progress (spinner degradation without a TTY, warning suspension, cache warm-up run assembly, and failure tolerance).
- `tests/browser-mcp/test.sh` — MCP `initialize` handshake smoke test against the launcher's default browser MCP URL (skipped when the host service is not running or `curl` is absent), plus stubbed unit tests for the host-side `share/ai-sandbox/playwright-mcp` wrapper (browser probing/selection, generated config JSON, Wayland/headless flag handling).
- `tests/bwrap/test.sh` — bwrap argv assembly (interactive keeps `--die-with-parent`; `BWRAP_DETACHED` omits it; `BWRAP_GENERATED_DIR` relocates the gitconfig) plus real-bubblewrap integration: reference confinement (workspace writable, outside blocked, `IS_SANDBOX` set), a stub host tool run inside the sandbox without docker, and a detached `serve` lifecycle with a fake `opencode` (start reachable on host loopback, stop tears it down). Skipped when `bwrap` or unprivileged user namespaces are unavailable.
- `tests/serve/test.sh` — stubbed unit tests for `bin/oc-sandbox` `serve start|stop|attach`: Docker command assembly for v1/v2, password forwarding by name, and the bwrap path (detached argv without `--die-with-parent`, `serve.state`, the password absent from argv, `stop` signalling the recorded process group, and `attach` building the interactive sandbox).
- `tests/openchamber/test.sh` — stubbed unit tests for the `bin/oc-sandbox` `openchamber start|stop` wiring: the sandboxed server starts first, the host UI receives `OPENCODE_HOST` / `OPENCODE_SKIP_START=true` / `OPENCODE_PASSWORD`, the resolved UI port is recorded for `stop`, an already-running server is reused (Docker labels or a bwrap `serve.state`), the missing-binary guardrail fires before Docker, passwords default to a printed insecure value with a warning, and a v1 host OpenCode is refused under bwrap.
- `tests/oc-sandbox/test.sh` — unit tests for `bin/oc-sandbox`: subcommand/option parsing, OpenCode-only `--tool` gating, the `ai-sandbox` forwarders, the `list` output, and the `oc-sandbox`/`ai-sandbox` completions. Sources the script; no Docker required.
- `tests/bump-version/test.sh` — runs `scripts/bump-version.sh` in throwaway git repos: patch/minor/major arithmetic, explicit versions, the `--no-commit`/`--no-tag`/`--dry-run` modes, and the guard rails (dirty tree, existing tag, same version, bad/missing selector).
- `tests/site/test.sh` — unit tests for `website/scripts/sync-docs.mjs`: generated reference pages, Starlight frontmatter, stripped H1, rewritten links (including fragments), sidebar order, edit links pointing at the canonical file, and removal of unpublished generated pages. Skipped when `node` is not installed.

To add a new test suite, create `tests/<component>/test.sh` and make it executable. The runner picks it up automatically. A test script should print `PASS:` / `FAIL:` lines and exit non-zero on any failure.

All automated tests must pass before release.
