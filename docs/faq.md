# FAQ

## Running multiple sessions at once

Yes. You can start several sandboxes concurrently, including OpenCode in different workspaces. Each session writes its own workspace, and OpenCode v2 gives each TUI a private server, so concurrent sessions do not fight over a fixed port.

What they share depends on the backend:

- **Config, data, and cache** (config files, the session database, auth, plugins) are shared host paths under every backend. Sessions started in one sandbox therefore appear in the others, and the same model credentials are used.
- **OpenCode state** (locks, prompt history, model preference, service metadata):
  - `bwrap` keeps it in a per-workspace home layer, so it is isolated per workspace. With `--read-home`, each session gets its own writable layer over the real home, so state is isolated per session and discarded at exit (see below).
  - `docker` keeps it in the shared per-UID `ai-agent-home` volume.
  - `seatbelt` uses the real `~/.local/state/opencode`, shared with the host OpenCode and every concurrent Seatbelt session.

Sharing is safe rather than a corruption risk: OpenCode uses per-key file locks with a heartbeat and stale recovery, and its SQLite session database uses WAL with a `busy_timeout`. Practical caveats:

- Where OpenCode state is shared (Docker and Seatbelt), sessions and prompt history are shared, and changing the model in one session changes it for the others.
- If one process hangs while holding a global lock, another can wait up to about 5 minutes. A lock left by a killed process is reclaimed after 60 seconds.
- Under Seatbelt, reads are open, so one sandbox can read another sandbox's workspace, and one agent's edits to shared config or cache affect the others.
- Two sessions editing the same file (or a shared `:rw` mount) still conflict logically: the last write wins.

The mechanics — state layout, lock keys, timeouts, and database behavior — are in [architecture.md](architecture.md#opencode-shared-state).

### Isolating OpenCode state per session

On Seatbelt, you can scope the lock/history state to one session by pre-creating a state directory and setting `XDG_STATE_HOME` for that launch:

```sh
state=~/.local/state/ai-sandbox/seatbelt/my-project
mkdir -p "$state"                       # must exist before the sandbox starts
XDG_STATE_HOME="$state" asb --tool opencode ~/code/my-project
```

This isolates `locks/`, `prompt-history.jsonl`, `model.json`, and service metadata. The session database, config, cache, and auth remain shared. `XDG_STATE_HOME` also relocates ai-sandbox's own per-user state for that launch (serve records, bwrap's home layer). Use `bwrap` when you need per-workspace state isolation.

`bwrap --read-home` is already concurrency-safe: every read-home session overlays the real home with its own writable layer (overlayfs allows only one live mount per upperdir), so concurrent sessions in one workspace coexist. That layer is temporary: its writes are discarded when the session exits. For inspection it lives under the workspace state dir (`~/.local/state/ai-sandbox/runtime/bwrap/<hash>/sessions/`, disk-backed) and the launcher prints its path on exit, so you can see the `$HOME` writes that were discarded (`find <dir>/home`; char-device `0:0` entries are deletions). Run `ai-sandbox overlays` to list the kept layers with their workspace, size, age, and status; it also finds the historical `XDG_RUNTIME_DIR`/`TMPDIR` and pre-sessions layouts. Remove a stale layer with `ai-sandbox overlays rm <path>` (or `rm --legacy` for a persistent workspace home layer); do not modify or delete the raw layer from inside a session. Use bwrap without `--read-home` when other writes need to persist, or `--mount PATH:rw` for specific host paths.


On some kernels/filesystems overlayfs rejects a lower directory that contains nested mount points (`EINVAL`). A `$HOME` with bind-mounted subdirectories (for example the home of an already-sandboxed session, with its tool/config cache binds) can hit this; run `--read-home` from a normal host shell, or use Docker, if the launch fails with `Invalid argument`.

## Does the sandbox share package caches with the host?

Yes, by default. Besides the selected tool's own cache (OpenCode's `~/.cache/opencode`), `mounts.language_caches` mounts a curated catalog of well-known host package caches (npm's `~/.npm`, pip/uv/Poetry caches (uv stays XDG-style at `${XDG_CACHE_HOME:-~/.cache}/uv` even on macOS), Cargo's registry/git caches, Go's module/build caches, Gradle, Maven, Composer, Bundler, Playwright browsers, and more), so installs in the sandbox reuse the host's downloads. The default `mounts.language_caches.mode: rw` lets sandbox installs update the host cache; `ro` reuses existing entries without writes. Only directories that already exist on the host are mounted.

The catalog is deliberately limited to package/language downloads. If you want every tool's cache, enable the separate, broader `mounts.xdg_cache`, which mounts `${XDG_CACHE_HOME:-~/.cache}` as a whole (off by default).

Because the cache is host state, concurrent sandboxes share it, and a sandbox can add to or corrupt it. Use `mode: ro`, or `mounts.language_caches.enabled: false` / `mounts.xdg_cache.enabled: false` (or `SANDBOX_LANGUAGE_CACHES_ENABLED=false` / `SANDBOX_XDG_CACHE_ENABLED=false`) to keep the sandbox's caches separate. `mounts.enabled: false` disables cache passthrough along with every other mount. A custom cache location (for example one set with `NPM_CONFIG_CACHE`) is not auto-detected; add it with `mounts.extra` (or share the whole XDG root).