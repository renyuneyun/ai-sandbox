# Configuration

`ai-sandbox` reads optional YAML config files instead of requiring env vars for every knob. This page is the full reference. For project overview, installation, and features, see [README.md](../README.md).

## Config file locations

Two files are read, in priority order:

| File | Purpose |
|---|---|
| `$WORKSPACE_DIR/.ai-sandbox.yaml` | Per-project override |
| `${XDG_CONFIG_HOME:-~/.config}/ai-sandbox/config.yaml` | User defaults |

Both files are optional. Precedence per knob: CLI override (where available) > env var > workspace config > user config > built-in default. Repeatable list flags (`--git-allow`, `--git-block`, `--deny`) append to the env/config list; `--mount` appends to `mounts.extra`.

A commented template is installed at `<prefix>/share/ai-sandbox/config.example.yaml` (e.g. `/usr/local/share/ai-sandbox/config.example.yaml`). Copy it to get started:

```sh
mkdir -p ~/.config/ai-sandbox
cp /usr/local/share/ai-sandbox/config.example.yaml ~/.config/ai-sandbox/config.yaml
```

Edit the copy, uncommenting the lines you want to change. All fields are commented out by default, so the copied file has no effect until you edit it.

Requires `yq` on the host. Either implementation works:
- **mikefarah's Go `yq`** - `go-yq` on Arch, `brew install yq` on macOS, or [download the binary](https://github.com/mikefarah/yq/releases)
- **kislyuk's Python `yq`** - `yq` on Arch, `pip install yq`

If `yq` is not installed, config files are ignored and env vars / defaults are used instead. A warning is printed to stderr when a config file exists but `yq` is missing. Malformed YAML files are also skipped with a warning.

## Schema

All fields optional:

```yaml
tool: codex                       # claude, codex or opencode; default: claude
runtime: auto                     # auto | docker | bwrap | seatbelt; default: auto

bwrap:
  passthrough: []                 # list HOST[:rw], default: empty - added to the built-in toolchain allowlist
  deny: []                        # list HOST, default: empty - added to the built-in secret deny list (read_home only)
  read_home: false                # bool, default: false - make the entire real home readable (writes stay in a per-session layer)

seatbelt:
  deny: []                        # list HOST, default: empty - added to the built-in secret deny list (macOS)

claude:
  version: "2.1.152"            # string,  default: host's claude version
  config_passthrough: true      # bool,    default: true
  config_dir: ~/.claude         # string,  default: ~/.claude
  config_file: ~/.claude.json   # string,  default: ~/.claude.json

codex:
  version: "1.2.3"              # string,  default: host's codex version
  config_passthrough: true      # bool,    default: true
  config_dir: ~/.codex          # string,  default: ~/.codex

opencode:
  version: "2.0.18"             # string,  default: installed host OpenCode version or v1; 1.x/empty -> opencode-ai, 2.x -> @opencode/cli
  config_passthrough: true      # bool,    default: true
  data_passthrough: true        # bool,    default: true
  cache_passthrough: true       # bool,    default: true
  state_passthrough: true       # bool,    default: true - bwrap/docker only; Seatbelt always shares
  config_dir: ~/.config/opencode        # string, default: ~/.config/opencode
  data_dir: ~/.local/share/opencode     # string, default: ~/.local/share/opencode
  cache_dir: ~/.cache/opencode          # string, default: ~/.cache/opencode
  state_dir: ~/.local/state/opencode    # string, default: ${XDG_STATE_HOME:-~/.local/state}/opencode

openchamber:
  bin: openchamber              # string,  default: openchamber (resolved on PATH)
  mode: auto                    # auto|cli|app, default: auto - auto prefers the CLI and falls back to the macOS desktop app
  app: /Applications/OpenChamber.app/Contents/MacOS/OpenChamber  # string, default: the installed app's executable
  ui_port: 3000                 # integer, default: unset - 3000 or a free port; an explicit occupied value is an error
  ui_host: all                  # all|lo|ADDRESS, default: all (0.0.0.0)
  data_dir: ~/.config/openchamber  # string, default: OpenChamber's own default (~/.config/openchamber)

proxy:
  env_passthrough: true         # bool,    default: true

mounts:
  enabled: true                 # bool,    default: true - master switch for all extra/auto mounts
  extra:                        # list of specs or maps, default: empty
    - "~/.config/cc-switch"     # HOST[:SANDBOX_PATH[:MODE]]
    - "~/.cache/npm:/home/user/.cache/npm:rw"
    - path: ~/workspaces/ac/Misc  # map form: path is required
      sandbox_path: ~/workspaces/ac/Misc  # string, default: path (same location)
      mode: rw                  # ro|rw,  default: ro
      symlinks: 2               # int|bool, default: inherit the workspace scan depth
      symlinks_mode: rw         # ro|rw, default: inherit mounts.auto.symlinks.mode (targets of this scan)
  language_caches:              # curated language/package-manager caches
    enabled: true               # bool,    default: true
    mode: rw                    # ro|rw,   default: rw - rw lets installs update the host cache
  android:                      # Android SDK/NDK + tooling dirs and the emulator console token
    enabled: true               # bool,    default: true - only existing dirs are mounted
    mode: rw                    # ro|rw,   default: rw - rw lets sdkmanager/Gradle install components
  xdg_cache:                    # whole XDG cache root (~/.cache), separate switch
    enabled: false              # bool,    default: false
    mode: rw                    # ro|rw,   default: rw
  auto:
    git_worktree: true          # bool,    default: true - mount a linked worktree/submodule git-dir + common git dir
    symlinks: true              # bool|int|map, default: config on + workspace depth 3 + target mode ro - see "Automatic mount detection"

browser:
  enabled: true                 # bool,    default: false - drive a visible host browser
  mcp_url: http://localhost:8931/mcp  # string, default: http://localhost:8931/mcp

progress:
  enabled: true                 # bool,    default: true - startup progress line + tool package warm-up

sandbox:
  uid: 1000          # integer, default: $(id -u)
  gid: 1000          # integer, default: $(id -g)
  username: ryey     # string,  default: $(id -un)
  home: /home/ryey   # string,  default: /home/$username
  cleanup: true      # bool,    default: true

git:
  identity:
    name: claude-bot     # string,  default: "" (not set - inherit)
    email: bot@example.com  # string,  default: "" (not set)
  host_config_passthrough: true  # bool, default: true
  allow_local_operations: false  # bool, default: false
  policy:
    preset: daily       # strict | daily | relaxed, default: daily
    allow:              # list of regex (ERE), default: empty
      - "^reset"
      - "^commit --amend"
    block:              # list of regex (ERE), default: empty
      - "^stash pop"
```

Example `~/.config/ai-sandbox/config.yaml`:

```yaml
sandbox:
  username: claude-bot
  home: /home/claude-bot
```

## One-off CLI overrides

Most settings can be changed for a single invocation without editing config files. Value-taking flags also accept the `--flag=value` form; repeatable list flags append to the env/config list.

| Flag | Overrides |
|---|---|
| `--git-allow <ERE>`, `--git-block <ERE>` | Append to `git.policy.allow` / `git.policy.block` (repeatable) |
| `--git-identity-name <NAME>`, `--git-identity-email <EMAIL>` | `git.identity.name` / `git.identity.email` |
| `--no-git-host-config` | `git.host_config_passthrough: false` |
| `--browser`, `--no-browser` | `browser.enabled` |
| `--browser-url <URL>` | `browser.mcp_url` |
| `--deny <PATH>` | Append to both `bwrap.deny` and `seatbelt.deny` (repeatable) |
| `--no-mounts` | `mounts.enabled: false` |
| `--no-language-caches` | `mounts.language_caches.enabled: false` |
| `--no-android` | `mounts.android.enabled: false` |
| `--xdg-cache`, `--no-xdg-cache` | `mounts.xdg_cache.enabled` |
| `--no-git-worktree` | `mounts.auto.git_worktree: false` |
| `--no-auto-symlinks` | Disable both `mounts.auto.symlinks` scans |
| `--no-claude-config` | `claude.config_passthrough: false` |
| `--no-codex-config` | `codex.config_passthrough: false` |
| `--no-opencode-config`, `--no-opencode-data`, `--no-opencode-cache`, `--no-opencode-state` | Disable the corresponding OpenCode passthrough |
| `--openchamber-bin <PATH>`, `--openchamber-app <PATH>`, `--openchamber-data-dir <DIR>` | `openchamber.bin` / `openchamber.app` / `openchamber.data_dir` (`oc-sandbox openchamber` only) |

Single-direction boolean flags still have their opposite available through the env var or config file. The pre-existing `--tool`, `--allow-local-git`, `--git-preset`, `--runtime`, `--read-home`, `--mount`, and `--auto-symlinks-mode` flags are described in their sections below.

## Runtime

`runtime` selects the sandbox backend. `auto` (default) detects the platform and probes the candidates in order:

| Platform | Auto priority |
|---|---|
| macOS | `seatbelt` |
| Linux | `bwrap`, then `docker` |
| Other Unix | `docker` |

`docker` runs the agent in the image container; `bwrap` runs the host's own toolchain inside an unprivileged bubblewrap user-namespace sandbox; `seatbelt` runs the host's own toolchain under a generated macOS Seatbelt profile. It applies to interactive runs and to `serve`/`openchamber`.

Precedence: `--runtime` > `SANDBOX_RUNTIME` > workspace `runtime` > user `runtime` > `auto`.

An explicit value is validated against the platform and probed before use: `bwrap` on macOS or `seatbelt` on Linux fails with a pointer to the native backend, and an unavailable `bwrap`/`seatbelt` fails with its remediation. Explicit `docker` is not pre-probed; its own invocation reports failures (so config errors such as a missing server password are still rejected before any Docker call). Under `auto`, each skipped candidate emits one warning naming the reason; if none works the launcher exits with every candidate listed and never runs unsandboxed. Selecting `seatbelt` under `auto` is silent; selecting a fallback is always announced. `serve stop` and `serve attach` skip selection (they never start a sandbox; attach uses the recorded backend).

An unknown value fails before anything runs and lists `auto docker bwrap seatbelt`, marking the platform-only backends (`bwrap (linux-only)`, `seatbelt (macos-only)`).

```sh
asb --runtime bwrap
asb --runtime seatbelt
asb --runtime docker
```

Docker remains selectable on macOS but requires Docker Desktop. Host networking there is an opt-in Docker Desktop 4.34+ feature, cannot bind the host's own IP addresses, and the systemd browser service does not exist; the launcher prints a caveat when `--runtime docker` is used on macOS.

`bwrap` knobs:

| YAML key | Env var | Default | Meaning |
|---|---|---|---|
| `bwrap.passthrough` | `SANDBOX_BWRAP_PASSTHROUGH` (newline list) | empty | Extra host paths to expose, read-only unless suffixed `:rw`. Added to the built-in system + per-user toolchain allowlist. |
| `bwrap.deny` | `SANDBOX_BWRAP_DENY` (newline list) | empty | Extra host paths to shadow with an empty view. Added to the built-in secret list; only meaningful with `read_home`. CLI: repeatable `--deny PATH` (applied to both backend deny lists). |
| `bwrap.read_home` | `SANDBOX_BWRAP_READ_HOME` | `false` | Whether the entire real home is readable. CLI: `--read-home`. Writes go to a per-session overlay under the workspace state dir; they are discarded at exit, and a layer that captured writes is kept for inspection (an empty one is removed). |

Under `bwrap`, `$HOME` is a persistent per-workspace layer under `${XDG_STATE_HOME:-~/.local/state}/ai-sandbox/runtime/bwrap/<hash>/home`; writes there never touch the real home, except the OpenCode state directory while `opencode.state_passthrough` is on (that mount is deliberately shared with the host). With `read_home: true` the real home becomes the read-only lower layer of a separate, per-session writable overlay (overlayfs allows only one live mount per upperdir), so the whole home is readable, writes still never reach it (apart from those explicit host mounts), and read-home sessions for the same workspace can run concurrently. The session layer lives under the workspace state dir (`${XDG_STATE_HOME:-~/.local/state}/ai-sandbox/runtime/bwrap/<hash>/sessions/`), and its writes are discarded when the session ends (the per-workspace layer is only used without `read_home`). A layer that captured writes is kept after exit with its path reported so it can be inspected; a zero-write layer is removed at exit. Because it sits inside the real-home lower tree, the sandbox can see the raw layer at that path; do not modify or remove it from inside a session. `ai-sandbox overlays rm` removes explicitly named stale layers and `ai-sandbox overlays prune` removes stale zero-write layers (add `--older-than <n>[mhd]` for layers with content). The `sandbox.uid/gid/username/home` identity knobs and version pins do not apply to `bwrap` (the host user and host CLI are used). Generated files that the Docker backend puts at `/usr/local/bin/git`, `/etc/gitconfig`, and `/etc/ai-sandbox/*` are instead placed under the writable `/run/ai-sandbox` inside the namespace (with `PATH`, `GIT_CONFIG_SYSTEM`, and `GIT_POLICY_FILE` pointing at them). `serve` and `openchamber` support both backends; under `bwrap` the detached server runs the host OpenCode (version pins ignored) and is stopped by a process-group signal (see the "Serve and OpenChamber" section in `docs/architecture.md`).

`seatbelt` knobs:

| YAML key | Env var | Default | Meaning |
|---|---|---|---|
| `seatbelt.deny` | `SANDBOX_SEATBELT_DENY` (newline list) | empty | Extra host paths to deny (read and write). Added to the built-in secret list; `~` is expanded and paths are canonicalized. Missing paths are skipped. CLI: repeatable `--deny PATH`. macOS only. |

Under `seatbelt`, the host tool runs with the real home (`HOME` is not remapped) and the inherited host environment plus `IS_SANDBOX=1`, `GIT_CONFIG_SYSTEM`, `GIT_POLICY_FILE`, and `REAL_GIT`. Writes are limited to the workspace, `$TMPDIR`/`/private/tmp`, the selected tool's config/data/cache directories (granted even before they exist, so a fresh account's tool can create them), OpenCode's state directory (`opencode.state_dir`, default `${XDG_STATE_HOME:-~/.local/state}/opencode`, which holds its locks and prompt-input history), `:rw` extra/auto mounts, and auto-detected symlink targets opted into `mounts.auto.symlinks.mode: rw` (or per-mount `symlinks_mode: rw`); reads are open except the built-in secret list (`~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.config/gh`, `~/.netrc`, `~/.docker`) plus `seatbelt.deny`. Version pins do not apply (the host CLI is used), and `--read-home` has no effect. The launcher installs the git wrapper into a generated `bin/` on `PATH` and writes the push-blocking system gitconfig; credentials never enter argv. `/usr/bin/sandbox-exec` is pinned and the profile is passed with `-f`.

Known Seatbelt limitations:

- **Config passthrough is not a privacy boundary.** The host tool reads its real config automatically; `claude.config_passthrough: false` / `codex.config_passthrough` / `opencode.*_passthrough` do **not** hide those files because reads are open. Use Docker or bwrap when credential isolation matters.
- **`git.host_config_passthrough: false` is honored** through `GIT_CONFIG_GLOBAL=/dev/null`.
- **`sandbox.home` is not remapped** on macOS; `HOME` stays the real home.
- **No writable scratch home.** Global installs/caches (`~/.npm`, `~/.local`, ...) are read-only; use workspace-local installs, `--mount PATH:rw`, the default `mounts.language_caches`, or the opt-in `mounts.xdg_cache`.
- **Tool state and data are shared with the host.** With no private home layer, OpenCode's state directory and session database are the real host paths. See [faq.md](faq.md#running-multiple-sessions-at-once) for concurrent-session behavior and the `XDG_STATE_HOME` isolation workaround.
- **Temporary directories are writable wholesale** (`/tmp`, `$TMPDIR`).
- **`sandbox-exec` is a deprecated CLI** but remains functional; if it ever disappears, the launcher fails closed with guidance instead of running unsandboxed.

## Sandbox environment note

Every launch writes a short Markdown environment note plus a one-paragraph brief, and injects the brief through the selected agent's own instructions. The full note is read on demand, not loaded into every session. No project/global `AGENTS.md`, `CLAUDE.md`, global rules, or tool config is edited.

- The note path is `/etc/ai-sandbox/environment.md` (Docker), `/run/ai-sandbox/environment.md` (bwrap), or the generated real path (Seatbelt).
- The note contains the backend, workspace, writable/read-only paths, home/`--read-home` semantics, tool config/data/cache/state mounts, git policy, network, browser endpoint, denied secrets, and the rule to ask the human for extra mounts instead of escaping.
- The brief embeds that path, states the rule that writes outside the listed paths fail or are discarded, and points at the note for the full details.
- Tool injection is additive:
  - Claude Code: `--append-system-prompt` (brief only).
  - Codex: `-c developer_instructions=...` (brief only; skipped with a warning if `~/.codex/config.toml` already defines `developer_instructions`).
  - OpenCode: an inline `instructions` entry via `OPENCODE_CONFIG_CONTENT` pointing at a generated brief file, not the full note; config sources are merged and instruction lists are unioned. On Seatbelt, an existing host `OPENCODE_CONFIG_CONTENT` is preserved and the brief is not injected (warning only).
- Interactive note/brief files are removed at exit; a `serve` note/brief live in the server state dir until `serve stop`. `serve attach` reuses the running server's instructions.

This is automatic and has no configuration knob.

## User identity

By default the launcher mirrors your host identity into the container so that files created inside are owned by you outside:

| Variable | Default | Description |
|---|---|---|
| `SANDBOX_UID` | `$(id -u)` | UID used inside the container |
| `SANDBOX_GID` | `$(id -g)` | GID used inside the container |
| `SANDBOX_USERNAME` | `$(id -un)` | Username created inside the container |
| `SANDBOX_HOME` | `/home/$SANDBOX_USERNAME` | Home directory path inside the container |

Override any of them before invoking the script:

```sh
SANDBOX_UID=4444 SANDBOX_GID=4444 SANDBOX_USERNAME=ryey ai-sandbox
```

When `SANDBOX_UID=0`, the container runs as root and the user-creation step is skipped.

## Host time and locale

The launcher mounts the host's `/etc/localtime` and `/etc/timezone` read-only when they exist, so the container uses the host's system timezone and its timezone name. If the host sets `TZ`, the launcher forwards that value as well; `TZ` takes precedence over `/etc/localtime` for programs that honor it. It also forwards non-empty `LANG`, `LANGUAGE`, and standard `LC_*` locale variables. These settings apply to package warm-up, interactive agents, and the OpenCode server. No YAML setting is needed. A locale name still needs to be available in the container image for programs that depend on installed locale definitions.

## Git identity

Two knobs control git identity inside the sandbox:

| Knob | Default | Description |
|---|---|---|
| `git.identity.name` | `""` (unset) | Overrides `user.name` via `GIT_AUTHOR_NAME` / `GIT_COMMITTER_NAME` env vars |
| `git.identity.email` | `""` (unset) | Overrides `user.email` via `GIT_AUTHOR_EMAIL` / `GIT_COMMITTER_EMAIL` env vars |
| `git.host_config_passthrough` | `true` | When `false`, host `~/.gitconfig` and `~/.config/git/` are not mounted |

Env var overrides: `SANDBOX_GIT_IDENTITY_NAME`, `SANDBOX_GIT_IDENTITY_EMAIL`, `SANDBOX_GIT_HOST_CONFIG_PASSTHROUGH`. CLI overrides: `--git-identity-name NAME`, `--git-identity-email EMAIL`, and `--no-git-host-config` (sets host passthrough false for this run). Same precedence as identity knobs: CLI > env > workspace config > user config > default.

**How identity is applied:** when `git.identity.name` is set, the launcher passes `-e GIT_AUTHOR_NAME=...` and `-e GIT_COMMITTER_NAME=...` to `docker compose run` (same for email). Git's env-var precedence is above any config file, so the override takes effect regardless of whether host `~/.gitconfig` is mounted.

**Combinations:**

| `identity` | `host_config_passthrough` | Behavior |
|---|---|---|
| unset | `true` (default) | Host git identity inherited via `~/.gitconfig` (current behavior). |
| unset | `false` | No git identity in sandbox. `git commit` fails with "Please tell me who you are". |
| set | `true` (default) | Host config mounted, commit authorship overridden by env vars. |
| set | `false` | Clean slate: only sandbox identity applies. |

**Caveat:** `git config user.name` (the command) only reads config files - it ignores the env vars. So when passthrough is on and identity is overridden, `git config user.name` still prints the host's value. Commits are still authored correctly. `git var GIT_AUTHOR_IDENT` is the one git command that does respect the env vars.

## Tool versions

Pin a specific Claude Code version via config instead of the `CLAUDE_VERSION` env var:

```yaml
claude:
  version: "2.1.152"
```

Same precedence as other knobs: env var > workspace config > user config > host's installed version.

You can also bundle a version directly into a `--tool` spec, e.g. `ai-sandbox --tool codex@1.2.3` or `ai-sandbox --tool opencode@v1.29.11`. A bundled `@version` is the highest-precedence pin and wins over the version env vars, config, and host-version fallback; the leading `v` is optional. This also applies to the `SANDBOX_TOOL` env or `tool` config value.

Codex mirrors this with `codex.version` and `CODEX_VERSION`:

```yaml
codex:
  version: "1.2.3"
```

OpenCode pins its version with `opencode.version` and `OPENCODE_VERSION`:

```yaml
opencode:
  version: "2.0.18"
```

OpenCode v1 and v2 are separate npm packages, so the resolved version selects the package: `1.x` (and no detected or pinned version) runs `opencode-ai`, while `2.x` (or another non-`1.x` value such as `latest`) runs `@opencode/cli`. The launcher mirrors an installed host OpenCode v1 or v2; if no host CLI is installed and no version is pinned, it defaults to v1. You can also pin v2 explicitly:

```yaml
opencode:
  version: "2"        # or a full version like "2.0.18"
```

### Tool auto-update

The launcher disables each tool's own updater so the resolved version (host mirror, version pin, or npm default) is what runs for the whole session:

- **Claude Code** gets `DISABLE_AUTOUPDATER=1`. The background update check is skipped; the version pinned or mirrored at launch stays in effect.
- **OpenCode** gets `OPENCODE_DISABLE_AUTOUPDATE=true` (honored by both v1 and v2), which also skips its update check.
- **Codex** 0.156+ gets `--no-daemon` and `-c check_for_update_on_startup=false`; 0.157+ is where the shared background daemon starts automatically. `--no-daemon` keeps that server from outliving the sandbox and prevents its separate self-updater from replacing the pinned CLI; `check_for_update_on_startup=false` skips the startup update prompt. It is omitted when you invoke the shared-server-only modes (`codex agents`, `codex queue`, or `--remote`), which reject it. Codex releases older than 0.156 do not have `--no-daemon`, so the launcher leaves their arguments unchanged rather than failing to start.

These are sandbox policies, not configurable knobs.

### OpenCode v2 concurrency

The launcher passes `--standalone` to v2, so each TUI starts a private server instead of connecting to the managed background service on a fixed loopback port. v1 keeps the managed service, so concurrent v1 TUIs join the same server. `oc-sandbox serve start|stop|attach` supports both v1 and v2: v2 runs `@opencode/cli serve` (web UI and API always on; `--headless` is accepted as a no-op), takes its password from `OPENCODE_PASSWORD` or `OPENCODE_SERVER_PASSWORD` (or `--server-password-file <FILE>`), is health-checked at `/api/info`, attaches a TUI with `opencode --server <url>`, and links browsers/apps via `opencode pair`.

The passthrough knobs apply to concurrent sessions too: config, data, cache, and state are shared host paths by default, so sessions started in one sandbox appear in another and the model preference and prompt-input history are common. `opencode.state_passthrough: false` restores bwrap's per-workspace home layer and Docker's `ai-agent-home` volume for state; Seatbelt always uses the real host state path. See [faq.md](faq.md#running-multiple-sessions-at-once) for concurrent-session behavior and the `XDG_STATE_HOME` per-instance workaround; [architecture.md](architecture.md#opencode-shared-state) covers the state layout and lock mechanics.

## Claude config passthrough

By default, the host's `~/.claude` directory and `~/.claude.json` are mounted into the container so Claude Code has credentials, skills, and settings. Disable this for a more isolated environment:

```yaml
claude:
  config_passthrough: false
```

When disabled, Claude Code runs without host credentials. Set `ANTHROPIC_API_KEY` in your environment to authenticate without `~/.claude`. This is useful for running Claude with a clean slate - no host skills, no host settings, no host session history.

You can also point at custom host paths instead of the defaults:

```yaml
claude:
  config_dir: /shared/claude-config        # default: ~/.claude
  config_file: /shared/claude-config.json  # default: ~/.claude.json
```

The container-side path is always `${SANDBOX_HOME}/.claude` and `${SANDBOX_HOME}/.claude.json` (that's where Claude Code expects them); only the host-side path changes. This lets you share a dedicated Claude config across projects or use a config that differs from your host user's default.

The matching environment overrides are `CLAUDE_CONFIG_PASSTHROUGH`, `CLAUDE_CONFIG_DIR`, and `CLAUDE_CONFIG_FILE`. For a one-off clean slate, pass `--no-claude-config`.

## Codex config passthrough

Codex similarly bind-mounts the host's `~/.codex` directory read/write at `${SANDBOX_HOME}/.codex`. Disable it independently with `codex.config_passthrough: false`, or choose a custom host path with `codex.config_dir`. The matching environment overrides are `CODEX_CONFIG_PASSTHROUGH` and `CODEX_CONFIG_DIR`; the one-off CLI flag is `--no-codex-config`.

## OpenCode config, data, cache, and state passthrough

OpenCode splits its state across four host directories. Each is mounted (and toggleable) independently:

- `~/.config/opencode` - `opencode.json`, agent definitions, themes. Mounted read/write at `${SANDBOX_HOME}/.config/opencode`; toggle with `opencode.config_passthrough` / `OPENCODE_CONFIG_PASSTHROUGH`; custom host path via `opencode.config_dir` / `OPENCODE_CONFIG_DIR`.
- `~/.local/share/opencode` - `auth.json` credentials plus session/storage data. Mounted read/write at `${SANDBOX_HOME}/.local/share/opencode`; toggle with `opencode.data_passthrough` / `OPENCODE_DATA_PASSTHROUGH`; custom host path via `opencode.data_dir` / `OPENCODE_DATA_DIR`.
- `~/.cache/opencode` - installed git plugins (e.g. the `superpowers` plugin npm-installed from a `git+https://...` spec) and other cache. Mounted read/write at `${SANDBOX_HOME}/.cache/opencode`; toggle with `opencode.cache_passthrough` / `OPENCODE_CACHE_PASSTHROUGH`; custom host path via `opencode.cache_dir` / `OPENCODE_CACHE_DIR`. Without this, a git plugin that falls back to `git clone` re-installs from scratch in each session (the sandbox home is ephemeral for fresh installs) instead of reusing the installed copy.
- `${XDG_STATE_HOME:-~/.local/state}/opencode` - per-user locks, prompt-input history, model preference, TUI tabs, and service metadata. Mounted read/write at `${SANDBOX_HOME}/.local/state/opencode`; toggle with `opencode.state_passthrough` / `OPENCODE_STATE_PASSTHROUGH`; custom host path via `opencode.state_dir` / `OPENCODE_STATE_DIR`. The mount is applied after bwrap's home layer, so it also wins under `--read-home`, and it replaces Docker's copy inside the `ai-agent-home` volume. With the toggle off, bwrap keeps state in its per-workspace home layer and Docker in the volume. Seatbelt has no mount: the host tool always uses the real state path (a custom `state_dir` is honored by pointing `XDG_STATE_HOME` at its parent), so the toggle has no effect there. See [faq.md](faq.md#running-multiple-sessions-at-once) for concurrent-session behavior.

On bwrap/docker, only host directories that already exist are mounted, like config/data/cache (Seatbelt grants its state path even when absent). Because the data directory contains session history, mounting it means sessions started in the sandbox appear on the host (and vice versa). Disable the passthroughs for a clean slate and authenticate with `ANTHROPIC_API_KEY` or `OPENAI_API_KEY`, which opencode reads from the environment. One-off CLI flags are `--no-opencode-config`, `--no-opencode-data`, `--no-opencode-cache`, and `--no-opencode-state`.

## OpenChamber UI

`oc-sandbox openchamber start|stop` starts the sandboxed OpenCode server (exactly as `serve start` does) together with the host-side OpenChamber web UI attached to it; `stop` stops both. The agent runs in the sandbox; only the UI runs on the host.

```sh
# Optional: set your own passwords (otherwise an insecure default is printed).
# Either export them, or pass files - the password is never a CLI value.
export OPENCODE_PASSWORD=...          # the sandboxed server password (v2)
export OPENCHAMBER_UI_PASSWORD=...    # the OpenChamber UI password
oc-sandbox openchamber start --tool opencode@2.0.18 ~/project
oc-sandbox openchamber start --server-password-file ~/.secrets/opencode \
    --ui-password-file ~/.secrets/openchamber ~/project
oc-sandbox openchamber stop --tool opencode@2.0.18 ~/project
```

- `openchamber.bin` / `SANDBOX_OPENCHAMBER_BIN` (default: `openchamber`; also `--openchamber-bin <PATH>`) - the UI binary, resolved on `PATH` (an absolute path is accepted).
- `openchamber.mode` / `SANDBOX_OPENCHAMBER_MODE` (default: `auto`; also `--openchamber-mode <auto|cli|app>`) - which UI to run. `cli` uses the `openchamber` binary. `app` uses the macOS desktop app (`/Applications/OpenChamber.app/Contents/MacOS/OpenChamber`, overridable with `openchamber.app` / `SANDBOX_OPENCHAMBER_APP` or `--openchamber-app <PATH>`). `auto` uses the CLI when it is installed and falls back to the app on macOS, printing a warning that names the switch. `app` is refused on other platforms, and `cli` fails if the binary is missing.
- In app mode the desktop app picks the UI port and bind itself, so `--ui-port` / `--ui-host` and `openchamber.ui_port` / `openchamber.ui_host` do not apply there; the launcher reports the URL it reads back from `~/Library/Logs/OpenChamber/main.log`. Both modes launch the UI attached to the sandboxed server (`OPENCODE_HOST` + `OPENCODE_SKIP_START`), so the agent stays sandboxed either way.
- `openchamber.ui_port` / `SANDBOX_OPENCHAMBER_UI_PORT` (default: unset) - the UI port; also `--ui-port`. Unset, OpenChamber uses 3000 or the next free port and the launcher reports the actual port. Set explicitly, an occupied port is an error.
- `openchamber.ui_host` / `SANDBOX_OPENCHAMBER_UI_HOST` (default: `all`, i.e. `0.0.0.0`) - the UI bind address; also `--ui-host <all|lo|ADDRESS>`. The UI uses the password below; `--ui-host lo` keeps it loopback-only.
- `openchamber.data_dir` / `SANDBOX_OPENCHAMBER_DATA_DIR` (default: OpenChamber's own default, `~/.config/openchamber`; also `--openchamber-data-dir <DIR>`) - the UI's data directory. Sharing the default means the sandboxed UI shares projects, model settings (including TypeSafe/classification and protection settings), and the session list with any other OpenChamber instance on the host; a separate directory gives per-instance isolation at the cost of re-configuring each.
- **Passwords** - the server password is `OPENCODE_PASSWORD` (v2 reads it first and falls back to `OPENCODE_SERVER_PASSWORD`, which is what v1 reads) or a file given with `--server-password-file <FILE>`, and the UI password is `OPENCHAMBER_UI_PASSWORD` (OpenChamber's own env var) or `--ui-password-file <FILE>`; there is no config key, and neither value is accepted directly on the command line. When unset, `oc-sandbox openchamber start` falls back to an insecure default (`opencode` for the server, `openchamber` for the UI), **prints it, and warns** - enough to try it out, but set your own for anything exposed. (`oc-sandbox serve start` still requires a server password.) When `start` reuses a server that is already running, the UI is given the password that server was started with (its recorded state, or the container environment), so a different value in the current shell cannot lock the UI out.
- The sandboxed server's bind uses `--port` / `--hostname` (and `serve`'s config), not the openchamber knobs.
- `--keep-server` (openchamber stop only) stops the UI but leaves the sandboxed server running.

OpenChamber requires OpenCode 2.0.20+, so use a v2 tool (`--tool opencode@2.x`). `stop` records and targets only the instance the launcher started - by port in CLI mode, by process group in app mode - so it never touches another OpenChamber sharing the data directory.

## Proxy environment passthrough

By default, the launcher forwards non-empty standard proxy variables from the host into the sandbox:

- `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, and `NO_PROXY`
- `http_proxy`, `https_proxy`, `all_proxy`, and `no_proxy`

Uppercase and lowercase names are handled independently and values are preserved unchanged. This applies to both tool profiles and to the `npx` process that starts them. For example:

```sh
HTTP_PROXY=http://127.0.0.1:7890 \
HTTPS_PROXY=http://127.0.0.1:7890 \
ai-sandbox --tool codex
```

The container uses host networking, so a proxy listening on the host at `127.0.0.1` is reachable. Host networking alone does not copy proxy settings or force clients through that proxy; the environment-variable passthrough configures proxy-aware clients to use it.

Disable passthrough in YAML when proxy URLs contain credentials or when a workspace should not inherit the host proxy:

```yaml
proxy:
  env_passthrough: false
```

The environment override is `SANDBOX_PROXY_ENV_PASSTHROUGH=false`. It follows the normal precedence: environment override > workspace config > user config > default. Proxy URLs are intentionally not accepted in YAML; keep them in the host environment.

## Additional mount passthrough

Beyond the well-known tool config directories (`~/.claude`, `~/.codex`, `~/.config/opencode`, `~/.local/share/opencode`, `~/.cache/opencode`), you can mount arbitrary host paths into the sandbox. This is useful for helper tools that keep their own state elsewhere and that the agent must see within its home — for example **CC Switch**, which stores its settings and switched profiles in its own directory (`~/.config/cc-switch`), profile picked by a symlinked `~/.claude.json`:

```yaml
mounts:
  extra:
    - "~/.config/cc-switch"
```

Each entry is either a shorthand spec `HOST[:SANDBOX_PATH[:MODE]]` or a map:

- **`HOST`** / **`path`** *(required)* — the host path to mount. A leading `~` / `~/` expands to the host `$HOME`.
- **`SANDBOX_PATH`** / **`sandbox_path`** *(optional)* — where the path appears inside the sandbox. Defaults to the expanded `HOST` path. Because the sandbox home mirrors the host home by default, omitting it mounts CC Switch's dir at the same logical place inside the container. Set it explicitly to mount elsewhere.
- **`MODE`** / **`mode`** *(optional)* — `ro` or `rw`. Defaults to `ro` (read-only safety default); use `rw` to let the agent write through the mount.
- **`symlinks`** *(map form, optional)* — how many directory levels below this host path the auto-detected symlink scan descends (`find -maxdepth <n>`). Defaults to the workspace scan depth (`mounts.auto.symlinks.workspace`, normally `3`); `0` or `false` disables the scan for this mount, and `true` means inherit. An explicit value still applies when the global workspace depth is `0`. See "Automatic mount detection" below.
- **`symlinks_mode`** *(map form, optional)* — `ro` or `rw` target mode for symlinks discovered by this host path's scan. Defaults to the global `mounts.auto.symlinks.mode` (itself `ro` by default). This applies to the discovered targets, not to the extra mount itself (`mode`).

```yaml
mounts:
  extra:
    - path: ~/workspaces/ac/Misc
      mode: rw
      symlinks: 2            # override the global depth for this mount only
      symlinks_mode: rw      # discovered targets are writable
```

The map form is serialized to the shorthand plus `,symlinks=N` and `,symlinks_mode=ro|rw` pseudo-flags, so the same suffixes work in the environment override and on the CLI:

```sh
SANDBOX_EXTRA_MOUNTS='~/workspaces/ac/Misc:rw,symlinks=2,symlinks_mode=rw' ai-sandbox
ai-sandbox --mount ~/workspaces/ac/Misc:rw,symlinks=2,symlinks_mode=rw ~/my-project
```

The environment override is `SANDBOX_EXTRA_MOUNTS` (newline-separated specs, same format), following the normal precedence. Example from the shell:

```sh
SANDBOX_EXTRA_MOUNTS=$'~/.config/cc-switch\n~/.cache/npm:/home/user/.cache/npm:rw' ai-sandbox
```

`mounts.enabled: false` (or `SANDBOX_EXTRA_MOUNTS_ENABLED=false`, or CLI `--no-mounts`) is the master switch: it ignores **all** extra and auto mounts.

The CLI equivalent is a repeatable `--mount SPEC` flag with the same grammar, handy for a one-off directory without editing config:

```sh
ai-sandbox --mount ~/.config/cc-switch --mount ~/.cache/npm:rw ~/my-project
```

`--mount` specs are appended after the config/env list, so a CLI spec wins on same-path overlap, and they honor the same `mounts.enabled` / `--no-mounts` master switch: when mounts are disabled a `--mount` is ignored with a warning rather than silently dropped.

**Notes:**
- Extra mounts are read-only by default. This differs from the tool-config passthroughs (`.claude`, `.codex`, ...), which mount read/write by default — those are trusted, well-known paths, whereas extra mounts are arbitrary and opt-in.
- The host path must already exist; Docker does not create empty stub dirs for bind mounts passed via `-v` to `docker compose run`, so a missing host path makes the invocation fail loudly rather than silently creating a host directory.
- Extra mount specs are appended very late in the `docker compose run` argument list, so they are mounted in addition to, and cannot accidentally replace, the tool/git/browser mounts.

## Cache passthrough

Two independent switches share host caches with the sandbox. They serve different purposes: the curated language catalog reuses package-manager downloads, while the XDG root shares every tool's cache and is therefore broader.

### Language caches (`mounts.language_caches`)

Package managers and language toolchains keep large download caches (npm tarballs, pip wheels, Cargo crates, Go modules, Gradle/Maven artifacts, browser binaries, ...). Sharing them lets a sandbox reuse the host's downloads instead of re-fetching everything.

```yaml
mounts:
  language_caches:
    enabled: true       # default: true
    mode: rw            # ro|rw, default: rw
```

- **`enabled`** *(default `true`)* — mount the curated catalog. Set it to `false` to keep these caches separate from the host. Environment override: `SANDBOX_LANGUAGE_CACHES_ENABLED`; CLI `--no-language-caches`.
- **`mode`** *(default `rw`)* — `rw` lets installs in the sandbox populate and update the host cache; `ro` reuses existing entries without allowing writes (some package managers fail or fall back to re-downloading when their cache is read-only). Environment override: `SANDBOX_LANGUAGE_CACHES_MODE`; an invalid value warns and falls back to `ro`.

Only host directories that **already exist** are mounted; the launcher never creates them (a missing tool has nothing to share, and a bind mount of a missing path would make Docker create a root-owned stub). A host-side directory is mounted at the matching location in the sandbox home on Docker (for example host `~/.npm` → `${SANDBOX_HOME}/.npm`), and at its real host path under bwrap/Seatbelt, which use the host's own toolchain.

The catalog covers **npm** (`~/.npm`), **Yarn** (`.cache/yarn`, `~/Library/Caches/Yarn`, `~/.yarn/berry/cache`), **pnpm** (`~/.local/share/pnpm/store`, `~/Library/pnpm/store`), **pip**, **uv**, **Poetry**, **Cargo** (`.cargo/registry` and `.cargo/git`), **Go** (module cache `~/go/pkg/mod` and build cache), **Gradle**, **Maven**, **Composer**, **Bundler**, **pre-commit**, **Deno**, **Bun**, **Playwright** browsers, **node-gyp**, **NuGet**, and **Cypress**, at their standard Linux or macOS locations. Docker always uses the Linux layout because its image is Linux; bwrap uses Linux and Seatbelt the macOS layout (`~/Library/Caches`, `~/Library/pnpm/store`). uv is the exception: it is XDG-style on macOS too, so its cache is `${XDG_CACHE_HOME:-~/.cache}/uv` on every backend. Caches relocated with an environment variable or non-standard tool are not discovered automatically; add them with `mounts.extra` (for example `~/.cache/npm:/home/user/.cache/npm:rw`).

This catalog is **not** the whole cache directory: arbitrary caches elsewhere under `~/.cache` are only shared when the XDG switch below is enabled.

### Android tooling (`mounts.android`)

Android builds need more than a package cache: Gradle/AGP expects a real SDK tree, and AVDs, the debug keystore, Gradle distributions, and the Kotlin/Native compiler live in separate home directories. `mounts.android` shares those automatically.

```yaml
mounts:
  android:
    enabled: true       # default: true
    mode: rw            # ro|rw, default: rw
```

- **`enabled`** *(default `true`)* — enable Android auto-detection. Hosts without Android tooling see no change because only existing directories are mounted. Environment override: `SANDBOX_ANDROID_ENABLED`; CLI `--no-android`.
- **`mode`** *(default `rw`)* — `rw` lets `sdkmanager`/Gradle install missing SDK/NDK components from inside the sandbox and update the shared tooling dirs; `ro` reuses the host's existing installation without allowing writes. Environment override: `SANDBOX_ANDROID_MODE`; an invalid value warns and falls back to `ro`.

The launcher finds the SDK in this order: `ANDROID_HOME`, `ANDROID_SDK_ROOT`, the Android Studio default (`~/Android/Sdk`, or `~/Library/Android/sdk` on macOS), then the common Linux package locations `/opt/android-sdk` and `/usr/lib/android-sdk`. An explicitly set `ANDROID_HOME`/`ANDROID_SDK_ROOT` is authoritative: if it names a missing directory, the launcher does not silently substitute another SDK. The NDK is taken from `ANDROID_NDK_HOME`, `ANDROID_NDK_ROOT`, or `/opt/android-ndk`; an NDK inside the SDK needs no separate mount.

The SDK and NDK are mounted at their **host paths** (not under `${SANDBOX_HOME}`) because `local.properties` and `ANDROID_HOME` already contain those absolute paths, and the launcher exports `ANDROID_HOME`/`ANDROID_SDK_ROOT` plus `ANDROID_NDK_HOME`/`ANDROID_NDK_ROOT` into the sandbox. The tooling dirs are mounted at their conventional sandbox-home locations on Docker/bwrap:

- `~/.android` — AVD metadata, `debug.keystore`, adb keys, and SDK-manager state.
- `~/.gradle` — the whole Gradle user home: wrapper distributions, artifact caches, native libraries, daemon and worker state, auto-provisioned toolchain JDKs, notifications, and temp files. The Android mount is applied before the language catalog, so when `mounts.language_caches` is enabled its nested `~/.gradle/caches` mount keeps its own mode. If the catalog is disabled, the caches still come along with the Gradle home.
- `~/.konan` — Kotlin/Native compiler and dependency cache.
- `~/.emulator_console_auth_token` — the emulator console auth token, as a single file.

The console token is the one dotfile that is not a directory. The emulator reads it from `$HOME/.emulator_console_auth_token` (`System::getHomeDirectory()` in the emulator's `console_auth.cpp`), and `adb emu …` builds its `auth <token>` command from the same location (`adb_get_homedir_path()` in adb's `client/console.cpp`). Both resolve the `HOME` environment variable. Inside Docker and the default bwrap home layer `$HOME` is a different directory, so without the passthrough a sandboxed `adb emu kill` / `adb emu geo fix` sends **no** auth command and the host emulator rejects the connection with `KO: missing authentication token`. The launcher therefore mounts the token file at `${SANDBOX_HOME}/.emulator_console_auth_token` (its sandbox-home path on Docker, the real host home under bwrap) so both sides share one token. Only the file is shared, never the whole host home. The file is mounted when it exists; a host that has never started the emulator has no token to share and gets no mount (the emulator creates it on its first console connection, 96 random bits base64-encoded, mode `0600`, and `mode: rw` lets it do so from inside the sandbox). A path that exists but is not a regular file is reported and left unmounted: Docker would turn a missing bind source into a root-owned directory stub at that path, and an emulator that cannot read its token disables the console entirely. If that happens, remove the stub and let the emulator recreate the file.

Seatbelt has no mounts; it grants writes at the real host paths instead. When Android tooling is detected (an SDK/NDK or one of the tooling dirs) and `mode: rw`, it grants the whole `~/.gradle` user home, `~/Library/Caches/TemporaryItems` for the emulator's staging files, and the `~/.emulator_console_auth_token` file itself. A plain macOS host and `mode: ro` get none of those broader grants; the token needs no grant under `mode: ro` because reads are open and nothing may write it.

A custom `ANDROID_USER_HOME`/`GRADLE_USER_HOME` is not auto-detected; add it with `mounts.extra`. Running the Android emulator or accessing USB devices inside Docker/bwrap is out of scope: neither backend provides `/dev/kvm` or USB passthrough. The host-native Seatbelt backend grants the emulator's staging dir so it can run there; otherwise build and deploy to a device from the host (or use `adb` over TCP where reachable). Docker's `node:22-bookworm` image does not include a JDK or Gradle; install a JDK into the persistent sandbox volume (and use the project's Gradle wrapper) or use the host-native `bwrap`/`seatbelt` backend, which reuses the host's JDK.

### Whole XDG cache root (`mounts.xdg_cache`)

A separate, broader switch mounts `${XDG_CACHE_HOME:-$HOME/.cache}` as a whole:

```yaml
mounts:
  xdg_cache:
    enabled: false      # default: false
    mode: rw            # ro|rw, default: rw
```

- **`enabled`** *(default `false`)* — mount the entire XDG cache root. Because it shares every tool's cache (not just package downloads), it is off by default. Environment override: `SANDBOX_XDG_CACHE_ENABLED`; CLI `--xdg-cache` / `--no-xdg-cache`.
- **`mode`** *(default `rw`)* — same meaning as above. Environment override: `SANDBOX_XDG_CACHE_MODE`.

The directory must exist; it is mounted at `${SANDBOX_HOME}/.cache` on Docker (so it appears even when `sandbox.home` differs) and at the real host path under bwrap/Seatbelt. When the cache switches are enabled, the whole XDG root is mounted **first**, then the Android Gradle home, and the language catalog **last**, so every nested language cache keeps its own mode (for example general `rw` with `mounts.language_caches.mode: ro`).

`mounts.enabled: false` (or `SANDBOX_EXTRA_MOUNTS_ENABLED=false`) disables both cache switches along with every other extra and auto mount. Explicit `mounts.extra` / `--mount` entries are applied after auto-detected mounts, so they win on a same-path overlap. A workspace or extra-mount symlink whose target is inside an auto-mounted cache is not re-mounted read-only, so the cache stays writable.

**Security note:** a `rw` cache is shared mutable state, and language caches are on by default. Content-addressed caches (npm's cacache, pip's wheel cache, Cargo's registry) verify integrity hashes on use, which limits cache poisoning, but the sandbox can still add to, delete, or corrupt host cache entries. The XDG root is broader because it holds caches of unrelated tools. Use `mode: ro`, `enabled: false`, or the Docker/bwrap backends when stronger isolation matters.

## Automatic mount detection

Beyond the explicit `mounts.extra` list, the launcher can **auto-detect** paths the selected agent needs and mount them too. These only trigger when the situation actually exists, so the result mirrors how the agent would run on the host. `git_worktree` defaults to `true`; `symlinks` defaults to on (both of its sub-scans, with target mode `ro`). Explicit `mounts.extra` / `--mount` entries are applied **after** auto-detected mounts, so they win when the same path is mounted twice (e.g. a symlink's read-only target and an explicitly writable subdirectory).

```yaml
mounts:
  auto:
    git_worktree: true   # default true
    symlinks: true       # default: config scan on + workspace scan at depth 3 + target mode ro
```

- **`git_worktree`** — When the workspace is a *linked git worktree* or a *git submodule*, its `.git` is a file containing a `gitdir: <path>` line pointing to the worktree's git-dir, which lives inside the main worktree / superproject and therefore **outside** the workspace mount. That git-dir (`<repo>/.git/worktrees/<name>`, holding the worktree's `HEAD`/index) only sits on top of the real object store, so the launcher also mounts the **common git dir** (`<repo>/.git`, holding `objects`/`refs`/`config`) and the git-dir itself, both read-write at the same paths, so git works (checkout/status/commit) exactly as on the host. For a *submodule* the git-dir (`<repo>/.git/modules/<name>`) is itself the common dir, so just that one path is mounted. In a normal main-worktree checkout `.git` is already inside the workspace, so nothing is mounted. Disable with `--no-git-worktree`.
- **`symlinks`** — A bind mount keeps any symlink it contains as an *unresolved* symlink inside the container, so a link whose target lies outside the mounted root dangles. The launcher mounts each such out-of-root target at its own path so the link resolves as on the host. Targets are mounted **read-only by default**; set the target mode to `rw` with `mounts.auto.symlinks.mode: rw` (or per extra mount with `symlinks_mode: rw`) to make all discovered targets writable. Under Seatbelt, an `rw` target becomes a write grant (and a `ro` target adds no rule because reads are open). Targets that are already visible in the sandbox are skipped: a root mounted whole (tool config dir, workspace, extra mount, auto-mounted cache), and under bwrap its system roots (`/usr`, `/bin`, `/sbin`, `/lib*`, `/etc`, `/opt`, `/nix`) plus the real `$HOME` with `--read-home`. Skipping a system-root target also avoids a hard failure: bwrap refuses to bind over a destination that is a symlink there, e.g. a Python venv's `.venv/bin/python3 -> /usr/bin/python3`. Two sub-scans share this behavior and are gated independently:

  - **`config`** *(default `true`)* — the original behavior. Scans the selected tool's mounted config dir(s) (`~/.claude`, `~/.codex`, `~/.config/opencode`, `~/.local/share/opencode` — only those whose passthrough is enabled) for symlinks whose canonical target is not already visible in the sandbox, so e.g. a skill shared from `~/code/myskill` (not under `~/.claude`) resolves instead of dangling.
  - **`workspace`** *(default depth `3`)* — scans the workspace itself (the dir bound at `$WORKSPACE_DIR`) **and every `mounts.extra` host directory** for symlinks whose canonical target lies **outside every mounted root** (a sibling repo, `/mnt/...`, a caches dir, …). A link pointing *inside* the workspace, a tool config root, another extra mount, or a bwrap system root is skipped because that root is already visible, so it resolves. The scan descends only `find -maxdepth <depth>` levels for cost; `depth 0` is off, matching `find -maxdepth 0` exactly (nothing is scanned). Individual extra mounts override this depth with their own `symlinks:` value (including `0`/`false` to skip that root); the workspace scan itself always uses this global depth.

  The **`mode`** sub-knob (`ro` or `rw`, default `ro`) sets the mode for all auto-detected symlink targets from both scans. It can also be set for one invocation with `--auto-symlinks-mode <ro|rw>` (available on both `ai-sandbox` and `oc-sandbox`; highest precedence: CLI > `SANDBOX_AUTO_SYMLINKS_MODE` > config > default, and an invalid CLI value is rejected before launching). A `mounts.extra` map can override it per root with `symlinks_mode:` (or the spec suffix `,symlinks_mode=ro|rw`); an omitted value inherits the global mode (including the CLI value), and a later duplicate for the same host path wins. Invalid modes warn and keep the safe `ro` default (per-mount invalid values are ignored and inherit). Enabling `rw` lets the sandbox write to every auto-detected target, so prefer mounting a shared `:rw` parent or using per-extra overrides when only some links should be writable. Seatbelt's secret deny list still wins over an `rw` target grant.

  The `symlinks:` node is polymorphic; every form normalizes to the same knobs:

  | Form | Result |
  |---|---|
  | `symlinks: true` | config on + workspace at default depth (`3`) + target mode `ro` |
  | `symlinks: false` | both off |
  | `symlinks: N` | config on + workspace depth `N` (`0` = workspace off, config stays on) |
  | `symlinks: {config: <bool>, workspace: <true\|false\|N>, mode: <ro\|rw>}` | per-knob; `workspace: true` = default depth, `false` = `0` = off; `mode` defaults to `ro` |

Environment overrides follow normal precedence and stay flat: `SANDBOX_AUTO_GIT_WORKTREE` (bool) for git worktrees; `SANDBOX_AUTO_SYMLINKS` (bool or int — the `true|false|N` shorthand, which keeps the old boolean's meaning) plus `SANDBOX_AUTO_SYMLINKS_CONFIG` (bool), `SANDBOX_AUTO_SYMLINKS_DEPTH` (int), and `SANDBOX_AUTO_SYMLINKS_MODE` (`ro|rw`; invalid warns and falls back to `ro`) for the individual knobs, the specific ones winning over the shorthand. The CLI flag `--auto-symlinks-mode <ro|rw>` (accepted by both `ai-sandbox` and `oc-sandbox`) overrides the env var and config for the global target mode. `--no-auto-symlinks` disables both symlink scans for one invocation regardless of env/config. The master `mounts.enabled` / `SANDBOX_EXTRA_MOUNTS_ENABLED` / `--no-mounts` switch disables **all** extra and auto mounts.

## Browser (automation of a visible host browser)

By default the sandbox has no browser. When `browser.enabled: true`, the sandboxed agent can drive a browser that runs on the host (visible and interactive for the user) by connecting to a Playwright MCP server started by a systemd user service over host networking.

```yaml
browser:
  enabled: true                 # drive a visible host browser; default: false
  mcp_url: http://localhost:8931/mcp  # default: http://localhost:8931/mcp
```

The environment overrides are `SANDBOX_BROWSER_ENABLED` and `SANDBOX_BROWSER_MCP_URL`, following the normal precedence: CLI > environment override > workspace config > user config > default. For one-off use, pass `--browser` (or `--no-browser`) and `--browser-url <URL>`.

### Setup

The unit is installed by the package manager (into `/usr/lib/systemd/user`) or by `install.sh` (into `${XDG_DATA_HOME:-~/.local/share}/systemd/user`, already on the systemd user search path). Enabling it is the normal one-liner:

```sh
systemctl --user daemon-reload
systemctl --user reenable --now ai-sandbox-playwright
```

This auto-starts it with the graphical session (enabled via `graphical-session.target`: it starts at login once the display is up, and stops at logout). It only launches the browser when an agent drives it — the browser appears on the host display (headed by default).

`reenable` also migrates an existing install from the old `default.target` enablement: plain `enable` would leave a stale `default.target.wants` symlink that starts the service before the session. If an older `install.sh` left a copy of the unit under `~/.local/share/systemd/user/`, it shadows the packaged `/usr/lib/systemd/user/` file — re-run `./install.sh` (or delete that copy) before reenabling.

### What the launcher injects

When `browser.enabled` is true, the launcher:

- passes `PLAYWRIGHT_MCP_URL=$mcp_url` into the container (any agent or bit of code can use it to connect a Playwright client over CDP/HTTP);
- generates a read-only MCP config file mounted at `/etc/ai-sandbox/mcp-config.json`;
- for **Claude** (the default tool), appends `--mcp-config /etc/ai-sandbox/mcp-config.json`, registering the server as `playwright`. The agent can then call `browser_navigate`, `browser_click`, `browser_snapshot`, `browser_take_screenshot`, etc.
- for **Codex / OpenCode**, the server is reachable at any configured MCP endpoint; read `PLAYWRIGHT_MCP_URL` or register the remote server yourself (Codex reads `~/.codex/config.toml`, OpenCode reads its `mcp` config).

The endpoint is bound to `127.0.0.1` on the host. Because the container uses host networking, the agent reaches it directly — same mechanism as the host proxy. Note that the URL hostname must be `localhost` (the default), not `127.0.0.1`: the playwright-mcp HTTP transport validates the Host header (DNS-rebinding protection) and rejects `127.0.0.1` requests with `403 - Access is only allowed at localhost:8931`.

### Notes

- **Browser selection & version safety:** the host-side launcher (`share/ai-sandbox/playwright-mcp`) prefers a *system* browser (chromium/chrome first, firefox as fallback) so your real profile/logins can be driven. Each system candidate is validated at startup with a short, disposable headless launch using the installed Playwright; a build that Playwright would reject (missing or version-mismatched) is skipped rather than failing on the first agent call. If no system browser validates, the service falls back to **Playwright's own bundled chromium, auto-installed on first need** (via the bundled `playwright` so the build matches the `playwright-mcp` release exactly). No download happens if a valid system browser is present.
- **Display auto-detection (Wayland/X11):** the launcher detects the session instead of hardcoding a display. It prefers Wayland when a `WAYLAND_DISPLAY` (or `$XDG_RUNTIME_DIR/wayland-0`) socket exists, passing the relevant env and `--ozone-platform=wayland` to chromium-family browsers; otherwise an inherited `$DISPLAY` is used as-is. If no display can be found at all (the graphical session has not come up yet), the launcher exits non-zero so the unit's `Restart=on-failure` retries — it never guesses a display. Override by setting `DISPLAY` / `WAYLAND_DISPLAY` (or `XDG_RUNTIME_DIR`) explicitly in the unit. `PLAYWRIGHT_MCP_HEADLESS=true` forces `--headless` and skips display setup.
- The service holds one browser instance; concurrent sandbox sessions share it. Use the MCP server's `--isolated` option if each session needs its own profile.
- For headless or remote (SSH/VNC) operation, edit the unit's `Environment` (e.g. set `PLAYWRIGHT_MCP_HEADLESS=true` or force `DISPLAY`).
- **Non-graphical hosts:** the unit starts only when `graphical-session.target` is reached. On a headless server or bare console where it never is, add `~/.config/systemd/user/ai-sandbox-playwright.service.d/no-desktop.conf` with `[Install]` `WantedBy=default.target` and `[Service]` `Environment=PLAYWRIGHT_MCP_HEADLESS=true`, then `systemctl --user daemon-reload && systemctl --user reenable --now ai-sandbox-playwright`. Without that drop-in the service does not auto-start.
- The browser is a real resource on the host: the agent is granted full control of pages it is given, so only enable it where you trust the agent's browser activity.
- Requires the `playwright-mcp` package (AUR) and `node`; a usable host browser (chromium/chrome preferred, firefox fallback) is preferred but not strictly required (Playwright's own chromium is auto-installed as a fallback). The launcher never downloads a Playwright browser build when a valid system browser is present. See the launcher source for details.
- The launcher does a lightweight reachability check when `browser.enabled` is true: if the endpoint is not up, it prints the one-liner to start the unit (`systemctl --user enable --now ai-sandbox-playwright`) to stderr so the user is never left guessing.

## Startup progress

The launcher shows a self-erasing progress line (a spinner with elapsed time on a terminal, a static `<command>: ...` line — `ai-sandbox` or `oc-sandbox` — otherwise). Every phase carries a counter such as `[2/4]`; the total counts only the phases that apply to this launch, so bwrap (no warm-up) and a disabled browser probe produce a smaller number.

The phases advance as the work happens: checking the tool and version, preparing host mounts, preparing git protection, checking the browser service when `browser.enabled` is true, and preparing the tool package (Docker only). Each phase shows its own elapsed time, so a slow mount scan or package download is distinguishable from a stalled launcher.

The warm-up fetches the package into the npm cache inside the persistent `ai-agent-home` volume before the interactive session starts. Its short elapsed-time step line keeps a slow first download visibly progressing; Docker and npm diagnostics are captured and printed only if the warm-up fails. On failure the launcher prints a warning with the exit code and the interactive run retries as before.

The warm-up container runs on **every** enabled launch — with a cached package it is quick, but it still costs one extra short-lived container start (roughly a second); the actual package download only happens on first launch or when the pinned version changes.

Set `progress.enabled: false` (or `SANDBOX_PROGRESS=false`) to restore the fully silent legacy behavior: no progress line and no warm-up container. In non-interactive contexts (pipes, CI) the spinner automatically degrades to static lines; set the knob to `false` there if even those are unwanted.

```yaml
progress:
  enabled: true   # default: true
```

| Knob | Env override | Default |
|---|---|---|
| `progress.enabled` | `SANDBOX_PROGRESS` | `true` |

## Cleanup

The launcher runs a small `cleanup` container after the main container exits to remove empty stub directories Docker may have created inside the `ai-agent-home` volume. Its Compose success output is suppressed; a `Cleaning up sandbox` progress line is shown when progress is enabled, and a failure prints a warning with the captured detail without changing the agent session's exit status. Disable it to skip that one quick container startup:

```yaml
sandbox:
  cleanup: false
```

Stubs are harmless (empty dirs); this is a minor optimization.

## Git policy config

The built-in git operation policy (see [Git policy](#git-policy) below) blocks destructive git operations. Pick a **preset** to set the overall strictness, then optionally patch it with regex-based allow/block lists:

```yaml
git:
  policy:
    preset: daily        # strict | daily (default) | relaxed
    allow:
      - "^reset"           # allow all reset forms (--hard, --soft, etc.)
      - "^commit --amend"  # allow amend
    block:
      - "^stash pop"       # block stash pop (example)
```

The preset selects a named set of relaxations applied on top of the built-in strict block list:

| Preset | Relaxations over the strict baseline |
|---|---|
| `strict` | none (the full block list below) |
| `daily` (default) | bounded working-tree discards — `checkout -f`/`--force`/`-- <pathspec>`, `switch --discard-changes`, `restore --worktree`/`-W` — plus `commit --amend`/`--reset-author` |
| `relaxed` | `daily` plus `branch -D`/`--delete --force`, `tag -f`/`--force`, `stash drop`/`clear`, `clean`, `rm` (without `--cached`), and `rebase` |

Remote operations and ref rewriting stay blocked in every preset: `push`, `reset`, `checkout -B`, `switch -C`/`--force-create`, `branch -f` (force-move), and the plumbing commands. History-rewriting `rebase` is blocked in `strict` and `daily`, and allowed only by `relaxed`. An unknown preset name falls back to `strict` (no relaxations) as a fail-safe.

The preset is selectable per repo (`git.policy.preset`), per invocation (`SANDBOX_GIT_PRESET` env var), or via CLI (`--git-preset`). Repeatable CLI flags `--git-allow <ERE>` and `--git-block <ERE>` append one-off regex rules to the effective `git.policy.allow` / `git.policy.block` lists; allow rules still take precedence over block rules.

Patterns are extended regex (ERE), matched against the git subcommand + args (global flags like `-C` are stripped first). Substring match by default; use `^` and `$` to anchor.

**Precedence** (first match wins):

1. `git.allow_local_operations` - if `true`, only `push` is blocked and everything else runs (see [Local-override mode](#local-override-mode)).
2. User `allow` rules - if a pattern matches, the command runs even if the default would block it.
3. User `block` rules - if a pattern matches, the command is blocked even if the preset/default allows it.
4. Preset relaxations - the selected preset's named relaxations lift specific built-in blocks.
5. Built-in strict baseline (see [Git policy](#git-policy)).
6. Allowed (exec real git).

To inspect the effective policy inside the container:

```sh
cat /etc/ai-sandbox/git-policy.conf
```

The file is only present when `git.policy.allow` or `git.policy.block` is set. The preset is resolved independently (defaulting to `daily`) and passed to the wrapper via `SANDBOX_GIT_PRESET`.

## Local-override mode

When `git.allow_local_operations` is `true`, the wrapper blocks only `git push` and allows all local operations unconditionally - including `reset --hard`, `commit --amend`, `branch -D`, `clean -fd`, `rebase`, `config`, and the history-bypass plumbing commands. User `policy.allow`/`block` rules are ignored entirely in this mode.

Intended for quick override from the command line when you trust the agent with local repository operations:

```sh
ai-sandbox --allow-local-git
```

Remote push protection is unchanged: the wrapper still blocks `git push`, and the system git config installed by every backend still refuses SSH pushes and rewrites GitHub **push** URLs to `https://prohibited.invalid/` as defense in depth (fetch URLs are untouched).

A warning is printed to stderr when `allow_local_operations: true` is combined with non-empty `policy.allow` or `policy.block`, since the policy rules become inert in override mode.

## Authentication

Claude Code uses `~/.claude`, `~/.claude.json`, and optionally `ANTHROPIC_API_KEY`. Codex CLI uses `~/.codex` and optionally `OPENAI_API_KEY`. OpenCode uses `~/.local/share/opencode/auth.json` (plus config in `~/.config/opencode` and installed plugins in `~/.cache/opencode`) and optionally `ANTHROPIC_API_KEY` / `OPENAI_API_KEY`. Existing config paths are bind-mounted read/write by default, and passthrough can be disabled independently for each profile. API keys are forwarded only when present.

## Git policy

Inside the sandbox, `git` is a wrapper script that blocks destructive operations and allows non-destructive / appending-only ones. Blocked operations print `[SECURITY] ...` to stderr and exit non-zero.

Block messages include guidance for the AI agent: the restriction is intentional and must not be bypassed. `git push` is always blocked; other destructive operations are generally prohibited. The agent is prompted to reconsider whether the underlying operation is genuinely needed and aligns with the user's intent, rather than asking the user to authorize individual operations.

**Remote push protection (defense in depth).** Besides the wrapper's `push` block, every backend installs a generated system gitconfig that keeps remote pushes blocked if the wrapper is bypassed:

- GitHub push URLs — HTTPS, scp-style `git@github.com:`, and `ssh://git@github.com/` — are rewritten to the unresolvable `https://prohibited.invalid/` via `url.<base>.pushInsteadOf`. Only **push** URLs are rewritten: `clone`, `fetch`, `pull`, and `ls-remote` use the real URL, so read-only work against GitHub is unaffected.
- `core.sshCommand` points at `ai-sandbox-ssh`, a wrapper that refuses `git-receive-pack` (push) and passes `git-upload-pack` / `git-upload-archive` (clone, fetch, `archive --remote`) through to the real `ssh`. SSH reads keep working; SSH pushes to any host fail with a `[SECURITY]` message.
- `git remote set-url --push` is blocked by the wrapper, because an explicit pushurl is exempt from `pushInsteadOf` and would defeat the config layer.

A rewritten push fails with `Could not resolve host: prohibited.invalid` rather than the wrapper's `[SECURITY]` message; that is expected, not a network problem.

The policy is a strict baseline plus a preset's named relaxations (`strict`, `daily` [default], or `relaxed`; see [Git policy config](#git-policy-config) for the table).

**Strict baseline — always applied, in every preset:**

- **Fully blocked subcommands:** `push`, `reset`, `filter-branch`, `filter-repo`, `config`, `commit-tree`, `update-ref`, `replace`, `fast-import`, `prune`, `symbolic-ref`.
- **Conditionally blocked subcommands:** `reflog expire|delete`, `notes remove|prune`, `worktree prune`, `worktree remove -f|--force` (safe `remove` allowed — git itself refuses to remove a worktree with untracked or modified files unless forced), `remote set-url --push` (an explicit pushurl is exempt from the config-level push rewrite).

`worktree prune` stays fully blocked even though it only deletes admin metadata (under `.git/worktrees`): the sandbox does not mount other host worktrees' directories, so from inside the sandbox prune would consider them stale and delete their admin entries, breaking them on the host.

**Always-blocked flags on allowed subcommands** (ref resets, not preset-relaxable):

| Subcommand | Blocked flags |
|---|---|
| `checkout` | `-B` |
| `switch` | `-C`, `--force-create` |
| `branch` | `-f`, `--force` (force-move/reset a branch ref) |
| `gc` | `--prune` |

**Preset-gated flags and subcommands** (blocked in `strict`, lifted by the named relaxation):

| Operation | Relaxing preset(s) |
|---|---|
| `commit --amend`, `commit --reset-author` | `daily`, `relaxed` |
| `checkout -f`, `checkout --force`, `checkout -- <pathspec>` | `daily`, `relaxed` |
| `switch --discard-changes`, `switch --discard` | `daily`, `relaxed` |
| `restore --worktree`, `restore -W` | `daily`, `relaxed` |
| `branch -D`, `branch --delete --force` | `relaxed` |
| `tag -f`, `tag --force` | `relaxed` |
| `stash drop`, `stash clear` | `relaxed` |
| `clean` | `relaxed` |
| `rm` (without `--cached`) | `relaxed` |
| `rebase` (all forms, including `--continue`/`--abort`) | `relaxed` |

`git config` is blocked entirely (including reads) because allowing `git config --local` writes would let Claude define an alias like `alias.x = !/usr/bin/git push` that bypasses the wrapper. Use `cat ~/.gitconfig` or `cat .git/config` to read config.

**Conceptual model (known assumption):** the policy is a *blocklist with named preset relaxations*, not a per-operation allowlist. Each relaxation is an explicit, reviewed call that moves the policy away from "everything allowed"; the default stays safe by construction. If a future need arises for an allowlist model (e.g. "only these exact commands, in any repo"), it should be layered as a separate opt-in mode rather than refitting the presets.

**Known limitations:**
- The wrapper is a soft barrier. Calling `/usr/bin/git` by absolute path bypasses it. This is consistent with the project's threat model (accidental damage, not adversarial resistance).
- The wrapper does not strip `-c` flags or `GIT_CONFIG_*` env vars. A command like `git -c alias.x='!/usr/bin/git push' x` would bypass the push block. This is acceptable because push is also blocked by system git config (defense in depth), and the threat model is non-adversarial.
- The config fallback is push-specific but not airtight: `git push --receive-pack=<program>` slips past the ssh wrapper's `git-receive-pack` check (the wrapper still blocks the `push` subcommand), and an explicit `remote.<name>.pushurl` is exempt from `pushInsteadOf` (the wrapper blocks `remote set-url --push` for that reason).
- Long-flag abbreviations (e.g., `--forc` for `--force`) bypass flag-level checks in subcommands that use exact-match patterns (`commit`, `tag`, `branch`, `checkout`, `restore`, `worktree`). The `rm` and `gc` cases use prefix matching and are not affected. `switch` uses prefix matching too (`--dis*`, `--force-c*`), but a bare `--force` (a full-word abbreviation of `--force-create`) would still slip past `--force-c*`. Claude uses full flag names in practice, so this is a low-risk gap.
