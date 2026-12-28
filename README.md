# ai-sandbox

![Website](https://github.com/renyuneyun/ai-sandbox/actions/workflows/pages.yml/badge.svg?branch=main)

Runs Claude Code, Codex CLI, or OpenCode inside a sandbox with a shared workspace mount and git push protection. The default `auto` backend uses Docker where available, macOS Seatbelt on a Mac, or bubblewrap on Linux. The interactive command is `ai-sandbox` (short alias `asb`); the OpenCode server + host OpenChamber UI are managed by `oc-sandbox` (short alias `ocs`).

Rendered documentation, including a Chinese quick start, is published at <https://renyuneyun.github.io/ai-sandbox/>.

The main rationale of this project is to run Claude Code in autonomous mode (with `--dangerously-skip-permissions`) more safely, reducing harms to the user's machine / files. Whitebox protection is the main design, to provide deterministic guarantees (contrary to Anthrophic's probabilistic classifier).

> To be fully transparent: the whitebox protection is not always useful for every case, as it would be too complicated. But I'd prefer it because that provides accountability, something that probabilistic classifiers will not have.
> "What can go wrong will go wrong."

## Requirements

- Docker with the Compose plugin (`docker compose`) **or** a host-native sandbox:
  - Linux: `bubblewrap` with unprivileged user namespaces
  - macOS: the built-in `/usr/bin/sandbox-exec` (no extra install)
- A valid session or API key for the selected tool (`~/.claude` / `ANTHROPIC_API_KEY`, `~/.codex` / `OPENAI_API_KEY`, or `~/.local/share/opencode` / `OPENAI_API_KEY` / `ANTHROPIC_API_KEY`)
- `yq` (only if using config files - see [Configuration](#configuration))

## Installation

You may directly run `bin/ai-sandbox` or `bin/oc-sandbox`, but they may change. Proper installation is always preferred.

### Arch Linux

The package is in the [AUR](https://aur.archlinux.org/packages/ai-sandbox):

```sh
yay -S ai-sandbox
# or: paru -S ai-sandbox
```

The AUR package builds the latest tagged release. To install the current
working tree instead, run `./install.sh` from the repository root; note that
`cd packaging && makepkg -si` builds the *released* version, not your edits.

### Any Unix (macOS, WSL, Linux)

```sh
git clone <repo-url>
cd ai-sandbox
sudo ./install.sh
```

Installs to `/usr/local` by default. For a user-local install (recommended on macOS, where system directories are not normally writable), pass `--prefix`; the command-line flag wins over the `PREFIX` environment variable:

```sh
./install.sh --prefix ~/.local   # no sudo needed here
PREFIX=~/.local ./install.sh     # equivalent env-var form
```

Any standard `<prefix>/bin` + `<prefix>/share` layout works (Homebrew `/opt/homebrew`, `/usr/local`, `~/.local`, etc.).

To uninstall the files installed under the same prefix (user configuration and state are kept):

```sh
sudo ./install.sh --uninstall
./install.sh --prefix ~/.local --uninstall
```

Package installs should be removed with the package manager instead (for example `pacman -R ai-sandbox`).

On macOS this installs the launcher, data, and completions but skips the systemd browser-service unit (starting a Playwright MCP service on a Mac is manual; see below). Stock `/bin/bash` 3.2 is supported; no Homebrew bash is required. The same install works under WSL and on Linux, where the systemd unit is installed.

## Usage

`ai-sandbox` launches an interactive agent sandbox; `oc-sandbox` manages the
OpenCode server and the host-side OpenChamber UI. (`oc-sandbox` is the OpenCode
server/UI half split out of `ai-sandbox`; the old `ai-sandbox serve` /
`ai-sandbox openchamber` forms still work and forward, with a deprecation
notice.)

```sh
ai-sandbox
asb                      # short alias
ai-sandbox --tool codex
asb-codex                # per-tool alias, equivalent to: ai-sandbox --tool codex
asb-codex ~/projects/my-app -- --model gpt-5.4
ai-sandbox --tool opencode
ai-sandbox --tool opencode@v2.0.18           # pin a specific tool version
ai-sandbox ~/projects/my-app -- --resume
ai-sandbox --help         # full usage reference (options, aliases, examples)
ai-sandbox --version

oc-sandbox serve start ~/projects/my-app     # OpenCode server (alias: ocs)
oc-sandbox openchamber start ~/projects/my-app
oc-sandbox list                              # list this user's servers
oc-sandbox serve --help
```

Run `ai-sandbox --help` and `oc-sandbox --help` for the full references. In short, `ai-sandbox` takes `--tool <claude|codex|opencode>` (with an optional `@version` pin), `--allow-local-git`, `--git-preset <strict|daily|relaxed>`, one-off git/browser/deny/mount/tool-config overrides (`--git-allow`/`--git-block`, `--git-identity-name`/`--git-identity-email`, `--no-git-host-config`, `--browser`/`--no-browser`/`--browser-url`, `--deny`, `--no-mounts`, `--no-language-caches`, `--no-android`, `--xdg-cache`/`--no-xdg-cache`, `--no-git-worktree`, `--no-auto-symlinks`, and `--no-claude-config`/`--no-codex-config`/`--no-opencode-*`), `--runtime <auto|docker|bwrap|seatbelt>`, `--read-home`, `--auto-symlinks-mode <ro|rw>`, `--mount <HOST[:CONTAINER[:FLAGS]]>`, one optional `WORKSPACE`, and everything after `--` (passed unchanged to the selected tool). `oc-sandbox` takes `serve start|stop|attach` / `openchamber start|stop` plus `--tool opencode`, `--hostname`, `--port`, `--headless`, `--ui-port`, `--ui-host`, `--openchamber-mode <auto|cli|app>`, `--openchamber-bin`, `--openchamber-app`, `--openchamber-data-dir`, `--server-password-file <FILE>`, `--ui-password-file <FILE>`, `--keep-server`, and the same shared options. Both accept `-h/--help` and `-V/--version` (also after their subcommand/action, e.g. `oc-sandbox openchamber start --help`).

Claude is the default. Tool selection precedence is CLI `--tool` (or the invoked `asb-claude`/`asb-codex`/`asb-opencode` name) > `SANDBOX_TOOL` > workspace `tool` > user `tool` > Claude. Supported tools: `claude`, `codex`, `opencode`. Arguments after `--` are passed unchanged to the selected tool.

A tool version can be bundled into the `--tool` spec (`ai-sandbox --tool codex@1.2.3`, `opencode@v1.29.11`, `claude@2.1.152`). A bundled `@version` is the highest-precedence pin, beating the version env vars, config, and host-version fallback; the leading `v` is optional. `--tool opencode@2.5.0` therefore selects opencode v2 directly.

Set `AI_SANDBOX_DIR` to override the data directory (the directory holding `docker-compose.yml` and the `lib/` library). It must be a complete install/data directory; a missing `lib/common.sh` fails fast with an actionable error.

Set `CLAUDE_VERSION`, `CODEX_VERSION`, or `OPENCODE_VERSION` to pin the selected tool version inside the container. Claude and Codex default to the corresponding host CLI version, or npm's latest when absent. OpenCode defaults to its host CLI version, or v1 when absent.

The sandbox disables each tool's own updater so the resolved version stays stable for the session: Claude Code runs with `DISABLE_AUTOUPDATER=1`, OpenCode with `OPENCODE_DISABLE_AUTOUPDATE=true`, and Codex (0.156+) with `--no-daemon -c check_for_update_on_startup=false` (0.157+ is where the shared background daemon starts automatically). `--no-daemon` also keeps that server (and its self-updater) from outliving the sandbox; it is omitted for the shared-server-only modes (`agents`, `queue`, `--remote`) and for older Codex releases that lack the flag. Those older releases are launched with their original arguments.

OpenCode v1 and v2 are separate npm packages: `1.x` runs `opencode-ai`, while `2.x` runs `@opencode/cli`. The launcher mirrors the installed host OpenCode version when one is available; without one or an explicit pin, it defaults to v1. Pin a version with `--tool opencode@2.0.18`, `OPENCODE_VERSION`, or `opencode.version`.

OpenCode v2 launches with `--standalone`, giving each TUI a private server and avoiding its managed background service's fixed port on the shared host network. Config, data, and state are shared with the host, so concurrent sessions see each other's sessions and share the model preference and prompt-input history. Set `opencode.state_passthrough: false` to keep state in bwrap's per-workspace home layer or Docker's `ai-agent-home` volume (Seatbelt always uses the real path). See [`docs/faq.md`](docs/faq.md#running-multiple-sessions-at-once).

### OpenCode server for mobile access (v1 and v2)

`oc-sandbox serve` keeps an OpenCode server running in a detached sandbox container, reachable from a phone or browser on the host's network. It supports both OpenCode v1 (`opencode-ai`) and v2 (`@opencode/cli`); the server shape differs between the two.

- **v1** runs `opencode web` by default (browser UI + API); `--headless` selects `opencode serve` for an API-only server. Clients log in with username `opencode` (or `OPENCODE_SERVER_USERNAME`) and the password from `OPENCODE_SERVER_PASSWORD`.
- **v2** runs a single `@opencode/cli serve`, which always serves both the web UI and the API; `--headless` is accepted but has no effect. The password comes from `OPENCODE_PASSWORD`, falling back to `OPENCODE_SERVER_PASSWORD` when only that is set, and browser/app access uses one-time pairing links rather than a password login.

```sh
# Export a server password first. v1 reads OPENCODE_SERVER_PASSWORD; v2 reads
# OPENCODE_PASSWORD and falls back to OPENCODE_SERVER_PASSWORD. Or point at a
# file: --server-password-file ~/.secrets/opencode (sets both names).
oc-sandbox serve start --tool opencode ~/projects/my-app         # v1 (the default)
oc-sandbox serve start --tool opencode@2.0.18 ~/projects/my-app  # v2
# v1: open http://<host-zerotier-ip>:4096 on your phone; username opencode + password.
# v2: pair a browser or app once via `opencode pair` (see below).
oc-sandbox serve attach --tool opencode ~/projects/my-app
oc-sandbox serve stop --tool opencode ~/projects/my-app
```

`serve start` finishes with a short ready block:

```text
oc-sandbox: OpenCode server ready
  URL:      http://127.0.0.1:4096 (all interfaces)
  Login:    opencode / $OPENCODE_SERVER_PASSWORD
  Attach:   oc-sandbox serve attach /home/you/projects/my-app
  Stop:     oc-sandbox serve stop /home/you/projects/my-app
```

The URL is the loopback address with `--hostname all` (the default); the `(all interfaces)` note means `0.0.0.0` is also listening on LAN/ZeroTier addresses. With `--hostname lo` the note says `(loopback only)` instead, and a specific bind address is printed as-is.

`serve stop` shows a `Stopping OpenCode server` status line and finishes with an `OpenCode server stopped` block (`Workspace` included). Stopping an already-stopped server is a successful no-op (`OpenCode server is already stopped`).

The server runs inside the same workspace and mount policy as the interactive sandbox. `attach` opens a TUI in that container; for v2 it connects with `opencode --server <url>`. Leaving the TUI keeps the server running. `stop` removes the server container. The command identifies a server by host user and canonical workspace path; `attach` also uses that path as its working directory. Specify the same workspace for all three actions, or run them from that workspace when omitting the path. `--tool opencode` can be omitted for `serve`.

Both network options are optional. `--port` defaults to `4096`, a stable port for phone bookmarks; OpenCode's bare `web`/`serve` command normally chooses a random port. `--hostname` defaults to `all`, meaning `0.0.0.0` (all host IPv4 interfaces). Because the container uses host networking, this includes host and sandbox loopback, ZeroTier, and Wi-Fi/LAN addresses. No Docker port mapping is needed. `--hostname lo` binds only `127.0.0.1`; `--hostname <specific-ip>` limits the listener to that address, so other addresses, including localhost, cannot reach it. `all` and `lo` are launcher shorthands; OpenCode itself accepts addresses. A single server does not bind to two selected IPs separately. Use a different port for each concurrent workspace server.

`start` waits for an authenticated health response (`GET /global/health` for v1, `GET /api/info` for v2) before reporting success. If the container exits or never becomes ready, it stays available for `docker logs <container-name>` inspection; run `oc-sandbox serve stop` before trying again. A *stopped* server container is also reclaimed automatically the next time any launcher runs Compose (for example the next `ai-sandbox`/`oc-sandbox` command), so inspect its logs before then or remove it promptly with `oc-sandbox serve stop`. A *running* server is never affected — only exited or dead containers are reclaimed.

The server password comes from `OPENCODE_PASSWORD` or `OPENCODE_SERVER_PASSWORD` (v2 reads `OPENCODE_PASSWORD` first and falls back to `OPENCODE_SERVER_PASSWORD`; v1 reads only the latter), or from a file with `--server-password-file <FILE>`, which sets both names and so overrides either variable. It is never read from stdin or a command-line value, and is forwarded to Docker by name so its value never appears in command arguments (Docker administrators can still inspect a container's environment). OpenCode v1 requires `OPENCODE_SERVER_PASSWORD` and takes an optional `OPENCODE_SERVER_USERNAME`; OpenCode v2 reads `OPENCODE_PASSWORD`, falling back to `OPENCODE_SERVER_PASSWORD`, with the fixed username `opencode`. To connect a phone or browser to a v2 server, pair it: run `opencode pair` (pointed at the server with `--server <url>`) and open the printed one-time link. The all-interface default also listens on any other host IPv4 interface; restrict the port to trusted networks with a host firewall if needed. ZeroTier encrypts traffic between its peers.

Under a host-native backend (`--runtime bwrap` on Linux, `--runtime seatbelt` on macOS) the same commands run the server from the **host's** OpenCode inside a detached host sandbox instead of a container: `oc-sandbox serve start --runtime <backend> …` backgrounds the server, `oc-sandbox serve attach --runtime <backend> …` opens a TUI in a second sandbox sharing the same workspace (and bwrap's home layer), and `oc-sandbox serve stop …` (no `--runtime` needed — a host server is detected from its recorded state) signals its process group. Host networking and the `--port` / `--hostname` semantics are identical; on macOS the server binds the real host interfaces natively, so phone/LAN access works as documented. Because it uses the host tool, a `--tool opencode@x` version pin is ignored (with a warning), the v1/v2 shape follows the installed version, and the server's own logs go to its state directory (`server.log`) plus OpenCode's own log. `oc-sandbox list` shows the backend in its `BACKEND` column (`bwrap` or `seatbelt`).

### OpenChamber UI on the host (`oc-sandbox openchamber`)

`oc-sandbox openchamber start` starts the sandboxed OpenCode server (exactly as `oc-sandbox serve start` does) and then starts the [OpenChamber](https://opencode.ai) web UI **on the host**, attached to that server. One command brings both up: the agent still runs in the sandbox, only the UI runs on the host. It is a convenient way to drive a sandboxed session from a desktop browser or a phone on the same network.

```sh
# Optional: set your own passwords (otherwise an insecure default is printed)
export OPENCODE_PASSWORD=...              # sandboxed server password (v2)
export OPENCHAMBER_UI_PASSWORD=...        # OpenChamber UI password
oc-sandbox openchamber start --tool opencode@2.0.18 ~/projects/my-app
# -> oc-sandbox: OpenChamber ready
#      UI:      http://127.0.0.1:3000 (all interfaces)
#      Server:  http://127.0.0.1:4096
#      Stop:    oc-sandbox openchamber stop /home/you/projects/my-app
oc-sandbox openchamber stop --tool opencode@2.0.18 ~/projects/my-app   # stops the UI and the server
```

`openchamber stop` shows `Stopping OpenChamber UI` / `Stopping OpenCode server` status lines and ends with an `OpenChamber stopped` block. `--keep-server` stops only the UI and prints the still-running server URL plus the `serve stop` command. Stopping an already-stopped UI/server is a successful no-op.

OpenChamber requires OpenCode 2.0.20+, so use a v2 tool (`--tool opencode@2.x`). Optional knobs:

- **Binary** — runs `openchamber` from `PATH`; override with `--openchamber-bin`, `openchamber.bin`, or `SANDBOX_OPENCHAMBER_BIN`.
- **Mode** — `--openchamber-mode <auto|cli|app>`, `openchamber.mode` / `SANDBOX_OPENCHAMBER_MODE`. `auto` (default) uses the CLI when it is installed and otherwise falls back to the **macOS desktop app** (`/Applications/OpenChamber.app`), printing a warning so the switch is never silent. `cli` and `app` force one backend; `app` is macOS-only and is refused elsewhere. Override the app's executable with `--openchamber-app`, `openchamber.app`, or `SANDBOX_OPENCHAMBER_APP`.
- **App mode details** — the desktop app is launched with `OPENCODE_HOST` / `OPENCODE_SKIP_START`, so its UI attaches to the sandboxed server instead of starting its own unsandboxed one. The app chooses its UI port and bind itself, so `--ui-port` / `--ui-host` (and the matching config keys) do not apply; the launcher prints the URL it reads back from the app's log (`~/Library/Logs/OpenChamber/main.log`). `stop` kills the process group the launcher started, so an app you opened by hand is never touched.
- **UI port** — `--ui-port`. Default 3000, or the next free port when taken (OpenChamber reassigns it and the launcher reports and records the actual port). An explicitly requested port that is already occupied is an error.
- **UI bind** — `--ui-host` (default `all`, i.e. `0.0.0.0`, reachable on LAN/ZeroTier); use `--ui-host lo` for loopback-only.
- **Passwords** — the server password comes from `OPENCODE_PASSWORD` / `OPENCODE_SERVER_PASSWORD` or a file (`--server-password-file <FILE>`), and the UI password from `OPENCHAMBER_UI_PASSWORD` or `--ui-password-file <FILE>`. Neither password is ever taken as a command-line value, so a file is the safe way to avoid exporting them. If you don't set one, the launcher uses an insecure default (`opencode` for the server, `openchamber` for the UI), **prints it, and warns** — convenient for a quick try, but set your own for anything exposed. When an already-running server is reused, the UI is given the password that server was started with rather than the current shell's.
- **Server** — `--port` / `--hostname` select the sandboxed server's bind, exactly as for `serve start`.
- **State** — uses the default `~/.config/openchamber` (override `--openchamber-data-dir`, `openchamber.data_dir`, or `SANDBOX_OPENCHAMBER_DATA_DIR`), so it shares projects, model settings, and the session list with any other OpenChamber instance on the host. `stop` targets only the instance this launcher started (by port in CLI mode, by process group in app mode), so it never touches another OpenChamber.
- **`--keep-server`** — stop the UI but leave the sandboxed server running (e.g. to later use `oc-sandbox serve attach`).

Because OpenChamber runs on the host, its own features (the integrated terminal, Project Actions git/GitHub, worktrees, preview servers) execute on the host, not in the sandbox. The sandbox bounds what the **agent** can do; it does not bound OpenChamber's own host-side tooling.

### Listing servers (`oc-sandbox list`)

`oc-sandbox list` (alias `ls`) prints one row per recorded server and OpenChamber UI for the current user. Columns: `TYPE` (`server`/`openchamber`), `WORKSPACE`, `BACKEND`, `PACKAGE`, `BIND`, `PORT`, `LINKED`, `STATUS`. Rows are linked where possible: a server with an attached UI shows `LINKED=openchamber`, and the UI row shows `LINKED=server`. Status is `running`, or `stale`/`exited` for leftovers (a recorded OpenChamber UI that no longer answers on its port is `stale`). It only reads recorded metadata, so entries started before this feature show `unknown` for the workspace. Read-only — remove entries with `oc-sandbox serve stop` / `oc-sandbox openchamber stop`.

## Runtimes

By default (`--runtime auto`) the launcher detects the platform and picks the appropriate host-native backend, falling back to Docker when needed:

| Platform | Auto priority | Notes |
|---|---|---|
| macOS | `seatbelt` | Native Seatbelt (`/usr/bin/sandbox-exec`) profile; no daemon or extra install. |
| Linux | `bwrap`, then `docker` | bwrap is preferred when it works; a clear warning explains any fallback. |
| Other Unix | `docker` | The portable fallback. |

`--runtime docker`, `--runtime bwrap`, and `--runtime seatbelt` force a specific backend. An explicit backend is validated and probed (except Docker, whose own invocation reports failures); a platform-mismatched request (`bwrap` on macOS, `seatbelt` on Linux) fails with a pointer to the native backend. If no candidate works under `auto`, the launcher exits with every candidate and its reason — it never runs the agent unsandboxed. Docker remains selectable on macOS but requires Docker Desktop; host networking there is opt-in and cannot bind host IPs, and the systemd browser service does not exist, so `seatbelt` is the intended macOS backend.

```sh
asb                                     # auto: seatbelt on macOS, bwrap→docker on Linux
asb --runtime seatbelt ~/projects/my-app
asb --runtime bwrap ~/projects/my-app
asb --runtime bwrap --read-home ~/projects/my-app   # make the whole home readable
asb --runtime docker ~/projects/my-app
```

**bwrap** runs the host's own installed toolchain inside an unprivileged [bubblewrap](https://github.com/containers/bubblewrap) sandbox — no daemon, no root, and no re-download of the tool into an image. The sandbox shows the host system toolchain read-only (`/usr`, `/bin`, ... and common per-user toolchain directories) and the workspace read-write. `$HOME` is a **persistent per-workspace layer** under `~/.local/state/ai-sandbox/runtime/bwrap/<hash>/`: the agent can write there, but the real home is untouched. The tool config/data/cache/state dirs are bind-mounted from the host on top of that layer, so they are the exception (OpenCode's state mount is controlled by `opencode.state_passthrough`). By default the real home is not readable at all; `--read-home` (or `bwrap.read_home: true`) makes it the read-only lower layer of a **per-session** writable overlay, so host tools and configs under `$HOME` are visible while writes still never reach it (apart from those explicit host mounts). Each read-home session gets its own overlay under the workspace state dir (overlayfs locks an upperdir to one mount), so concurrent sessions in the same workspace work; the layer is disk-backed, and its writes are discarded at exit. A session that captured writes is kept after exit with its path printed so you can inspect what changed; a zero-write session leaves nothing worth inspecting and its layer is removed. `ai-sandbox overlays` lists the kept layers (including pre-sessions layers) with their workspace, size, age, and status, `ai-sandbox overlays rm` removes explicitly named stale ones, and `ai-sandbox overlays prune` removes stale zero-write layers across workspaces (`--older-than <n>[mhd]` also removes older layers with content). Built-in and configured secret paths (`bwrap.deny` or `--deny`) are masked in both modes.

**Seatbelt** runs the host's own toolchain under a generated macOS Seatbelt (SBPL) profile, consumed via `/usr/bin/sandbox-exec -f`. Writes are limited to the workspace, temporary directories, the selected tool's config/data/cache directories (granted even before they exist, so first run can create them), OpenCode's state directory (`opencode.state_dir`, default `${XDG_STATE_HOME:-~/.local/state}/opencode`, for locks and prompt-input history), explicitly `:rw` mounts, and auto-detected symlink targets opted into `mounts.auto.symlinks.mode: rw` (default `ro`); everything else in the home is read-only. Reads are open (the whole home and system are visible) except a built-in secret deny list (`~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.config/gh`, `~/.netrc`, `~/.docker`) plus `seatbelt.deny` / `--deny` entries. There is no private home layer: global installs and caches (`~/.npm`, `~/.local`, ...) are read-only; use workspace-local installs or `--mount PATH:rw`. Because `HOME` is real, OpenCode's state and session database are shared with the host and other concurrent sessions; see [`docs/faq.md`](docs/faq.md#running-multiple-sessions-at-once) for the practical behavior and the per-instance `XDG_STATE_HOME` option. This is deliberately weaker read isolation than bwrap and is documented in `docs/tradeoffs.md`. See `docs/configuration.md` for `runtime`, `bwrap.*`, and `seatbelt.deny`.

The cache warm-up, the cleanup container, the per-UID `ai-agent-home` volume, and root-user mode remain Docker-only. Version pins (`CLAUDE_VERSION`, ...) do not apply under `bwrap` or `seatbelt`; the host CLI is used. `serve` and `openchamber` work under all three backends — see the `serve` section above.

bwrap requires the `bubblewrap` package and unprivileged user namespaces. On Ubuntu 24.04+ the launcher reports an actionable error if AppArmor blocks them (load the `bwrap-userns-restrict` profile or set `kernel.apparmor_restrict_unprivileged_userns=0`).

## Sandbox environment note

Each sandbox launch generates a short Markdown note plus a one-paragraph brief, and injects the brief into the selected agent's own instructions. The full note is read on demand rather than loaded into every session. Nothing in your project's `AGENTS.md`/`CLAUDE.md`, your global rules, or your tool config is edited.

- The note path is `/etc/ai-sandbox/environment.md` (Docker), `/run/ai-sandbox/environment.md` (bwrap), or the generated path (Seatbelt).
- The note states the backend, workspace, writable and read-only paths, `$HOME`/`--read-home` semantics, tool config/data/cache/state mounts, git policy, network, browser endpoint, and denied secrets. It also tells the agent to ask the human to relaunch for an extra host path instead of trying to escape.
- The brief embeds the note path and the one rule that matters immediately (writes outside the listed paths fail or are discarded; ask for `--mount` instead of escaping), so the agent can fetch the full note only when a task needs the details.
- Injection is additive and tool-native:
  - **Claude Code**: `--append-system-prompt` (brief only; user memory and `CLAUDE.md` untouched).
  - **Codex**: `-c developer_instructions=...` (brief only); if your `~/.codex/config.toml` already sets `developer_instructions`, the launcher warns and leaves yours in place instead of overriding it (the note remains at the path above).
  - **OpenCode**: an inline `instructions` entry through `OPENCODE_CONFIG_CONTENT` pointing at a generated **brief** file, not the full note; OpenCode merges config sources and unions instruction lists, so existing `AGENTS.md` files and config remain. On Seatbelt, if the host already sets `OPENCODE_CONFIG_CONTENT`, the launcher does not clobber it and warns instead.
- Interactive note and brief files are temporary and removed at exit. `serve start` keeps them in the server state dir until `serve stop`; `serve attach` reuses the running server's instructions.

## Browser automation (on the host)

The sandbox can drive a browser that runs on the host, so the user sees and can interact with it. This is a one-time, scripted setup, followed by a one-off CLI flag or a config flag:

```sh
# 1. One-time: enable the host-side Playwright MCP service (installed with the
#    package, into /usr/lib/systemd/user or ~/.local/share/systemd/user).
#    It is tied to the graphical session: starts at login (display is up),
#    stops at logout. `reenable` also migrates an older `default.target`
#    enablement; if an old install.sh copy exists under
#    ~/.local/share/systemd/user/, re-run ./install.sh or delete it first
#    (it shadows the packaged unit).
systemctl --user daemon-reload
systemctl --user reenable --now ai-sandbox-playwright
```

```sh
# 2. Per run: opt in without editing config
asb --browser ~/projects/my-app
asb --browser --browser-url http://localhost:8931/mcp ~/projects/my-app
```

```yaml
# Or persistently: per-project or user config
browser:
  enabled: true
```

When enabled, the launcher passes `PLAYWRIGHT_MCP_URL` into the sandbox and (for Claude) registers the MCP server automatically, so the agent can call `browser_navigate`, `browser_click`, `browser_snapshot`, etc. The browser window appears on the host and is only launched when the agent first drives it. The service is bound to the graphical session (`graphical-session.target`): it starts once the desktop session is up — so display detection (Wayland or X11) sees a real display — and stops at logout. If it ever starts before a display exists, the launcher exits and systemd retries until the session appears. On a host that never reaches `graphical-session.target` (headless server, bare console), the unit does not auto-start; docs/configuration.md documents the `default.target` drop-in escape hatch. See [docs/configuration.md](docs/configuration.md#browser-automation-of-a-visible-host-browser) for details.

The bundled service is Linux/systemd only. On macOS, `install.sh` skips the unit and the launcher's unreachable-endpoint hint tells you to start a Playwright MCP HTTP server manually; point `browser.mcp_url` (or `SANDBOX_BROWSER_MCP_URL`, or `--browser-url`) at it and enable browser automation as above (`--browser` for one run, `browser.enabled` persistently). `--no-browser` overrides a configured/enabled browser for one run.

## Configuration

Identity knobs can be set persistently via YAML config files instead of env vars. Two files are read, in priority order: `$WORKSPACE_DIR/.ai-sandbox.yaml` (per-project) and `${XDG_CONFIG_HOME:-~/.config}/ai-sandbox/config.yaml` (user defaults). Both are optional. Precedence per knob: env var > workspace config > user config > built-in default.

A commented template is installed at `<prefix>/share/ai-sandbox/config.example.yaml`. Copy it to get started:

```sh
mkdir -p ~/.config/ai-sandbox
cp /usr/local/share/ai-sandbox/config.example.yaml ~/.config/ai-sandbox/config.yaml
```

Requires `yq` on the host; config files are ignored (with a warning) when `yq` is missing.

See [docs/configuration.md](docs/configuration.md) for the full schema and per-knob reference: user identity, git identity, tool versions, Claude/Codex/OpenCode config/data/cache/state passthrough, proxy env passthrough, cleanup, extra and auto-detected mountpoints, browser automation, startup progress, git policy config, local-override mode, and the git wrapper policy reference.

## Shell completion

The package ships bash and zsh tab-completion for `ai-sandbox` and its aliases (`asb`, `asb-claude`, `asb-codex`, `asb-opencode`), and for `oc-sandbox` / `ocs`.

How it works: when you press Tab, your shell runs a completion function that offers the launcher's options (including the one-off git policy/identity, browser, deny, mount/cache, and tool-config overrides), the tool names after `--tool`, the preset/runtime names, and directory names for the workspace argument. For `ai-sandbox`, the offered options are `--tool`, `--help`, `--version`, `--allow-local-git`, `--git-preset`, the one-off override flags, `--runtime`, `--read-home`, `--auto-symlinks-mode`, `--mount`, and `--` (after a bare `--`, completion defers to the selected tool's own arguments); the subcommand list offers only the temporary `oc` alias. For `oc-sandbox`, it completes `serve start|stop|attach` / `openchamber start|stop` and the shared options plus the server/UI options (`--hostname`, `--port`, `--headless`, `--ui-port`, `--ui-host`, `--openchamber-bin`, `--openchamber-app`, `--openchamber-data-dir`, `--keep-server`).

Install places the completion files under `<prefix>/share`:

- **bash** — `<prefix>/share/bash-completion/completions/ai-sandbox` and `.../oc-sandbox` (plus symlinks for the aliases), loaded lazily by `bash-completion`.
- **zsh** — `<prefix>/share/zsh/site-functions/_ai-sandbox` and `_oc-sandbox`, loaded by `compinit`.

Those directories are on the default completion search path for system prefixes such as `/usr` and `/usr/local`. For a local or custom prefix (for example `~/.local`), source/add the authoritative copies from `<prefix>/share/ai-sandbox/completions`:

```sh
# bash
source <prefix>/share/ai-sandbox/completions/ai-sandbox.bash
source <prefix>/share/ai-sandbox/completions/oc-sandbox.bash
# zsh (before compinit, or re-run compinit afterwards)
fpath+=(<prefix>/share/ai-sandbox/completions)
```

## Features

- [x] **Sandboxed execution** - confines Claude Code to the target workspace, protecting the rest of your system from unintended changes
    - [x] **Workspace isolation** - only the target project directory is mounted; the rest of the host filesystem is unreachable inside the container
    - [x] **Isolated environment and cache** - packages and global tools install into a persistent container volume, never touching the host
    - [x] **Git operation policy** - a wrapper script blocks destructive git operations and history-bypass plumbing (`push`, `reset`, `filter-branch`, `filter-repo`, `config`, `commit-tree`, `update-ref`, `replace`, `fast-import`, `prune`, `symbolic-ref`, `checkout -B`, `switch -C`, `branch -f`, `worktree prune`, `worktree remove --force`, `gc --prune`) while allowing non-destructive and appending-only operations (`commit`, `add`, `status`, `log`, `fetch`, `merge`, `branch -d`, `tag -d`, `worktree remove`, etc.). Three presets gate the less-severe operations: `strict` blocks them all, `daily` (default) allows bounded working-tree discards and `commit --amend`, and `relaxed` also allows branch/tag force-delete, `stash drop`, `clean`, `rm`, and `rebase` — selected per repo (`git.policy.preset`), environment (`SANDBOX_GIT_PRESET`), or CLI (`--git-preset`), with one-off `--git-allow` / `--git-block` pattern overrides. Remote push protection is layered: the wrapper blocks `push`, and the generated system git config additionally refuses `git-receive-pack` over SSH and rewrites GitHub **push** URLs (push-only, so `clone`/`fetch` keep their real URLs).
    - [x] **Git config inheritance** - the host user's `~/.gitconfig` and `~/.config/git/` are bind-mounted read-only so Claude commits with the host user's identity
    - [x] **Sandbox information** - The agent can learn that it is in the sandbox
        - [x] Option 1: via `IS_SANDBOX=1` (Claude Code's root check for `--dangerously-skip-permissions`)
        - [x] Option 2: via tool-native instructions (a short brief points at the full note, read on demand)
        - [ ] Option 3: via skill (which exposes multiple information, including some additional hints for sandbox-host interaction)
- [x] **Transparent isolation** - the sandbox boundary is invisible to Claude Code: it sees the same user identity, credentials, paths, and Claude settings as on the host, while the rest of the system stays out of reach
    - [x] **Claude config passthrough** - the entire `~/.claude` directory (credentials, skills, settings, etc.) and `ANTHROPIC_API_KEY` are forwarded automatically
    - [x] **Host identity mirroring** - Claude Code runs as your host user (same UID, GID, username, and home path), so file ownership is consistent
    - [x] **Host time and locale** - mounts the host's `/etc/localtime` and `/etc/timezone` read-only when available and forwards non-empty `TZ`, `LANG`, `LANGUAGE`, and standard `LC_*` variables to agent containers
    - [x] **Host network access** - the container shares the host network, so host-local services are reachable from inside (e.g. a proxy at `127.0.0.1:1080`, or a network-based MCP server running on the host)
    - [x] **On-host visible browser** - optional (`browser.enabled` / `--browser`) browser automation where the browser runs on the host (visible/interactive for the user) via a Playwright MCP server, driven from inside over host networking
    - [x] **Proxy environment passthrough** - standard uppercase and lowercase proxy variables are forwarded by default, with a global or per-workspace opt-out
    - [x] **Automatic cleanup** - the container is removed on exit
    - [x] **Additional mountpoints** - Additional paths to mount into the container
        - [x] Manual list (`mounts.extra`, or a repeatable `--mount SPEC` on the CLI; read-only by default, `:rw` to allow writes, e.g. CC Switch's own settings directory; map entries set the destination, mode, per-mount symlink scan depth, and discovered-target mode)
        - [x] Automatic-sensing for known cases: linked git worktree / submodule git-dir and its common git dir (objects/refs) (`mounts.auto.git_worktree`) and config-dir, workspace, or extra-mount symlinks that point outside their mounted roots (`mounts.auto.symlinks`; targets read-only by default, `--auto-symlinks-mode rw`, `mounts.auto.symlinks.mode: rw`, or per-mount `symlinks_mode: rw` opts into writes)
        - [x] Language/package-manager caches (`mounts.language_caches`, on by default): npm, Yarn, pnpm, pip, uv, Poetry, Cargo, Go, Gradle, Maven, Composer, Bundler, pre-commit, Deno, Bun, Playwright, node-gyp, NuGet, and Cypress
        - [x] Android development tooling (`mounts.android`, on by default): the SDK/NDK (from `ANDROID_HOME`/`ANDROID_SDK_ROOT` or standard locations) plus `~/.android`, the whole Gradle user home, the Kotlin/Native cache, and the emulator console auth token (`~/.emulator_console_auth_token`, so `adb emu` works from inside); on macOS it also grants the emulator temp dir. The launcher exports the SDK/NDK environment too
        - [x] Whole XDG cache root (`mounts.xdg_cache`, off by default): share `${XDG_CACHE_HOME:-~/.cache}` as a separate, broader switch
        - [ ] General intelligent-sensing beyond those cases
    - [x] **Safe passthrough** - manually mount arbitrary host paths (`mounts.extra` / `--mount`), share language/package caches (`mounts.language_caches`, on by default) and Android tooling (`mounts.android`, on by default), and optionally share the whole XDG cache root (`mounts.xdg_cache`)
- [x] **Parallel sessions** - each invocation runs as an independent one-shot container, so multiple sandboxed sessions can run concurrently
- [x] **Startup progress** - a self-erasing spinner covers numbered preparation steps (tool/version, mounts, git protection, optional browser check, optional package warm-up); the warm-up uses a short elapsed-time line and shows its Docker/npm diagnostics only if it fails; disable with `progress.enabled: false` / `SANDBOX_PROGRESS=false`
- [x] **Pinnable Claude version** - set `CLAUDE_VERSION` to lock a specific Claude Code release inside the container
- [x] **Automated tests** - host-side test suites cover the launcher, config resolution, the git wrappers, and the host browser-service wrapper
    - [x] **Launcher and profile tests** - argument parsing, tool selection, version detection, profile configuration, exact argument passthrough, and startup progress
    - [x] **Configuration tests** - YAML validation and env > workspace > user > default resolution
    - [x] **Git wrapper tests** - destructive-operation policy enforcement and argument parsing
    - [x] **Git SSH wrapper tests** - read-only SSH transports (`git-upload-pack`, `git-upload-archive`) pass through; `git-receive-pack` pushes are refused
    - [x] **Browser MCP tests** - MCP handshake smoke test against the default browser MCP URL, plus unit tests for the host-side `playwright-mcp` wrapper (browser probing/selection, generated config, Wayland/headless handling)
    - [ ] **Docker-backed runtime tests** - end-to-end verification inside real containers
- [x] **Customization** - set preferences through config files (with docs and examples) or one-off CLI overrides
    - [x] **Config foundation** - YAML config loading (`yq`), env > workspace > user > default precedence, identity knobs (`sandbox_uid`/`gid`/`username`/`home`); CLI overrides for common one-off changes (git rules/identity, browser, deny paths, mounts/caches, tool-config passthrough, OpenChamber paths)
    - [ ] All isolation designs should be customizable
    - [x] **Git policy** - preset selector (`git.policy.preset`: `strict`/`daily`/`relaxed`) plus regex-based allow/block lists (`git.policy.allow` / `git.policy.block`, or repeatable `--git-allow` / `--git-block`) that patch the wrapper policy
    - [x] **Git config** - per-sandbox identity override (`git.identity.name`/`email` or `--git-identity-name`/`--git-identity-email`) and host config passthrough toggle (`git.host_config_passthrough` or `--no-git-host-config`)
    - [x] **Claude version** - pin Claude Code version via `claude.version`
    - [x] **Claude config passthrough** - toggle `~/.claude` mount via `claude.config_passthrough` or `--no-claude-config`
    - [x] **Cleanup** - toggle cleanup container via `sandbox.cleanup`
    - [x] **Additional paths** - mount arbitrary host paths via `mounts.extra` (or a repeatable `--mount SPEC` flag) with per-mount destination, mode, symlink scan depth, and discovered-target mode, and auto-detect a linked worktree's git-dir + common git dir and out-of-tree config/workspace/extra-mount symlinks via `mounts.auto` (symlink targets read-only by default, opt-in `rw` globally or per mount); one-off `--no-mounts`, `--no-language-caches`, `--no-android`, `--xdg-cache`/`--no-xdg-cache`, `--no-git-worktree`, and `--no-auto-symlinks` switches
    - [x] **Package caches** - share host language/package-manager caches (npm, pip, Cargo, Go, Gradle, Maven, ...) by default with `mounts.language_caches`; `mode: ro` reuses without writes and `enabled: false` / `--no-language-caches` keeps them separate
    - [x] **XDG cache root** - optionally share the whole `~/.cache` with `mounts.xdg_cache` (off by default, since it covers non-package tool caches too); `--xdg-cache` / `--no-xdg-cache` for one run
- [x] **Alternative Claude config and env** - use dedicated Claude config paths, disable config passthrough, or authenticate with `ANTHROPIC_API_KEY`
- [ ] **Network isolation** - container has its own network, isolated from the host
- [x] **More tools** - first-class Claude Code, Codex CLI, and OpenCode profiles
    - [x] **Codex version** - pin Codex CLI via `CODEX_VERSION` or `codex.version`
    - [x] **OpenCode version** - pin OpenCode via `OPENCODE_VERSION` or `opencode.version`
    - [x] **Stable tool versions** - each tool's own auto-update/update check is disabled inside the sandbox, and Codex 0.156+ runs with `--no-daemon`, so the pinned/mirrored version is what runs and its background daemon cannot outlive the session
    - [x] **Shared OpenCode state** - config, data, cache, and state (locks, prompt-input history, model preference, TUI tabs) pass through to the host by default, so concurrent sessions and the host behave as one OpenCode; `opencode.state_passthrough: false` restores bwrap/Docker isolation
    - [x] **Sandbox self-description** - every launch generates an environment note plus a short brief; the brief goes through Claude's appended system prompt, Codex's developer instructions, or OpenCode's instruction files (a generated brief file), so the full note is read on demand, without editing project/global agent rules
    - [x] **OpenChamber UI** - `oc-sandbox openchamber start|stop` starts the sandboxed OpenCode server plus the host-side OpenChamber web UI attached to it in one command; shares the host's `~/.config/openchamber`, and takes the UI password from `OPENCHAMBER_UI_PASSWORD` (an insecure default is printed and warned about when unset)
    - [ ] Additional built-in coding agents
- [x] **Rename** - named `ai-sandbox`, with the short alias `asb` and per-tool entrypoints `asb-claude` / `asb-codex` / `asb-opencode` (symlinks; the launcher auto-detects the tool from the invoked name. An explicit `--tool` still wins)
- [x] **Split server/UI into `oc-sandbox`** - the OpenCode server and OpenChamber UI live in a separate `oc-sandbox` command (short alias `ocs`) built on a shared `share/ai-sandbox/lib/` engine; `ai-sandbox` stays interactive-only and forwards the old `serve`/`openchamber`/`oc` subcommands
- [x] **Published website** - a Starlight site with English and Chinese landing pages and quick starts, English reference pages generated from `docs/`, and a Simplified Chinese quick start, deployed to GitHub Pages
- [x] **More runtimes** - platform-aware `auto` selection across Docker, `bwrap`, and macOS `seatbelt`
    - [x] **bwrap backend** - runs the host's own installed toolchain (no image re-download) inside an unprivileged user-namespace sandbox: a read-only system allowlist, the workspace read-write, and a persistent per-workspace home layer so the real `$HOME` is never modified
    - [x] **Layered home** - writes under `$HOME` go to a per-workspace layer under the XDG state dir; the whole real home is readable only with `--read-home`, which overlays it with a separate per-session writable layer
    - [x] **macOS Seatbelt backend** - runs the host's own toolchain under a generated `/usr/bin/sandbox-exec` profile: workspace/temp/tool-config writes allowed, everything else in the home read-only, reads open except a configurable secret deny list; full `serve`/`openchamber` parity
    - [ ] Network isolation remains future work (see `docs/tradeoffs.md`)

## TODO

Open items, mostly around the optional host-browser service (`browser.enabled`):

- **No browser auth/session isolation.** The Playwright MCP server binds to `127.0.0.1`, and the sandbox shares the host network, so *any* sandboxed agent can reach `http://localhost:8931/mcp` and get full control of the browser — including the user's logged-in sites (it intentionally drives the real profile). This is a trust boundary worth hardening for untrusted agents.
- **One shared browser instance across concurrent sessions.** The service holds a single browser; parallel `ai-sandbox` sessions all drive it, so pages/tabs from different agents collide. The `--isolated` option of the MCP server is not wired in.
- **Codex / OpenCode get no automatic MCP registration.** Only Claude is wired up with `--mcp-config`; for Codex/OpenCode the remote server must be registered manually. So `browser.enabled` is effectively Claude-only as shipped.

Already addressed: system-browser/Playwright version-mismatch (auto-installs Playwright's own chromium as a fallback) and the old hardcoded X11 `:0` fallback (Wayland is auto-detected; with no display at all the launcher exits so systemd retries after the graphical session is up).

## Testing

Automated tests live in `tests/`. Run all tests from the repo root:

```sh
bash tests/run-all.sh
```

Each subdirectory of `tests/` contains a `test.sh` script for one component. The runner discovers and executes all of them. Tests run on the host (no Docker required) - the git wrapper tests use a stubbed real git binary, and the browser-mcp suite's handshake smoke test is skipped when the host-side browser service is not running.

## Further reading

- [docs/configuration.md](docs/configuration.md) - full configuration reference: schema, all knobs, git policy
- [docs/faq.md](docs/faq.md) - user-facing questions: running multiple sessions, shared OpenCode state
- [docs/architecture.md](docs/architecture.md) - architecture, volumes, security model
- [docs/tradeoffs.md](docs/tradeoffs.md) - design decisions: privilege dropping, network isolation, and alternatives
- [docs/development.md](docs/development.md) - invariants, resolution logic, PKGBUILD notes, test checklist
