# FAQ

## Running multiple sessions at once

Yes. You can start several sandboxes concurrently, including OpenCode in different workspaces. Each session writes its own workspace, and OpenCode v2 gives each TUI a private server, so concurrent sessions do not fight over a fixed port.

What they share depends on the backend:

- **Config, data, cache, and state** (config files, the session database and auth, plugins, locks, prompt-input history, model preference, TUI tabs) are shared host paths by default under every backend. Sessions started in one sandbox therefore appear in the others, the same model credentials are used, and a model change or recalled prompt is visible everywhere.
- **State with `opencode.state_passthrough: false`**:
  - `bwrap` keeps it in the per-workspace home layer, so it is isolated per workspace. With `--read-home`, each session gets its own writable layer over the real home, so state is isolated per session and discarded at exit (see below).
  - `docker` keeps it in the shared per-UID `ai-agent-home` volume.
  - `seatbelt` has no mount and always uses the real `~/.local/state/opencode`, shared with the host OpenCode and every concurrent Seatbelt session; the toggle has no effect there.

Sharing is safe rather than a corruption risk: OpenCode uses per-key file locks with a heartbeat and stale recovery, and its SQLite session database uses WAL with a `busy_timeout`. Practical caveats:

- Where OpenCode state is shared (all backends by default), the model preference and prompt-input history are shared, and changing the model in one session changes it for the others. Prompt-input history is the TUI's recall list (the text of prompts you submitted), not the chat transcripts, which live in the data directory.
- If one process hangs while holding a global lock, another can wait up to about 5 minutes. A lock left by a killed process is reclaimed after 60 seconds.
- Under Seatbelt, reads are open, so one sandbox can read another sandbox's workspace, and one agent's edits to shared config or cache affect the others.
- Two sessions editing the same file (or a shared `:rw` mount) still conflict logically: the last write wins.

The mechanics — state layout, lock keys, timeouts, and database behavior — are in [architecture.md](architecture.md#opencode-shared-state).

### Isolating OpenCode state per session

You can scope the lock/history state to one launch by pre-creating a state directory and setting `XDG_STATE_HOME`:

```sh
state=~/.local/state/ai-sandbox/opencode/my-project
mkdir -p "$state/opencode"              # must exist before the sandbox starts
XDG_STATE_HOME="$state" asb --tool opencode ~/code/my-project
```

This isolates `locks/`, `prompt-history.jsonl`, `model.json`, and service metadata. The session database, config, cache, and auth remain shared. With `state_passthrough` on (the default) the state mount source follows `XDG_STATE_HOME` on bwrap/docker, and Seatbelt inherits it directly. `XDG_STATE_HOME` also relocates ai-sandbox's own per-user state for that launch (serve records, bwrap's home layer). For a coarser split, `opencode.state_passthrough: false` keeps bwrap state in the per-workspace layer and Docker state in its volume; Seatbelt ignores it.

`bwrap --read-home` is already concurrency-safe: every read-home session overlays the real home with its own writable layer (overlayfs allows only one live mount per upperdir), so concurrent sessions in one workspace coexist. That layer is temporary: its writes are discarded when the session exits. A session that captured `$HOME` writes leaves its layer under the workspace state dir (`~/.local/state/ai-sandbox/runtime/bwrap/<hash>/sessions/`, disk-backed) and the launcher prints its path on exit, so you can see the writes that were discarded (`find <dir>/home`; char-device `0:0` entries are deletions; the explicitly shared OpenCode state is not in it); a session that wrote nothing leaves an empty layer, which is removed at exit. Run `ai-sandbox overlays` to list the kept layers with their workspace, size, age, and status; it also finds pre-sessions layers. `ai-sandbox overlays prune` removes stale zero-write layers (add `--older-than 7d` to remove older layers with content, or `--older-than 7d --empty` to keep the empty-only rule), and `ai-sandbox overlays rm <path>` removes explicitly named stale layers (or `rm --legacy` a persistent workspace home layer); do not modify or delete the raw layer from inside a session. The OpenCode state directory is the exception — its mount is applied after the overlay, so it persists on the host — unless `opencode.state_passthrough: false`, in which case state stays in the discarded overlay. Use bwrap without `--read-home` when other writes need to persist, or `--mount PATH:rw` for specific host paths.

On some kernels/filesystems overlayfs rejects a lower directory that contains nested mount points (`EINVAL`). A `$HOME` with bind-mounted subdirectories (for example the home of an already-sandboxed session, with its tool/config cache binds) can hit this; run `--read-home` from a normal host shell, or use Docker, if the launch fails with `Invalid argument`.

## Do the sandboxed tools update themselves?

No. Claude Code receives `DISABLE_AUTOUPDATER=1`, OpenCode receives `OPENCODE_DISABLE_AUTOUPDATE=true`, and Codex 0.156+ receives `--no-daemon -c check_for_update_on_startup=false`. This keeps the version resolved at launch (host mirror or explicit pin) fixed for the session, and keeps Codex's shared background server and its self-updater from outliving the sandbox. Codex releases older than 0.156 do not have `--no-daemon`, so those launches keep their original arguments instead of failing to start.

## Does the sandbox share package caches with the host?

Yes, by default. Besides the selected tool's own cache (OpenCode's `~/.cache/opencode`), `mounts.language_caches` mounts a curated catalog of well-known host package caches (npm's `~/.npm`, pip/uv/Poetry caches (uv stays XDG-style at `${XDG_CACHE_HOME:-~/.cache}/uv` even on macOS), Cargo's registry/git caches, Go's module/build caches, Gradle, Maven, Composer, Bundler, Playwright browsers, and more), so installs in the sandbox reuse the host's downloads. The default `mounts.language_caches.mode: rw` lets sandbox installs update the host cache; `ro` reuses existing entries without writes. Only directories that already exist on the host are mounted.

The catalog is deliberately limited to package/language downloads. If you want every tool's cache, enable the separate, broader `mounts.xdg_cache`, which mounts `${XDG_CACHE_HOME:-~/.cache}` as a whole (off by default).

Because the cache is host state, concurrent sandboxes share it, and a sandbox can add to or corrupt it. Use `mode: ro`, or `mounts.language_caches.enabled: false` / `mounts.xdg_cache.enabled: false` (or `SANDBOX_LANGUAGE_CACHES_ENABLED=false` / `SANDBOX_XDG_CACHE_ENABLED=false`) to keep the sandbox's caches separate. `mounts.enabled: false` disables cache passthrough along with every other mount. A custom cache location (for example one set with `NPM_CONFIG_CACHE`) is not auto-detected; add it with `mounts.extra` (or share the whole XDG root).

## Can auto-detected symlink targets be writable?

By default they are mounted read-only. To make every target discovered by the config-dir, workspace, or extra-mount symlink scans writable without listing each path, set the mode in your user or workspace config:

```yaml
mounts:
  auto:
    symlinks:
      config: true
      workspace: 3
      mode: rw
```

For one invocation, pass `--auto-symlinks-mode rw` (supported by both `ai-sandbox` and `oc-sandbox`; it overrides `SANDBOX_AUTO_SYMLINKS_MODE=rw` and the config file). To allow writes only for targets discovered under one `mounts.extra` host directory, set `symlinks_mode: rw` on that map entry (or append `,symlinks_mode=rw` to its spec / `--mount` argument); a per-mount value overrides the global mode in either direction. Invalid modes warn and fall back to `ro` (an invalid `--auto-symlinks-mode` CLI value is rejected).

`rw` lets the sandbox modify the linked files/folders, so prefer mounting a shared parent directory `:rw` if the links all point into one tree. On macOS/Seatbelt an `rw` target becomes a Seatbelt write grant; built-in secret denies and `seatbelt.deny` still take precedence. Explicit `--mount …:rw` entries are applied after auto-detected mounts and override an individual target.

## Does the agent know it is running in a sandbox? Does this edit my AGENTS.md?

Yes to the first, no to the second. Every launch generates a short environment note plus a one-paragraph brief, and gives the agent the brief through the tool's own instruction channel. The full note is read on demand, not loaded into every session:

- The note path is `/etc/ai-sandbox/environment.md` (Docker), `/run/ai-sandbox/environment.md` (bwrap), or the generated path (Seatbelt).
- The brief embeds that path, summarizes the one rule that matters immediately (writes outside the listed paths fail or are discarded; ask for `--mount` instead of escaping), and lets the agent fetch the full note only when a task needs the details.
- Claude Code receives the brief through `--append-system-prompt`, Codex through `-c developer_instructions=...`, and OpenCode through an inline `instructions` entry (`OPENCODE_CONFIG_CONTENT`) pointing at a generated brief file, not the full note. OpenCode merges config sources and unions instruction lists, so your `AGENTS.md`/global rules remain.
- Your project/global `AGENTS.md`, `CLAUDE.md`, and tool config are not modified.

Caveats: if you already define `developer_instructions` in `~/.codex/config.toml`, the launcher warns and leaves yours in place rather than overriding it; the note remains at the path above. On Seatbelt, a host `OPENCODE_CONFIG_CONTENT` is preserved and the brief is not injected (also warned). Interactive note/brief files are temporary; `serve` keeps them until `serve stop`. The note is a discovery aid; the actual boundary is the sandbox's mounts/policy.

## Does the sandbox see my Android SDK and AVDs?

Yes, by default. `mounts.android` locates the SDK from `ANDROID_HOME`, `ANDROID_SDK_ROOT`, the Android Studio defaults (`~/Android/Sdk`, or `~/Library/Android/sdk` on macOS), or the common system locations (`/opt/android-sdk`, `/usr/lib/android-sdk`), mounts the SDK and a separately installed NDK at their host paths, and exports `ANDROID_HOME`/`ANDROID_SDK_ROOT` and `ANDROID_NDK_HOME`/`ANDROID_NDK_ROOT` inside the sandbox. It also shares `~/.android` (AVDs, debug keystore, adb keys), `~/.gradle/wrapper/dists`, and `~/.konan`. Only existing directories are mounted.

It also shares the emulator console auth token, `~/.emulator_console_auth_token` (a file, mounted when it exists). The running emulator reads the token from your home, and `adb emu …` reads the same name from the sandbox's `$HOME`; without the passthrough a sandboxed `adb emu kill`, `adb emu geo fix`, or `adb emu avd name` sends no `auth` command and the emulator answers `KO: missing authentication token`. Sharing the one file makes console commands work from inside the sandbox. Only that file is shared — never the rest of your home — and it appears automatically the first time the emulator starts.

The default `mode: rw` lets Gradle/`sdkmanager` update the shared SDK and tooling; set `mounts.android.mode: ro` (or `SANDBOX_ANDROID_MODE=ro`) to reuse the host installation without writes, or `mounts.android.enabled: false` (or `SANDBOX_ANDROID_ENABLED=false`) to keep it out of the sandbox. The emulator and USB devices are not available inside Docker/bwrap (no `/dev/kvm` or USB passthrough); run them on the host, or use the host-native Seatbelt runtime on macOS.
