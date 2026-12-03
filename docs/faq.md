# FAQ

## Running multiple sessions at once

Yes. You can start several sandboxes concurrently, including OpenCode in different workspaces. Each session writes its own workspace, and OpenCode v2 gives each TUI a private server, so concurrent sessions do not fight over a fixed port.

What they share depends on the backend:

- **Config, data, and cache** (config files, the session database, auth, plugins) are shared host paths under every backend. Sessions started in one sandbox therefore appear in the others, and the same model credentials are used.
- **OpenCode state** (locks, prompt history, model preference, service metadata):
  - `bwrap` keeps it in a per-workspace home layer, so it is isolated per workspace.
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

## Does the sandbox share package caches with the host?

Yes, by default. Besides the selected tool's own cache (OpenCode's `~/.cache/opencode`), `mounts.language_caches` mounts a curated catalog of well-known host package caches (npm's `~/.npm`, pip/uv/Poetry caches (uv stays XDG-style at `${XDG_CACHE_HOME:-~/.cache}/uv` even on macOS), Cargo's registry/git caches, Go's module/build caches, Gradle, Maven, Composer, Bundler, Playwright browsers, and more), so installs in the sandbox reuse the host's downloads. The default `mounts.language_caches.mode: rw` lets sandbox installs update the host cache; `ro` reuses existing entries without writes. Only directories that already exist on the host are mounted.

The catalog is deliberately limited to package/language downloads. If you want every tool's cache, enable the separate, broader `mounts.xdg_cache`, which mounts `${XDG_CACHE_HOME:-~/.cache}` as a whole (off by default).

Because the cache is host state, concurrent sandboxes share it, and a sandbox can add to or corrupt it. Use `mode: ro`, or `mounts.language_caches.enabled: false` / `mounts.xdg_cache.enabled: false` (or `SANDBOX_LANGUAGE_CACHES_ENABLED=false` / `SANDBOX_XDG_CACHE_ENABLED=false`) to keep the sandbox's caches separate. `mounts.enabled: false` disables cache passthrough along with every other mount. A custom cache location (for example one set with `NPM_CONFIG_CACHE`) is not auto-detected; add it with `mounts.extra` (or share the whole XDG root).

## Does the sandbox see my Android SDK and AVDs?

Yes, by default. `mounts.android` locates the SDK from `ANDROID_HOME`, `ANDROID_SDK_ROOT`, the Android Studio defaults (`~/Android/Sdk`, or `~/Library/Android/sdk` on macOS), or the common system locations (`/opt/android-sdk`, `/usr/lib/android-sdk`), mounts the SDK and a separately installed NDK at their host paths, and exports `ANDROID_HOME`/`ANDROID_SDK_ROOT` and `ANDROID_NDK_HOME`/`ANDROID_NDK_ROOT` inside the sandbox. It also shares `~/.android` (AVDs, debug keystore, adb keys), `~/.konan`, and the **entire Gradle user home** (`~/.gradle`), including its caches, wrapper distributions, native libraries, daemon/worker state, toolchain JDKs, notifications, and temp files. On Docker/bwrap, when `mounts.language_caches` is enabled, its nested Gradle cache mount keeps its own mode. On Docker/bwrap only existing directories are mounted. On macOS, Seatbelt grants writes instead of mounts: when Android tooling is detected it grants the whole `~/.gradle` user home (including the caches) and the emulator's `~/Library/Caches/TemporaryItems` staging dir, so missing dirs can be created on first use.

The default `mode: rw` lets Gradle/`sdkmanager` update the shared SDK and tooling; set `mounts.android.mode: ro` (or `SANDBOX_ANDROID_MODE=ro`) to reuse the host installation without writes, or `mounts.android.enabled: false` (or `SANDBOX_ANDROID_ENABLED=false`) to keep it out of the sandbox. The emulator and USB devices are not available inside Docker/bwrap (no `/dev/kvm` or USB passthrough); run them on the host, or use the host-native Seatbelt runtime on macOS.

