# How it works

## Overview

1. The launcher parses its own options, one optional workspace, and the exact arguments following `--`.
2. It resolves the workspace, config files, and mirrored container identity.
3. It selects a profile using CLI `--tool` > `SANDBOX_TOOL` > workspace `tool` > user `tool` > Claude.
4. The profile chooses its npm package, host-derived or pinned version, autonomy flag, optional API key, and read/write config binds.
5. The launcher assembles conditional read-only git-config binds, identity overrides, and an optional generated read-only policy bind.
6. When startup progress is enabled (the default), it first runs a non-interactive warm-up container (`npx <package> --version`) that fetches the tool package into the npm cache inside the `ai-agent-home` volume. A self-erasing progress line covers numbered preparation steps (tool/version, host mounts, git protection, optional browser reachability, optional warm-up); the warm-up keeps a short elapsed-time line and captures its Docker and npm diagnostics, printing them only when it fails. A failed warm-up is reported and the interactive run retries as before.
7. In normal mode it runs `docker compose run --remove-orphans --rm`, starting a fresh `ai-agent` container in the per-UID Compose project; with the cache warm, `npx` starts the selected agent from cache. `oc-sandbox serve start` instead runs an OpenCode (v1 or v2) server in a named detached container, while `oc-sandbox serve attach` and `oc-sandbox serve stop` target that container.
8. The root entrypoint creates the mirrored user/group when needed, configures push protection, drops privileges, and execs the selected coding agent.
9. The selected coding agent works in the bind-mounted workspace under the git wrapper policy. Normal interactive containers are removed on exit; a detached server container is removed by `oc-sandbox serve stop`, or reclaimed as a stopped one-off by the next launcher Compose run — `docker_compose_run` always passes `--remove-orphans`, which matches only exited/dead one-off containers and never a running server. Named volumes persist.
10. When enabled and applicable, a one-shot `cleanup` container removes empty mount-point parent stubs (its Compose output is captured and shown only on failure); the generated policy file is removed by the launcher exit trap.

Claude receives `--dangerously-skip-permissions`; Codex receives `--dangerously-bypass-approvals-and-sandbox`. The container limits the blast radius while the selected coding agent operates autonomously.

The resolved tool version is kept stable for the session by disabling the tools' own updaters: Claude Code gets `DISABLE_AUTOUPDATER=1`, OpenCode gets `OPENCODE_DISABLE_AUTOUPDATE=true`, and Codex 0.156+ gets `-c check_for_update_on_startup=false`. Codex 0.156+ also receives `--no-daemon`; 0.157+ is where the shared background daemon (with its own self-updater) starts automatically. The flag is omitted for shared-server-only modes (`agents`, `queue`, or `--remote`) and for older Codex releases that would reject it.

Multiple sessions can run in parallel. Per-user project naming (`ai-sandbox-${SANDBOX_UID}`) isolates different host UIDs; Claude and Codex sessions for one UID share the same `ai-agent-home` named volume. An OpenCode server is named by UID and workspace path. Generated policy and MCP mount files for a detached server remain in the user's state directory until `oc-sandbox serve stop` removes them.

## Commands and shared engine

Two commands share one engine:

- **`ai-sandbox`** (aliases `asb`, `asb-claude`, `asb-codex`, `asb-opencode`) — the interactive sandbox described above.
- **`oc-sandbox`** (alias `ocs`) — the OpenCode server (`serve start|stop|attach`) and OpenChamber UI (`openchamber start|stop`) lifecycle. It is OpenCode-only and owns the server/UI options (`--hostname`, `--port`, `--headless`, `--ui-port`, `--ui-host`, `--keep-server`). It also has `list` (alias `ls`), a read-only report of the servers it can find for this user.

`bin/ai-sandbox` and `bin/oc-sandbox` are thin entry scripts: each resolves the data directory and sources `share/ai-sandbox/lib/{common,mounts,docker,bwrap,host,seatbelt}.sh`, which hold config resolution and the tool profiles, mount detection, the `docker_compose_run` wrapper, platform/runtime selection and shared host-sandbox helpers, the bwrap assembler, and the Seatbelt renderer. `lib/common.sh` also holds the shared prepare seam (`resolve_workspace` → `launcher_init` → `launcher_prepare_run`) that both commands call, so the config/env/mount behavior cannot drift. For backward compatibility, `ai-sandbox serve`/`openchamber` and `ai-sandbox oc …` forward to `oc-sandbox` (with a deprecation notice).

## Runtime backends

The launcher resolves a platform-aware `auto` runtime (`macos` → `seatbelt`; `linux` → `bwrap`, then `docker`; other Unix → `docker`), building one set of mount (`-v HOST:CONT[:FLAGS]`) and environment (`-e NAME=VALUE`) specification arrays and dispatching the interactive run to a backend. An explicit `--runtime` is validated and probed; `auto` walks the priority list, warns per skipped candidate, and fails closed if none works.

- **docker**: the arrays become the `docker compose run` invocation described above. Unchanged, and still explicitly selectable on every platform.
- **bwrap**: a host-integrated Linux backend. The specification arrays are translated into `bwrap` bind/setenv flags, and additional bwrap-only mounts are prepared: `--unshare-all --share-net` namespaces, a read-only system allowlist (`/usr`, `/bin`, `/etc`, ...), `--proc`, `--dev`, a tmpfs `/tmp`, the workspace read-write, and a persistent per-workspace `$HOME` layer. The selected agent runs from the host's own installation (no image, no `npx` download). Generated files that must not be written into the read-only system binds (the git wrapper at `/run/ai-sandbox/bin/git`, a system gitconfig at `/run/ai-sandbox/gitconfig`, the git policy file, and the browser MCP config) live under the writable `/run/ai-sandbox`, with `PATH`, `GIT_CONFIG_SYSTEM`, and `GIT_POLICY_FILE` pointing at them. The host `/etc/localtime` and `/etc/timezone` need no dedicated mount (the `/etc` bind is already read-only). `IS_SANDBOX=1` is set.
- **seatbelt**: a host-integrated macOS backend. A static baseline (`share/ai-sandbox/seatbelt/base.sbpl`) is concatenated with a generated overlay and passed to the pinned `/usr/bin/sandbox-exec -f`. The agent runs from the host's own installation, in the workspace directory (Seatbelt has no `--chdir`), with the inherited host environment plus `IS_SANDBOX=1`, `GIT_CONFIG_SYSTEM`, `GIT_POLICY_FILE`, and `REAL_GIT`. Generated files (profile, wrapper `bin/git`, system gitconfig, policy/MCP config) live in a per-run temp dir, removed on exit, or in the server state dir for `serve`.

The cache warm-up, the cleanup container, the per-UID `ai-agent-home` volume, and root-user mode are docker-only. Version pins do not apply under bwrap or seatbelt. `oc-sandbox serve` and `oc-sandbox openchamber` work under all three backends — see "Serve and OpenChamber".

### bwrap filesystem model

Binds are applied in order (later wins):

1. System toolchain read-only.
2. `$HOME` bound to the persistent per-workspace layer (writes never touch the real home). With `--read-home`, a **per-session** overlay instead, using the real home as the read-only lower layer.
3. Per-user toolchain directories (`.nvm`, `.cargo`, ...) and configured `bwrap.passthrough` paths read-only (or `:rw`). A symlinked toolchain entry is resolved and its physical target bound instead, because bwrap refuses to mount over a symlink destination; a target already visible in the namespace is skipped.
4. Tool-config passthrough directories read-write (the same arrays the Docker backend mounts).
5. The workspace read-write.
6. The whole `mounts.xdg_cache` root when enabled, then the `mounts.android` SDK/NDK, the `~/.gradle` home dirs, and the `~/.emulator_console_auth_token` file, then `mounts.language_caches` host cache dirs (so a nested Gradle cache keeps its own mode), then `mounts.extra` / auto-detected mounts.
7. Secret `bwrap.deny` paths shadowed (read-home mode only).

With `--read-home`, step 2 is an overlayfs whose lower layer is the real home and whose upper/work dirs are unique to the session, so the real home is readable, writes still land in the session layer, and two sessions for the same workspace cannot collide. Overlayfs attaches an upperdir to one live mount only, so a shared upper (or a shared persistent layer used as the upper) would make the second session fail with `EBUSY`; that is why the upper is per-session. The trade-off is that a read-home session's `$HOME` writes are discarded when it ends (the OpenCode state mount, applied after the overlay, is the exception) — the persistent per-workspace layer (`${XDG_STATE_HOME:-~/.local/state}/ai-sandbox/runtime/bwrap/<hash>/home`, used without read-home, and a stable path contract) is not in the overlay because it lives under the real home, and overlayfs rejects nested lower layers. The session layer lives under the workspace state dir (`${XDG_STATE_HOME:-~/.local/state}/ai-sandbox/runtime/bwrap/<hash>/sessions/session.XXXXXX`, inside `$HOME` by default), so it is disk-backed and survives a reboot for inspection. A session that captured writes is **kept after exit** with its path reported, so the copy-up diff can be inspected: regular files and symlinks are created/modified entries, char-device `0:0` entries are deletions, and `user.overlay.opaque` marks a replaced directory. A session that captured no writes leaves an empty overlay upper; that layer holds nothing to inspect and is removed at exit (by `serve stop` for a detached server). Because the layer is inside the real-home lower tree, the sandbox can see the raw upper/work directories at that path; do not modify or remove them from inside a session. `ai-sandbox overlays` enumerates the kept layers (and pre-sessions layers) with their workspace, size, age, and live/referenced/stale status; `ai-sandbox overlays rm` removes explicitly named stale session layers, `ai-sandbox overlays prune` removes stale zero-write layers (with `--older-than <n>[mhd]` widening the selection to older layers with content, and `--empty` restricting an age filter to empty ones), and `rm --legacy` removes a persistent/legacy workspace home layer.

### Seatbelt profile model

The profile is `(version 1)` + `(deny default)` from `base.sbpl` (process, curated mach-lookup, sysctls, IOKit, AF_SYSTEM sockets, `/dev`/pty rules, `network*`), then the generated overlay in this order (Seatbelt is **last-match-wins**, so ordering is the contract):

1. Broad reads: `(allow file-read* file-test-existence)` and `(allow file-read-metadata)`.
2. Writes: an `(allow file-write* ...)` list of canonical paths — the workspace, `$TMPDIR` and `/private/tmp`, the tool config/data/cache/state sources from `TOOL_VOLUME_ARGS`, OpenCode's state directory (`opencode.state_dir`, for locks and prompt-input history), `rw` cache mounts, `:rw` extra/auto mounts, and auto-detected symlink targets opted into `rw` (global `mounts.auto.symlinks.mode: rw` or per-mount `symlinks_mode: rw`). Directory sources use `subpath`; file sources use `literal` plus a sibling regex so adjacent lock/temp/backup files stay writable.
3. Secret denies, last: `file-read*`, `file-write*`, and `file-write-unlink` for each built-in/`seatbelt.deny` path, so denied paths cannot be read or moved into a writable root.

Reads are not restricted to an allowlist: the whole home is visible except the deny list. There is no container-path emulation (no `/run/ai-sandbox` relocation); the generated wrapper/gitconfig/profile use real host paths, and `HOME` is the real home. Paths are canonicalized and escaped; a newline in a path is rejected. `sandbox-exec` is pinned to `/usr/bin/sandbox-exec` (a test-only `SEATBELT_EXEC` override exists).

Because `HOME` stays real, Seatbelt has no per-workspace home layer; see "OpenCode shared state" below for how concurrent sessions and the host share OpenCode state.

### Agent environment note

`launcher_prepare_run` calls `sandbox_info_prepare` (in `lib/common.sh`) after the tool mounts and browser policy are resolved, then every backend carries the note and a short brief:

| Backend | Note path | Brief path | Transport |
|---|---|---|---|
| Docker | `/etc/ai-sandbox/environment.md` | `/etc/ai-sandbox/environment-brief.md` | note read-only `-v` (all tools); brief read-only `-v` for OpenCode |
| bwrap | `/run/ai-sandbox/environment.md` | `/run/ai-sandbox/environment-brief.md` | note `--ro-bind`; brief `--ro-bind` for OpenCode |
| Seatbelt | the real generated path | the real generated path | no mount; OpenCode points at the real brief path |

The note names the backend, workspace, writable/read-only paths, `$HOME`/`--read-home` semantics, tool mounts, git preset, network, browser endpoint, denied secrets, and the rule to request an extra mount from the human. The brief is one short paragraph: it embeds the note path, gives the rule that writes outside the listed paths fail or are discarded, and points at the note for the rest. Both files live in `$GENERATED_DIR` for `serve` (so they survive until `serve stop`) or temporary files for interactive runs (removed by the exit trap). `serve attach` reuses the running server's instructions and does not regenerate either file.

The brief is injected additively into the tool's own instruction channel: Claude Code `--append-system-prompt`, Codex `-c developer_instructions=...`, and OpenCode's `OPENCODE_CONFIG_CONTENT` with an `instructions` entry pointing at the **brief** file (not the note), so OpenCode does not load the full note into every session. OpenCode merges config sources and unions instruction arrays, so existing `AGENTS.md` files and config remain; the full note stays on disk for on-demand reading. The launcher deliberately skips the Codex injection when `~/.codex/config.toml` already defines `developer_instructions`, and skips the OpenCode injection when Seatbelt inherits a host `OPENCODE_CONFIG_CONTENT`; both cases warn and leave the note on disk. The note is advisory/discovery: enforcement remains the bind/mount/Seatbelt policy described above.

### OpenCode shared state

OpenCode state splits across four paths: config, data (session DB, auth), cache, and the state directory (locks, prompt-input history, model preference, service metadata). All four are shared host paths by default. `opencode.state_passthrough` (on by default) mounts the state directory at `${SANDBOX_HOME}/.local/state/opencode`; the backend decides what happens when it is off:

| Backend | OpenCode state (`locks/`, prompt-input history, `model.json`, `service.json`) | Session DB, config, cache, auth |
|---|---|---|
| `bwrap` | Shared host `${XDG_STATE_HOME:-~/.local/state}/opencode`, bound after the home layer, so it also wins under `--read-home`. With `state_passthrough: false`, the per-workspace `$HOME` layer, or the per-session overlay under the workspace state dir with `--read-home` (discarded at exit; kept for inspection when it captured writes, removed when empty). | Shared host paths |
| `docker` | Shared host state dir, bind-mounted over the `ai-agent-home` volume copy. With `state_passthrough: false`, the shared per-UID volume. | Shared host paths |
| `seatbelt` | Real host state path → shared with the host OpenCode and every concurrent sandbox session. There is no mount, so the toggle has no effect. | Shared host paths |

OpenCode v2 (2.2.x) coordinates cross-process state with `Flock` directories under `locks/<hash-of-key>.lock`: one directory per key, a heartbeat, a 60-second stale threshold, and a 5-minute acquire timeout. File locks are keyed by absolute path, so runs in different workspaces normally do not collide; global keys (`credential-refresh:<provider>`, `npm-install:<package>`, `cli-upgrade`) briefly serialize. A lock left behind by a killed process is reclaimed after 60 seconds; a live but hung holder can delay another instance until the timeout. `model.json` uses the lock plus an atomic rename and is live-reloaded. Prompt-input history is appended, with an occasional rewrite when it grows past 50 entries. The session database is SQLite WAL with `busy_timeout=5000`, so writes serialize rather than fail. Sessions live in the shared store, so one started in workspace A appears in workspace B; under Seatbelt, reads are open, so one sandbox can read another's workspace.

User-facing implications and the per-session state-isolation recipe are in [faq.md](faq.md#running-multiple-sessions-at-once).

### Serve and OpenChamber

`serve start|stop|attach` and `openchamber start|stop` work under all three backends; the Docker path is unchanged. Under a host-native backend the server runs the **host's** OpenCode inside a detached sandbox:

- The server is launched detached with its own process group and its PGID is recorded. `host_detach` prefers `setsid` and falls back to bash monitor mode on macOS (which has no `setsid`). `--die-with-parent` is omitted for bwrap; Seatbelt has no such flag. `serve stop` signals that group (SIGTERM, then SIGKILL), which reaches the sandboxed server even under bwrap's PID isolation.
- A host-server record, `serve.state`, is written under the per-user state dir (`…/ai-sandbox/serve/<name>/serve.state`) with `runtime`, `package`, `port`, `hostname`, `workspace`, `pgid`, `pw_var`, and (for a read-home bwrap server) `home_session`. Its **presence marks a host server** (either backend); when it is absent, `stop`/`attach` use the Docker container labels exactly as before, so `oc-sandbox serve stop` (with no `--runtime`) still stops a host server. The `runtime` key tells `attach` which backend to rebuild; `oc-sandbox list` shows it in `BACKEND`. Both backends record the workspace path: Docker uses `ai-sandbox.serve.{port,hostname,package,workspace}` labels, host servers the matching `serve.state` keys. A host OpenChamber UI started by `openchamber start` records `openchamber.state` (`port`, `host`, `workspace`, `server`) in the same per-workspace directory; `openchamber stop` removes it, and `oc-sandbox list` shows it as an `openchamber` row linked to its server.
- The server password is written to a `0600` file in the state dir (bound read-only under bwrap / read from its real path under Seatbelt) and read into the environment by an inner `sh -c` immediately before `exec`; `bwrap --setenv`/argv would otherwise expose it. The Docker path keeps forwarding by name (`-e NAME`); in all cases the value never appears in argv.
- The readiness probe runs on the host against loopback, using Node with the password from the environment, or `curl --netrc-file` as a fallback.
- `serve attach` opens a TUI in a second sandbox sharing the same workspace, rebuilding the recorded backend from `serve.state`. Under bwrap each session (the server and each attach) has its own writable `$HOME` overlay layer under the workspace state dir; with `--read-home` this is what lets both run at the same time. Generated files for a detached server (`profile.sb`, wrapper/gitconfig, credential file, `server.log`, `server.pgid`) live in the state dir so `serve stop` removes them; the read-home session layer is recorded as `home_session` and released at stop: kept and reported when it captured writes, removed when empty.
- Version pins are ignored (the host tool is used), matching interactive host runs; the v1/v2 command and health shape follow the installed version, and OpenCode's own log plus the state dir's `server.log` carry diagnostics.
- Stop/attach skip runtime selection: an unavailable configured backend must not block cleanup or attaching.

## Network isolation

**Current status: no network isolation.** The container uses `network_mode: host`, meaning it shares the host's network namespace. This was chosen for simplicity and allows the container to reach host-local services such as a proxy at `127.0.0.1:1080`.

Host networking provides reachability but does not copy host proxy settings or force traffic through a proxy. The launcher separately builds `PROXY_ENV_ARGS` from non-empty standard host proxy variables when `proxy.env_passthrough` is enabled, then passes those arguments to `docker compose run` before `npx` starts.

Improving network isolation is a planned future goal. The current focus is on filesystem and git-level sandboxing.

### On-host browser service (optional)

A selected agent does not get a browser inside the container. Instead, browser automation is served *from the host*: a Playwright MCP server (the `playwright-mcp` package, shipped as the systemd user unit `ai-sandbox-playwright.service`) listens on `127.0.0.1` on the host. Because the container uses host networking, the agent reaches it at `http://127.0.0.1:<port>/mcp`. The browser runs on the host as the host user, is headed by default (the user sees and can interact with it), and is only launched when the agent first drives a `browser_*` tool. The launcher wires this up when `browser.enabled` is true (or CLI `--browser`): it passes `PLAYWRIGHT_MCP_URL`, and for Claude registers the remote MCP server via a generated read-only `--mcp-config` mounted at `/etc/ai-sandbox/mcp-config.json`. No state from the sandbox reaches the browser. The unit's launcher (`/usr/share/ai-sandbox/playwright-mcp`; `install.sh` places it under `<prefix>/share/ai-sandbox`, `/usr/local` by default) picks a browser and detects the display (Wayland vs X11): it prefers an existing *system* browser (chromium/chrome, then firefox) so the user's normal profile/logins are used — no Playwright browser build is downloaded in that case — and falls back to Playwright's own bundled chromium (auto-installed on first need) when no usable system browser is present. The unit is bound to the graphical session (`After=`/`PartOf=`/`WantedBy=graphical-session.target`): it starts once the desktop session and its display sockets exist and stops with it, so the launcher normally sees a live display when it starts; if it starts before one exists it exits and the unit retries.

### OpenChamber UI (optional)

`oc-sandbox openchamber start` starts the detached OpenCode server (as `serve start` does) and then the OpenChamber web UI **on the host**, attached to that server through `OPENCODE_HOST` + `OPENCODE_SKIP_START=true` + `OPENCODE_PASSWORD`. It adds no container mount or environment variable: the UI is an ordinary host process, reachable by the browser over the host network, and it shares the host network namespace the server already uses. The launcher records the UI port next to the server's state and `stop` targets that one port (`openchamber stop --port`), so a shared OpenChamber data directory with another instance is not disturbed. Because the UI runs on the host, its own terminal and Project Actions (git/GitHub, worktrees, previews) execute on the host — the sandbox bounds the agent's operations, not the UI's host-side tooling.

## Volume layout and lifecycle

| Mount | Scope | Lifecycle |
|---|---|---|
| Workspace bind | Selected project | Host files persist; container is ephemeral |
| `ai-agent-home` named volume | Host UID | Shared across tools/workspaces/sessions until Docker removal |
| Tool-config bind | Host user by default; configurable per workspace | Host files persist; read/write |
| Git-config bind | Host user | Host files persist; read-only in container |
| Generated policy bind | One launcher invocation | Temporary host file removed by exit trap; read-only |
| Git-wrapper bind | Package installation | Persists with installation; read-only |
| Host `/etc/localtime` bind | Host system timezone, when the file exists | Read-only for each agent container |
| Host `/etc/timezone` bind | Host timezone name, when the file exists | Read-only for each agent container |
| Extra/auto passthrough bind | Host paths from `mounts.extra` / `mounts.auto` | Host files persist; read-only by default (manual `:rw` opts in; auto git-worktree is read-write; auto symlink targets follow `mounts.auto.symlinks.mode` / per-mount `symlinks_mode`, default `ro`, `rw` opts in) |
| Cache passthrough bind | Language/package caches from `mounts.language_caches` (default on) and the XDG root from `mounts.xdg_cache` (default off) | Host files persist; per-switch `mode` (default read-write) |
| Android passthrough | SDK/NDK (env or standard paths) plus `~/.android`, `~/.konan`, the whole `~/.gradle` user home, and the emulator console token file (`~/.emulator_console_auth_token`, when present) from `mounts.android` (default on) as binds on Docker/bwrap, with the language catalog’s nested `~/.gradle/caches` mount applied after it; Seatbelt grants the same Gradle home, `~/Library/Caches/TemporaryItems`, and the token file when Android tooling is detected | Host files persist; per-switch `mode` (default read-write); `ro` grants no Seatbelt writes |

The tool-config bind targets `${SANDBOX_HOME}/.claude` and `${SANDBOX_HOME}/.claude.json` for Claude, or `${SANDBOX_HOME}/.codex` for Codex. Each can be disabled independently. Bind mounts follow their host files' lifecycle; unlike them, the Docker-managed named volume outlives each ephemeral container.

Docker is the only backend with volumes and a container lifecycle. bwrap builds a mount namespace from host binds; Seatbelt has no mounts at all — its write allowlist is a kernel path policy, and the tool config/data/cache/state directories are used at their real host paths, so they are shared with the host and concurrent sessions.

## Container environment

The sandbox marker is always set. The selected profile's API key and enabled generic proxy variables are forwarded only when present:

| Variable | Source | Purpose |
|---|---|---|
| `IS_SANDBOX=1` | Hard-coded | Claude Code uses it to permit `--dangerously-skip-permissions` as root; other tools do not consume it |
| `DISABLE_AUTOUPDATER=1` | Launcher (Claude only) | Stops Claude Code's background auto-update so the resolved version stays fixed for the session |
| `OPENCODE_DISABLE_AUTOUPDATE=true` | Launcher (OpenCode only) | Stops OpenCode's auto-update check so the resolved version stays fixed for the session |
| `ANTHROPIC_API_KEY` | Host environment (Claude, if set) | Authenticates Claude without host config |
| `OPENAI_API_KEY` | Host environment (Codex, if set) | Authenticates Codex without host config |
| `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, `NO_PROXY` | Host environment (if non-empty and passthrough enabled) | Configures uppercase-aware proxy clients |
| `http_proxy`, `https_proxy`, `all_proxy`, `no_proxy` | Host environment (if non-empty and passthrough enabled) | Configures lowercase-aware proxy clients |
| `TZ` | Host environment (if non-empty) | Overrides the mounted system timezone when set |
| `LANG`, `LANGUAGE`, standard `LC_*` | Host environment (if non-empty) | Carries the host locale preferences into the container |
| `SANDBOX_GIT_PRESET` | Launcher (`git.policy.preset` / `SANDBOX_GIT_PRESET` / `--git-preset`) | Selects the git-wrapper policy preset (`strict` \| `daily` \| `relaxed`; default `daily`, unknown → `strict`) |
| `OPENCODE_CONFIG_CONTENT` | Launcher (OpenCode only) | Inline config that adds the generated **brief** file to OpenCode's instruction files; OpenCode merges it with the user's config, and the full note stays on disk for on-demand reading |
| `ANDROID_HOME`, `ANDROID_SDK_ROOT` | Detected/selected SDK path (`mounts.android`) | Points Gradle/AGP and `sdkmanager` at the mounted SDK |
| `ANDROID_NDK_HOME`, `ANDROID_NDK_ROOT` | Detected/selected NDK path (`mounts.android`) | Points the NDK consumers at the mounted NDK |

Proxy environment passthrough is tool-neutral and defaults to enabled. `SANDBOX_PROXY_ENV_PASSTHROUGH` / `proxy.env_passthrough` can disable it. Uppercase and lowercase forms are independent and values are forwarded unchanged; proxy URLs are not stored in YAML.

The `/etc/localtime` and `/etc/timezone` mounts and time/locale environment apply to warm-up, interactive, and OpenCode server containers. Containers share the host's kernel clock through Docker; the mounts control how that time is displayed and named when `TZ` is unset. Locale variables select preferences, but the container image must provide a requested locale for programs that require installed locale definitions.

The Docker backend clears the host environment and sets the explicit list above. Host-native backends inherit the host environment (bwrap additionally sets an explicit minimal environment; Seatbelt keeps the inherited one) and add `IS_SANDBOX=1`, `GIT_CONFIG_SYSTEM`, `GIT_POLICY_FILE`, `REAL_GIT`, and the wrapper-first `PATH`.

## Root user mode

When `SANDBOX_UID=0` the entrypoint skips user and group creation and does not call `runuser` — the selected coding agent runs directly as root inside the container. This is mainly useful for CI environments where the container already runs as root.

## Git config inheritance

The host user's `~/.gitconfig` and `~/.config/git/` are bind-mounted into the container at the corresponding paths under `$SANDBOX_HOME`, read-only. Mounts are conditional: if the host path does not exist, the mount is skipped (git uses defaults). Set `git.host_config_passthrough: false` or pass `--no-git-host-config` to skip them for one invocation. Read-only prevents the selected coding agent from modifying the host's git config.

Git config precedence is system < global, so a user's `~/.gitconfig` could override `core.sshCommand` set via `git config --system`. This is acceptable because `git push` is blocked at the wrapper level (see below), and the threat model is accidental damage, not adversarial bypass.

## Git operation policy

A wrapper script at `share/ai-sandbox/git-wrapper` is bind-mounted to `/usr/local/bin/git` in the container (read-only), installed as `bin/git` for Seatbelt, and bound at `/run/ai-sandbox/bin/git` under bwrap. The `node:22-bookworm` image's default `PATH` has `/usr/local/bin` before `/usr/bin`, so `git` invocations hit the wrapper. The wrapper parses argv and applies a strict baseline blocklist, lifted only by the active preset's named relaxations, then `exec`s `/usr/bin/git` for allowed commands. The active preset is chosen by `git.policy.preset` / `SANDBOX_GIT_PRESET` / `--git-preset` (default `daily`; unknown names fall back to `strict`).

A companion `git-ssh-wrapper` is installed next to it (`/usr/local/bin/ai-sandbox-ssh`, `bin/ai-sandbox-ssh`, `/run/ai-sandbox/bin/ai-sandbox-ssh`). It is the `core.sshCommand` set by the generated system git config: it refuses `git-receive-pack` and passes `git-upload-pack` / `git-upload-archive` through to the real `ssh`.

The wrapper does **not** strip user-supplied `-c` flags or `GIT_CONFIG_*` env vars. The defense is that push is blocked at the subcommand level, and `~/.gitconfig` is read-only.

**Bypass via `/usr/bin/git` directly is a known limitation.** See `docs/tradeoffs.md`.

### Blocked operations

The policy is a strict baseline plus a preset's named relaxations. Repeatable CLI flags `--git-allow` / `--git-block` append one-off rules to the generated policy file alongside the env/config lists.

**Strict baseline (always applied, in every preset):**
- **Fully blocked subcommands:** `push`, `reset`, `filter-branch`, `filter-repo`, `config`, `commit-tree`, `update-ref`, `replace`, `fast-import`, `prune`, `symbolic-ref`
- **Conditionally blocked:** `reflog expire|delete`, `notes remove|prune`, `worktree prune`, `worktree remove -f|--force` (safe `remove` allowed: git itself refuses to remove a worktree with untracked or modified files unless forced)
- **Always-blocked flags:** `checkout -B`, `switch -C|--force-create`, `branch -f|--force` (force-move/reset), `gc --prune`

**Preset-gated relaxations:**
- `daily`: `commit --amend|--reset-author`, `checkout -f|--force|-- <pathspec>`, `switch --discard-changes|--discard`, `restore --worktree|-W`
- `relaxed` (daily plus): `branch -D|--delete --force`, `tag -f|--force`, `stash drop|clear`, `clean`, `rm` (without `--cached`), `rebase` (all forms, including `--continue`/`--abort`)

`worktree prune` stays blocked even though it only deletes admin metadata: the sandbox does not mount other host worktrees' directories, so from inside the sandbox prune would consider them stale and delete their admin entries under `.git/worktrees`, breaking them on the host.

### Defense in depth

Two independent layers block `git push`:

1. The generated system git config (Docker entrypoint `git config --system`; bwrap and Seatbelt write the same keys via `git_push_block_gitconfig`): `core.sshCommand` points at `git-ssh-wrapper`, which rejects `git-receive-pack`, and `url.<base>.pushInsteadOf` rewrites GitHub push URLs (HTTPS, scp-style, and `ssh://`) to `https://prohibited.invalid/`. The rewrites are **push-only**; `insteadOf` must not be used, because it would also rewrite fetch/clone URLs and block reads.
2. The wrapper blocks `git push` at the subcommand level (and `remote set-url --push`, since an explicit pushurl is exempt from `pushInsteadOf`).

Either failing leaves the other working.
