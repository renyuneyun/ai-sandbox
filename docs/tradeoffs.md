# Design tradeoffs

This document records decisions where multiple reasonable options existed. The goal is to make it easy to revisit these choices if requirements change.

## Privilege dropping: `runuser` vs `gosu`

The container entrypoint runs as root so it can create the target user/group and write `/etc/gitconfig`. Before exec-ing Claude Code, it must drop to the target user so that files created inside the container are owned by the host user.

### `gosu` (not chosen)

[gosu](https://github.com/tianon/gosu) is the most widely recommended Docker pattern for privilege dropping. It is a minimal C binary that calls `setuid`/`setgid`/`initgroups` then exec-s the target command — no PAM, no shell overhead.

**Why not used:** It is not present in the base `node:22-bookworm` image and must either be installed at image build time (requires a custom `Dockerfile`) or at entrypoint startup (`apt-get install gosu` on every cold start). Neither is attractive for a project that intentionally avoids a custom image.

### `runuser` (chosen)

`runuser` is part of `util-linux`, which is a mandatory base package on Debian and is therefore always present in `node:22-bookworm`. It is purpose-built for running commands as another user without authentication, automatically initialises supplementary groups from `/etc/group`, and does not require PAM authentication (unlike `su`).

**Trade-off:** `runuser` requires the username to exist in `/etc/passwd`. This is guaranteed here because `useradd` always runs before `runuser` in the entrypoint.

### `setpriv` (considered but not chosen)

`setpriv` (also in `util-linux`) operates at a lower level: it sets Linux UIDs/GIDs and adjusts capabilities, then exec-s the command. It takes numeric IDs rather than a username, which works but is less readable. `--init-groups` must be passed explicitly to initialise supplementary groups. It is the right tool when fine-grained capability manipulation is needed; for simply "run as this user" `runuser` expresses intent more directly.

---

## Network isolation: host mode vs bridge

### Current status: `network_mode: host`

The container shares the host's network namespace. This means it has unrestricted outbound access and can reach host-local services (e.g. a proxy at `127.0.0.1:7890`) without bridge or address translation configuration.

Reachability is separate from proxy selection: host networking does not copy the host's proxy environment or force traffic through a proxy. By default the launcher forwards non-empty uppercase and lowercase `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, and `NO_PROXY` variables. Users can disable this with `proxy.env_passthrough: false` or `SANDBOX_PROXY_ENV_PASSTHROUGH=false`, particularly when proxy URLs contain credentials that should not enter the container.

**Why chosen:** Simplicity. Getting Claude Code's MCP servers, npm installs, and user proxies to work through a custom network configuration adds friction that was not worth addressing before filesystem sandboxing was settled.

### Future options

If network isolation becomes a goal, the main approaches are:

**Custom bridge network with egress rules**
Create a named Docker network and add `iptables`/`nftables` rules on the host to restrict what the container can reach. Allows precise whitelisting (e.g. Anthropic's API endpoints only). Requires host-level firewall management, which makes the tool harder to install and less portable.

**No network (`network_mode: none`)**
Completely disables networking. Claude Code itself would not function (it needs to reach the Anthropic API), so this is only viable if an HTTP proxy sidecar is added to the compose stack.

**Internal network + proxy sidecar**
Run a filtering HTTP proxy (e.g. Squid, mitmproxy) as a second compose service on a shared internal network. The `ai-agent` container has no direct internet access; all traffic is forced through the proxy, which can enforce allowlists. Most flexible option but significantly more complex to set up and maintain.

**User-namespace remapping**
Not strictly network isolation, but `--userns-remap` at the Docker daemon level limits what a container process can do on the host even if it escapes. Orthogonal to network restrictions; requires daemon configuration and is not per-container.

The current `network_mode: host` approach should be revisited if:
- A requirement emerges to prevent Claude Code from making arbitrary outbound connections.
- A user proxy setup makes host networking problematic (e.g. conflicting port bindings).
- The project moves toward a stricter security model after filesystem sandboxing matures.

---

## Git operation policy: wrapper script vs git aliases vs hooks

### Wrapper script (chosen)

A bash wrapper at `/usr/local/bin/git` (bind-mounted from `share/ai-sandbox/git-wrapper`) intercepts every `git` invocation. It parses argv, applies a blocklist of destructive subcommands plus flag-level checks, then `exec`s `/usr/bin/git` for allowed commands.

**Why chosen:** Handles flag-level checks naturally (`git commit --amend` blocked while `git commit -m` allowed). Centralised, inspectable, works for all users. Cannot be overridden by user git config.

**Trade-off:** Soft barrier — calling `/usr/bin/git` by absolute path bypasses it. See "Soft barrier vs hard barrier" below.

### Git aliases via `git config --system` (not chosen)

Alias `push`, `reset`, etc. to commands that fail.

**Why not used:** Aliases are bypassable via `git -c alias.push=push push`. Cannot express flag-level checks (`commit --amend` is not a separate alias from `commit`). Does not cover all destructive ops.

### Per-repo git hooks (not chosen)

Install `pre-commit`, `post-rewrite`, etc. in each repo's `.git/hooks`.

**Why not used:** Per-repo (Claude would need to init them). `--no-verify` bypasses most hooks. Does not cover `reset --hard`, `clean`, etc.

---

## Soft barrier vs hard barrier for git operations

### Current: soft barrier (wrapper script)

The wrapper at `/usr/local/bin/git` intercepts `git` invocations. Claude (or any process) can bypass it by calling `/usr/bin/git` directly.

**Why acceptable:** The threat model is accidental damage by Claude, not adversarial bypass. Claude uses `git <subcommand>` — it does not call `/usr/bin/git` by absolute path in normal operation. The existing push protection (system git config) has the same soft-barrier property (user config can override system config).

### Hard barrier options (not implemented)

- `chmod 700 /usr/bin/git` + setuid wrapper binary: blocks non-root access to real git. Requires a compiled setuid binary (setuid scripts don't work on Linux). Significant complexity.
- AppArmor/SELinux profile: restricts which binaries can execute git. Requires host-level MAC configuration, harms portability.
- Custom git binary with built-in restrictions: requires building git from source, ongoing maintenance.

Hard barriers are out of scope for the non-adversarial threat model. If the threat model changes (e.g. running untrusted Claude plugins), revisit.

---

## Browser automation: on-host remote MCP vs in-sandbox browser

### On-host Playwright MCP server (chosen)

A resident systemd user service runs the `playwright-mcp` package on the host, bound to `127.0.0.1`, exposing HTTP at `/mcp`. The agent (inside the container) reaches it through `network_mode: host` and drives a browser that is created and shown on the host.

**Why chosen:** The browser is user-visible and interactive by default, which is the main goal. There is no browser (or large Playwright browser cache) inside the container, so the sandbox's blast radius does not gain a networking surface beyond the MCP endpoint. The MCP server provides high-level agent-friendly tools (`browser_navigate`, `browser_click`, `browser_snapshot`) rather than raw CDP.

**Trade-offs:**
- The MCP port is reachable by any process in the container (host networking). Mitigations: bound to `127.0.0.1` only, and the agent already has the same trust boundary as the documented host proxy passthrough. Not an adversarial boundary.
- The service is a resident process, though the expensive resource (the browser) is still launched only on demand. True socket activation was considered but rejected: `playwright-mcp`'s HTTP transport must bind its own port, so a systemd socket would have to hand off the listening FD to a Node HTTP server, which the tool does not support cleanly.
- Requires the `playwright-mcp` package and `node`. The launcher prefers a *system* browser (chromium/chrome, then firefox) so the user's real profile/logins are driven and no Playwright browser build is downloaded; if none validates against the installed Playwright, it falls back to Playwright's own chromium (auto-installed on first need). Headed mode additionally needs a display (auto-detected — Wayland or X11; the unit starts with the graphical session so one exists, and the launcher exits for a restart if it finds none yet). On hosts that never reach `graphical-session.target` (headless server, bare console), the unit does not auto-start; the unit comments and `docs/configuration.md` document the `default.target` drop-in escape hatch.

### Playwright in the container (not chosen)
Install `playwright`/`chromium` inside the container and run it headless or with a VNC.

**Why not used:** A headless in-container browser is invisible to the user (defeating the main point), needs a sizeable cache in the `ai-agent-home` volume, and headless displays must still be mirrored back out. On-demand host browser is both simpler and more aligned with the goal of user visibility.

### Raw CDP to a host Chrome (alternative)
Launch Chrome on the host with `--remote-debugging-port` and connect from inside over CDP.

**Why not used for the wire-up:** It works and is lighter, but CDP is a low-level protocol; the MCP server adds the accessibility-snapshot tooling agents actually use. CDP remains the fallback if `PLAYWRIGHT_MCP_URL` is used directly from a Playwright script.

---

## Host-integrated namespace backend (`bwrap`) vs OCI container (Docker)

### Docker container (portable backend)

A `node:22-bookworm` image runs the agent with the workspace bind-mounted and the rest of the host unreachable. It is reproducible (the same image for everyone), and its read isolation is structural: anything not mounted is invisible.

**Trade-off:** it re-acquires the entire toolchain inside the image. The selected agent and its dependencies are downloaded (`npx`) into a persistent `ai-agent-home` volume instead of reusing the ones already installed on the host. It also requires a daemon.

### Host-integrated namespace sandbox (Linux default)

`--runtime bwrap` runs the host's own installed agent inside an unprivileged bubblewrap user namespace: a read-only system toolchain allowlist, the workspace read-write, and a persistent per-workspace `$HOME` layer, with no daemon, root, or setuid binary.

**Why added:** the user's driver was lightweight, daemonless/rootless execution that reuses the host toolchain instead of re-downloading it. Bubblewrap was selected over nsjail/minijail (coarser filesystem control), firejail (setuid-root attack surface), systemd-nspawn (rootfs/admin oriented), and the OCI/VM runtimes (image/guest based). Landlock and seccomp are complementary but require a compiled helper, which the pure-shell package avoids. Under `auto` it is now the first Linux candidate; Docker is the fallback.

**Trade-offs:**
- **Read isolation is a policy, not a shell.** Docker hides everything unmounted; bwrap shows a constructed allowlist. The default (`bwrap.read_home: false`) keeps the real home out of the view; `--read-home` deliberately widens reads to the whole home while writes go to a per-session overlay under the workspace state dir that is discarded at exit (kept for inspection when it captured writes; an empty layer is removed).
- **User-namespace fragility.** Distributions that restrict unprivileged user namespaces (Ubuntu 24.04+ AppArmor) block `bwrap`. The launcher fails with remediation and never silently falls back to an unsandboxed run.
- **Shared kernel.** bwrap shares the host kernel; kernel-level escape is out of scope, as it is for Docker without a VM. This matches the existing non-adversarial threat model.
- **Docker-only features.** The warm-up, the cleanup container, the `ai-agent-home` volume, and root mode have no bwrap equivalent. (`oc-sandbox serve` and `openchamber` do work under bwrap and Seatbelt; see the architecture doc.)

### macOS: Seatbelt with write lockdown, reads open

**Chosen.** The macOS backend runs the host tool under a generated Seatbelt/SBPL profile consumed by `/usr/bin/sandbox-exec -f`. Writes are limited to the workspace, temporary directories, the selected tool's config/data/cache directories (plus OpenCode's lock/state directory), explicitly `:rw` mounts, and auto-detected symlink targets opted into `rw` (`mounts.auto.symlinks.mode: rw` or per-mount `symlinks_mode: rw`; default `ro`); reads are open except a built-in secret deny list and `seatbelt.deny`. The profile is assembled in pure shell, and nothing is delegated to a Node runtime. `serve`/`openchamber` reach the same parity as bwrap, including a detached server and `list` support.

**Why:** the project's threat model is accidental damage, so write isolation is the primary boundary. A strict macOS read allowlist requires a long platform-specific allowlist (System, Homebrew, `/private/etc`, device nodes, mach services) and still breaks home-installed toolchains, while a private writable home layer cannot be built without mount primitives macOS does not give an unprivileged process. The read-open model keeps the host toolchain usable and confines the damage to file *writes*; the secret deny list covers credentials. It also avoids the `@anthropic-ai/sandbox-runtime` dependency (a beta Node package), keeping the package `arch=('any')` and dependency-light.

**Rejected alternatives:**

- **Private per-workspace home layer / symlinked config dirs.** Closest to bwrap, but breaks real macOS CLIs that expect dotfiles, npm caches, and XDG state at their real paths; unverifiable without a Mac and far more complex.
- **Strict read allowlist.** Stronger read isolation, but brittle and high-maintenance; it would need a large, macOS-version-specific path/mach list.
- **Docker Desktop as the macOS backend.** Its host networking is opt-in, cannot bind the host's own IPs, and the systemd browser service does not exist, so `serve`'s phone/LAN model breaks. Docker remains explicitly selectable with those caveats.
- **Delegating profiles to `srt`.** Trades control and a pure-shell package for a beta Node dependency.

**Trade-offs:**

- **Weaker read isolation than bwrap.** The whole home is readable except the deny list; `config_passthrough: false` is not a privacy boundary on macOS (Docker/bwrap remain the choice for credential isolation).
- **No writable scratch home.** Global installs/caches (`~/.npm`, `~/.local`, ...) are read-only by default; workspace-local installs, `--mount PATH:rw`, opt-in `rw` symlink targets (`mounts.auto.symlinks.mode` / per-mount `symlinks_mode`), or the default `mounts.language_caches` / opt-in `mounts.xdg_cache` are the workarounds.
- **Shared tool state with the host.** With no private home layer, OpenCode's state directory and session database are the real host paths. The state directory is now shared by default on every backend (`opencode.state_passthrough: true`), so concurrent sessions coexist through OpenCode's per-key file locks but are not isolated; `XDG_STATE_HOME` can scope the lock/history state per instance, and `opencode.state_passthrough: false` restores bwrap's per-workspace home layer and Docker's volume (Seatbelt has no mount to disable). See `docs/architecture.md` for the lock behavior.
- **Temporary directories are writable wholesale** (`/tmp`, `$TMPDIR`).
- **Deprecated CLI.** `sandbox-exec` is deprecated but still functional (the Seatbelt engine also backs the App Sandbox and Chrome's renderer sandbox). The launcher pins `/usr/bin/sandbox-exec` and fails closed with guidance if it disappears, rather than running unsandboxed.
- **Shared kernel.** As with Docker/bwrap, kernel-level escape is out of scope for the non-adversarial threat model.

---

## Package caches: private sandbox vs shared host caches

By default the sandbox starts with an empty (Docker volume) or per-workspace (bwrap layer) home, so npm, pip, Cargo, and friends download everything again on first use. `mounts.language_caches` mounts a curated catalog of host package/language cache directories, at their conventional sandbox paths, so a sandbox reuses what the host already fetched. A separate `mounts.xdg_cache` switch can additionally share the whole `${XDG_CACHE_HOME:-~/.cache}` root for tools outside that catalog.

**Why language caches are on by default:** without them every fresh Docker volume or bwrap home layer re-downloads everything, which is slow and wasteful; sharing the host's package downloads is the sensible default for a developer sandbox. A shared cache is nevertheless mutable state crossing the isolation boundary: with `mode: rw` (the default) the sandbox can add to and modify the host's cache. That is normally fine — the content-addressed caches verify integrity on use — but it is a deliberate exception to "packages and global tools never touch the host". The cache set is capped at known download caches and credentials are excluded; only existing host dirs are mounted, `mode: ro` shares without allowing writes, and `enabled: false` restores strict separation.

**Android is a second, separate exception:** `mounts.android` shares an SDK/NDK and tooling dirs (not download caches) because Android builds are unusable without them, and it is on by default for the same friction reason. On Docker/bwrap it also shares the whole `~/.gradle` user home (wrapper distributions, artifact caches, native libraries, daemon/worker state, toolchain JDKs, notifications, and temp files) so host and sandboxes reuse one Gradle setup. The Android mount is applied before the language catalog: when `mounts.language_caches` is enabled, its nested `~/.gradle/caches` mount wins and keeps that switch's mode; when the catalog is disabled, the caches still arrive with the Gradle home. It also shares the single emulator console auth token file, `~/.emulator_console_auth_token`, because the host emulator reads it from its own home while a sandboxed `adb emu …` reads the same name from the sandbox home — one shared file keeps console commands working from inside without exposing the host home. The default `rw` mode lets Gradle/`sdkmanager` install missing SDK components, but it also means the sandbox can modify the host's SDK binaries and `~/.android` (including the adb key and debug keystore). On macOS/Seatbelt it grants writes to the same whole `~/.gradle` home, to the emulator's `~/Library/Caches/TemporaryItems`, and to the token file; those grants appear only when Android tooling is detected, and `ro` mode removes them. Set `mounts.android.mode: ro` to reuse the installation without writes, or `mounts.android.enabled: false` to keep it out of the sandbox entirely. Like the language caches, this is a developer-convenience default within the project's non-adversarial threat model, not an isolation boundary.

**Why the XDG root is off by default:** it holds every tool's cache, not just package downloads (including state that is not a package cache), so it is a broader boundary with a different purpose. Users who want full cache reuse opt in; everybody else keeps only the curated, predictable set.

**Not chosen:**

- **Opt-in language caches.** Safest, but the first run of every sandbox re-downloads the world; the friction outweighed the isolation gain for the project's non-adversarial threat model.
- **Seed the sandbox home from the host cache.** Copies gigabytes per workspace, duplicates storage, and diverges as soon as either side updates.
- **One switch for both catalogs and the whole XDG root.** The purposes differ: curated package caches are safe to share by default, while the whole root is broader and should stay explicit.
