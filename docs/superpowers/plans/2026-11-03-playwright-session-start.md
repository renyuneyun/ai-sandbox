# Playwright browser-service session start — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the host-side Playwright MCP browser services (`ai-sandbox-playwright.service` and the custom `ai-sandbox-playwright-global-proxy.service`) start only once a graphical session exists, so the browser always finds a display after boot/login without a manual `systemctl --user restart`.

**Architecture:** Two layers. (1) The systemd user unit is re-bound to `graphical-session.target` (`After=` + `PartOf=` + `WantedBy=`), the canonical pattern already used on this machine by `xdg-desktop-portal.service` and `kde-baloo.service`, so the service starts after Plasma creates its Wayland/X11 sockets and imports the session environment, and stops at logout. (2) The launcher `/usr/share/ai-sandbox/playwright-mcp` (repo: `share/ai-sandbox/playwright-mcp`) stops guessing `DISPLAY=:0` when it finds no display: it exits non-zero and the unit's existing `Restart=on-failure` retries until the session is up (defense in depth for any path that still starts the service pre-session).

**Tech Stack:** bash (launcher, repo test suite is plain `bash tests/*/test.sh`), systemd user units, Arch packaging (`makepkg`/`pacman -U`).

**Spec:** This document's "Background & root cause" section is the spec — it was produced from a live investigation on 2026-11-03 (host `zr-yoga`, Arch + KDE Plasma Wayland, uptime-verified). There is no separate spec file.

## Background & root cause (read this first — you have zero other context)

The repo (`/home/ryey/coding/ai-sandbox`, v0.8.0, clean tree) ships a systemd **user** unit that runs a resident `playwright-mcp` HTTP server on `127.0.0.1:8931`. Sandboxed coding agents reach it over shared host networking; the browser is launched **later**, only when an agent calls a `browser_*` tool, using the environment the server process captured **at start**.

Symptom: after boot the service "starts fine", but the first browser launch fails with "X display doesn't exist". A manual `systemctl --user restart` fixes it. Root cause chain:

1. The unit is `WantedBy=default.target`, so it starts the moment the user manager starts (at boot with linger, or in parallel with session startup at login). Its only ordering, `After=network.target`, is a **silent no-op**: `network.target` is a system-manager unit that does not exist in the user manager, so the unit effectively has no ordering constraints.
2. The launcher picks the display **once, in its first milliseconds** (`share/ai-sandbox/playwright-mcp`, display-selection block): if `WAYLAND_DISPLAY` is unset and `$XDG_RUNTIME_DIR/wayland-0` does not exist yet, it falls back to `export DISPLAY="${DISPLAY:-:0}"`. At boot/login time Plasma has not created the Wayland socket and has not imported the session environment yet, so the server bakes in `DISPLAY=:0`.
3. The host runs KDE Plasma **Wayland** (verified live: the working, post-restart browser runs `--ozone-platform=wayland`). There is no X server at `:0`, so the browser dies at launch time with the confusing "X display doesn't exist" error.
4. `systemctl --user restart` re-runs the launcher after the session is up: `wayland-0` now exists, Wayland is picked, everything works. This exactly matches the reported behavior.

A second, custom unit `ai-sandbox-playwright-global-proxy.service` (port 8932, **not** in this repo; lives on the host, probably `~/.config/systemd/user/`) has the same lifecycle problem.

Verified supporting facts (from the live investigation and the host's own `/usr/lib/systemd/user/`):

- `xdg-desktop-portal.service` on this host uses exactly `After=graphical-session.target` + `PartOf=graphical-session.target`; `kde-baloo.service`, `waybar.service` are enabled via `WantedBy=graphical-session.target`. So the target trio is proven on this exact machine.
- `plasma-workspace.target` on this host `Requires=` + `BindsTo=graphical-session.target` and is `Before=graphical-session.target`, i.e. the target is reached only after KWin (and its `wayland-N` socket) is up, and `startplasma` imports the session environment (`DISPLAY`, `WAYLAND_DISPLAY`, ...) into the user manager before starting the session targets.
- `After=network.target` in a user unit resolves to nothing (user manager has no such unit).

## Who changes what (the human's explicit instruction)

- **Repo-owned files** (unit source `share/ai-sandbox/systemd/ai-sandbox-playwright.service`, launcher `share/ai-sandbox/playwright-mcp`, tests, docs, version): change them **in this repo**, then build the package and install it to the system so `/usr/lib/systemd/user/ai-sandbox-playwright.service` and `/usr/share/ai-sandbox/playwright-mcp` are updated by the package (never edit package files in place — upgrades would clobber them).
- **Host-side copies/custom units** (`ai-sandbox-playwright-global-proxy.service` wherever it lives; any unit copies under `~/.config/systemd/user/` or `~/.local/share/systemd/user/`; enablement symlinks): modify **directly on the host** (or hand those edits to the user).

## Global Constraints

- Repo rules (`AGENTS.md` / `CLAUDE.md`): keep `README.md` and `docs/` in sync with behavior; commit your own work in coherent reviewable units (feature + its tests + its docs in one commit is fine); do not break the invariants in `docs/development.md`.
- Tests are plain bash, run from the repo root: `bash tests/browser-mcp/test.sh` (targeted) and `bash tests/run-all.sh` (full). They run on the host; the browser-mcp suite's Part 1 handshake auto-skips when the service is not running.
- The version lives in exactly two places (`bin/ai-sandbox` `VERSION=`, `packaging/PKGBUILD` `pkgver=`) and must only be changed via `scripts/bump-version.sh`.
- `packaging/PKGBUILD` builds from the repo tree (`_repodir="$(realpath ..)"`), so `makepkg` must run from `packaging/`.
- Do not change headless behavior (`PLAYWRIGHT_MCP_HEADLESS=true` skips all display logic — must stay that way).
- Do not add new config knobs or env vars; the fix is unit ordering + launcher behavior only.
- The host is Arch Linux + KDE Plasma (Wayland). `sudo` is needed only for `pacman -U`; if the executing agent cannot sudo, hand that one command to the user.
- Never test by stopping `graphical-session.target` — that tears down the whole desktop session. Use logout/login or reboot for end-to-end verification.

## Review Focus

Input classes and failure modes most likely to bite, each pinned by a test or an explicit verification step:

1. **Stale enablement symlink** — after switching `WantedBy`, an old `default.target.wants/ai-sandbox-playwright.service` symlink would still start the service pre-session. Pinned: Task 4 verification greps for leftover `default.target.wants` entries.
2. **Shadowing unit copies** — a copy in `~/.config/systemd/user/` or `~/.local/share/systemd/user/` takes precedence over the packaged `/usr/lib/systemd/user/` file, so a package update alone changes nothing. Pinned: Task 5 discovery enumerates every copy; nothing proceeds until all are accounted for.
3. **Headless deployments regress** — headless must keep working with no display at all. Pinned: existing test Case A (headless, no display env, server still launches).
4. **Explicit `DISPLAY` override must be trusted** — the unit documents `Environment=DISPLAY=:1` (VNC/X-forwarding). Pinned: new test Case E.
5. **DE never reaches `graphical-session.target`** — then the service (correctly) never starts; the documented escape is a user override back to `WantedBy=default.target` plus `PLAYWRIGHT_MCP_HEADLESS=true` or an explicit `Environment=DISPLAY=...`. Covered in "Known limitations" and the unit comments.

---

### Task 0: Baseline check (this plan is already committed by its author)

**Files:** none (this file is already committed as `docs/superpowers/plans/2026-11-03-playwright-session-start.md`)

- [ ] **Step 1: Verify the repo is at the expected baseline**

Run (from `/home/ryey/coding/ai-sandbox`):
```bash
git status --short          # expect: clean
git log --oneline -2        # expect: "docs: add the playwright browser-service session-start fix plan"
                             # on top of f4e084c chore: bump version to v0.8.0
```

### Task 1: Launcher fails fast when no display exists (repo, defense in depth)

The launcher currently guesses `DISPLAY=:0` when it finds no display. On a Wayland desktop that bakes a broken display into the resident server (the root cause of the confusing late failure). New behavior: use Wayland when detected; else trust an inherited `DISPLAY`; else exit non-zero so the unit's `Restart=on-failure` retries until the session is up.

**Files:**
- Modify: `share/ai-sandbox/playwright-mcp` (display-selection block ~lines 127–144, header comment ~lines 18–23)
- Test: `tests/browser-mcp/test.sh` (add Cases D and E after Case C, before the summary line)

**Interfaces:**
- Consumes: nothing new.
- Produces: launcher exit code 1 + stderr line `no display found (...)` when headed and no display is detectable; unchanged behavior otherwise. The systemd unit relies on this via its existing `Restart=on-failure`/`RestartSec=3`.

- [ ] **Step 1: Write the failing tests**

In `tests/browser-mcp/test.sh`, immediately after Case C (after its closing `fi`/`else`/`skip` block, before the final `echo "$pass passed, ..."` summary), add:

```bash
# Case D: headed but no display anywhere (no WAYLAND_DISPLAY, no wayland-0
# socket in XDG_RUNTIME_DIR, no DISPLAY) -> the wrapper must exit non-zero
# and must NOT start the server: systemd Restart=on-failure then retries
# until the graphical session is up. DISPLAY=/WAYLAND_DISPLAY= are set
# empty (not just inherited-unset) so the case is deterministic on any
# host, including one running a Wayland session.
NODISP="$(mktemp -d)"
TMPDIRS+=("$NODISP")
rm -f "$STUB/pw-capture"
out="$(FAKE_PROBE_RC=0 FAKE_NPM_ROOT="$STUB/pw/node_modules" \
    WAYLAND_DISPLAY= DISPLAY= XDG_RUNTIME_DIR="$NODISP" run_pw_wrapper)"
rc=$?
if [[ "$rc" -ne 0 && ! -e "$STUB/pw-capture" ]]; then
    ok "wrapper: exits non-zero when no display exists"
else
    bad "wrapper: exits non-zero when no display exists (rc=$rc, capture $( [[ -e "$STUB/pw-capture" ]] && echo present || echo absent))"
fi
assert_contains "wrapper: logs the missing display" "$(cat "$STUB/pw-stderr")" "no display found"

# Case E: headed with an explicit inherited DISPLAY -> trusted as-is, no
# ozone arg, server still launched (pins the documented DISPLAY override
# for VNC/X-forwarding setups).
out="$(FAKE_PROBE_RC=0 FAKE_NPM_ROOT="$STUB/pw/node_modules" \
    WAYLAND_DISPLAY= DISPLAY=:42 XDG_RUNTIME_DIR="$NODISP" run_pw_wrapper)"
ARGS_LINE="$(head -n 1 "$STUB/pw-capture")"
CONFIG_JSON="$(tail -n +2 "$STUB/pw-capture")"
assert_contains "wrapper: explicit DISPLAY is used as-is" "$(cat "$STUB/pw-stderr")" "using X11 display: :42"
assert_contains "wrapper: explicit DISPLAY config has no display args" "$CONFIG_JSON" '"args":[]'
assert_contains "wrapper: explicit DISPLAY still launches the server" "$ARGS_LINE" "<--host><127.0.0.1><--port><8931>"
```

- [ ] **Step 2: Run the tests to verify Case D fails (and Case E passes)**

Run from the repo root:
```bash
bash tests/browser-mcp/test.sh
```
Expected: `wrapper: exits non-zero when no display exists` **FAIL** (current code proceeds with `DISPLAY=:0`, so rc=0 and the capture file exists) and `wrapper: logs the missing display` **FAIL** (stderr says `using X11 display: :0`). The three `explicit DISPLAY` assertions **PASS** (they pin current behavior). Everything else still passes.

- [ ] **Step 3: Implement the launcher change**

In `share/ai-sandbox/playwright-mcp`, replace the X11 fallback inside the display-selection block:

```bash
  else
    export DISPLAY="${DISPLAY:-:0}"
    log "using X11 display: $DISPLAY"
  fi
```

with:

```bash
  elif [[ -n "${DISPLAY:-}" ]]; then
    export DISPLAY
    log "using X11 display: $DISPLAY"
  else
    # Nothing indicates a display: the graphical session has not come up
    # yet (the user unit can start before/alongside the session). Exit now
    # -- loudly -- instead of guessing DISPLAY=:0, which breaks much later
    # at browser-launch time with a confusing "X display doesn't exist"
    # error. Restart=on-failure in the unit retries until the session is
    # up and a display socket exists.
    log "no display found (no WAYLAND_DISPLAY, no $XDG_RUNTIME_DIR/wayland-0 socket, no DISPLAY); exiting so the unit can restart"
    exit 1
  fi
```

And update the launcher's header comment (lines ~18–23) from:

```
#   - Otherwise X11 $DISPLAY (:0 fallback) is set.
# `PLAYWRIGHT_MCP_HEADLESS=true` forces --headless and skips display setup.
```

to:

```
#   - Otherwise an inherited $DISPLAY is used as-is.
#   - If no display can be found at all (session not up yet), the launcher
#     exits non-zero so the unit's Restart=on-failure retries; it never
#     guesses DISPLAY=:0.
# `PLAYWRIGHT_MCP_HEADLESS=true` forces --headless and skips display setup.
```

- [ ] **Step 4: Run the tests to verify they pass**

```bash
bash tests/browser-mcp/test.sh
```
Expected: all PASS, `0 failed`. (Case A/B/C must be untouched — headless still launches with no display env, Wayland still detected via the fake socket.)

- [ ] **Step 5: Docs sync for the launcher behavior**

In `docs/tradeoffs.md`, in the "resident host service" trade-offs bullet list, change the last bullet's ending:

```
Headed mode additionally needs a display (auto-detected — Wayland or X11).
```

to:

```
Headed mode additionally needs a display (auto-detected — Wayland or X11; the unit starts with the graphical session so one exists, and the launcher exits for a restart if it finds none yet).
```

Then audit for drift: `grep -rn 'DISPLAY=:0\|:0 fallback' README.md docs/ share/ tests/ --exclude-dir=.git` — expect no remaining references to the removed `:0` fallback (the unit's commented `Environment=DISPLAY=:1` example is a user override and stays).

- [ ] **Step 6: Commit**

```bash
git add share/ai-sandbox/playwright-mcp tests/browser-mcp/test.sh docs/tradeoffs.md
git commit -m "fix(playwright): launcher exits for restart when no display exists yet"
```

### Task 2: Bind the user unit to the graphical session (repo, primary fix)

**Files:**
- Modify: `share/ai-sandbox/systemd/ai-sandbox-playwright.service` ([Unit] and [Install] sections, plus two comment spots)
- Test: `tests/browser-mcp/test.sh` (add Part 3 unit-shape assertions)

**Interfaces:**
- Consumes: Task 1's launcher fail-fast (referenced by a comment).
- Produces: the unit starts only once `graphical-session.target` is reached, stops with the session, and is enabled via `graphical-session.target.wants`. All installers (`install.sh`, PKGBUILD) consume this file unchanged (they only substitute `@PLAYWRIGHT_MCP_BIN@`).

- [ ] **Step 1: Write the failing test**

In `tests/browser-mcp/test.sh`, after the Case E block added in Task 1 (still before the summary), add:

```bash
# --- Part 3: the shipped user unit binds to the graphical session ---
# The service must start only after the graphical session (so display
# detection sees a live display) and stop with it. After=network.target is
# a system-manager concept with no meaning in the user manager.
UNIT_FILE="$REPO_ROOT/share/ai-sandbox/systemd/ai-sandbox-playwright.service"
assert_contains "unit: ordered after the graphical session" "$(cat "$UNIT_FILE")" "After=graphical-session.target"
assert_contains "unit: stops with the graphical session" "$(cat "$UNIT_FILE")" "PartOf=graphical-session.target"
assert_contains "unit: enabled via graphical-session.target" "$(cat "$UNIT_FILE")" "WantedBy=graphical-session.target"
assert_not_contains "unit: no system-scope network.target ordering" "$(cat "$UNIT_FILE")" "After=network.target"
```

- [ ] **Step 2: Run to verify the new assertions fail**

```bash
bash tests/browser-mcp/test.sh
```
Expected: the three `graphical-session` assertions **FAIL**, the `network.target` one **FAILS** (it is currently present). All Task 1 assertions still pass.

- [ ] **Step 3: Edit the unit file**

In `share/ai-sandbox/systemd/ai-sandbox-playwright.service`, replace:

```ini
[Unit]
Description=Playwright MCP browser server for ai-sandbox agent sandbox
Documentation=https://github.com/renyuneyuny/claude-sandboxed
After=network.target
```

with:

```ini
[Unit]
Description=Playwright MCP browser server for ai-sandbox agent sandbox
Documentation=https://github.com/renyuneyuny/claude-sandboxed
# Start only once the graphical session is up: its Wayland/X11 sockets
# exist and the session environment is imported into the user manager, so
# the launcher's display detection sees a real display. (After=network.target
# was removed: it is a system-manager unit with no meaning in the user
# manager, i.e. it never ordered anything here.)
After=graphical-session.target
# Stop with the session (its display goes away); re-started at next login.
PartOf=graphical-session.target
```

and change the `[Install]` section:

```ini
[Install]
WantedBy=default.target
```

to:

```ini
[Install]
WantedBy=graphical-session.target
```

Also, in the header comment block, after the line `# The display (Wayland vs X11) is detected by the launcher, not hardcoded here.`, add:

```
# With no display detectable yet the launcher exits non-zero and this unit's
# Restart=on-failure retries until the graphical session is up.
```

- [ ] **Step 4: Run the tests to verify they pass**

```bash
bash tests/browser-mcp/test.sh
```
Expected: all PASS, `0 failed`.

- [ ] **Step 5: Lint the unit (after substitution, as installed)**

```bash
sed 's|@PLAYWRIGHT_MCP_BIN@|/usr/share/ai-sandbox/playwright-mcp|g' \
    share/ai-sandbox/systemd/ai-sandbox-playwright.service > /tmp/opencode/ai-sandbox-playwright.service
systemd-analyze --user verify /tmp/opencode/ai-sandbox-playwright.service && echo "unit verifies OK"
```
Expected: `unit verifies OK` (warnings about the executable only if `/usr/share/ai-sandbox/playwright-mcp` is absent on this machine; the ordering/enable lines must produce no errors).

- [ ] **Step 6: Docs sync for the session lifecycle**

- `README.md`, § "Browser automation (on the host)": in the `sh` block (around line 146), change the first comment lines to:

```sh
# 1. One-time: enable the host-side Playwright MCP service (installed with the
#    package, into /usr/lib/systemd/user or ~/.local/share/systemd/user).
#    It is tied to the graphical session: starts at login (display is up),
#    stops at logout.
systemctl --user daemon-reload
systemctl --user enable --now ai-sandbox-playwright
```

  and append to the paragraph after the `browser: enabled: true` block (around line 158): `The service is bound to the graphical session (\`graphical-session.target\`): it starts once the desktop session is up — so display detection (Wayland or X11) sees a real display — and stops at logout. If it ever starts before a display exists, the launcher exits and systemd retries until the session appears.`

- `docs/configuration.md`, § "Browser (automation of a visible host browser)" (around line 396), change `This auto-starts it at login. It only launches ...` to: `This auto-starts it with the graphical session (enabled via \`graphical-session.target\`: it starts at login once the display is up, and stops at logout). It only launches the browser when an agent drives it — the browser appears on the host display (headed by default).`

- `docs/architecture.md`, § "On-host browser service (optional)" (around line 64), append to that paragraph: `The unit is bound to the graphical session (\`After=\`/\`PartOf=\`/\`WantedBy=graphical-session.target\`): it starts once the desktop session and its display sockets exist and stops with it, so the launcher's display detection always sees a live display.`

- Audit for drift: `grep -rn 'default.target' README.md docs/ share/ --exclude-dir=.git | grep -iv 'graphical'` — anything describing this unit's enablement as `default.target` must be updated; unrelated `default.target` mentions (other units, generic systemd docs) stay.

- [ ] **Step 7: Run the full suite, then commit**

```bash
bash tests/run-all.sh
git add share/ai-sandbox/systemd/ai-sandbox-playwright.service tests/browser-mcp/test.sh README.md docs/configuration.md docs/architecture.md
git commit -m "fix(playwright): start the browser service with the graphical session"
```
Expected: `All N test suite(s) passed.`

### Task 3: Version bump v0.8.1 (repo)

**Files:**
- Modify (via script only): `bin/ai-sandbox` (`VERSION=`), `packaging/PKGBUILD` (`pkgver=`/`pkgrel=`)

- [ ] **Step 1: Bump**

```bash
git status --short        # must be clean (the script refuses to commit otherwise)
scripts/bump-version.sh patch
```
Expected output: `bump-version: committed v0.8.1` and `bump-version: tagged v0.8.1`.

### Task 4: Build, install to the system, migrate enablement (host, driven from the repo)

**Files:**
- Modify (via package install): `/usr/lib/systemd/user/ai-sandbox-playwright.service`, `/usr/share/ai-sandbox/playwright-mcp`
- Modify (via systemctl): `~/.config/systemd/user/graphical-session.target.wants/` (new symlink), remove stale `default.target.wants` symlink

- [ ] **Step 1: Check the current file is package-owned (context check)**

```bash
pacman -Qo /usr/lib/systemd/user/ai-sandbox-playwright.service
```
Expected: `owned by ai-sandbox 0.8.0-1` (or "No package owns" — either way the next step overwrites/updates it correctly).

- [ ] **Step 2: Build and install**

```bash
cd /home/ryey/coding/ai-sandbox/packaging
makepkg -f
sudo pacman -U ai-sandbox-0.8.1-1-any.pkg.tar.zst
```
Expected: package builds (PKGBUILD reads the repo tree via `_repodir=..`); pacman installs 0.8.1. If the executing agent cannot sudo, hand this single command to the user.

- [ ] **Step 3: Reload, migrate enablement, restart**

```bash
systemctl --user daemon-reload
systemctl --user reenable --now ai-sandbox-playwright
systemctl --user restart ai-sandbox-playwright
```
`reenable` removes the old `default.target.wants` symlink and creates `graphical-session.target.wants/ai-sandbox-playwright.service`.

- [ ] **Step 4: Verify the migration**

```bash
systemctl --user cat ai-sandbox-playwright        # [Unit] shows After=/PartOf=graphical-session.target; ExecStart has the real path
systemd-analyze --user verify /usr/lib/systemd/user/ai-sandbox-playwright.service && echo OK
ls ~/.config/systemd/user/graphical-session.target.wants/ | grep playwright    # expect the symlink
ls ~/.config/systemd/user/default.target.wants/ 2>/dev/null | grep -i playwright || echo "no stale enablement"
journalctl --user -u ai-sandbox-playwright -n 20 --no-pager | grep -E 'using (Wayland|X11) display|no display found'
```
Expected: unit content updated; verify clean; symlink present; "no stale enablement"; the journal's latest start logs `using Wayland display: wayland-0` (you are in a session right now).

### Task 5: Host-side copies and custom units, edited directly (host, outside the repo)

The custom `ai-sandbox-playwright-global-proxy.service` (port 8932) is not in the repo. There may also be shadowing copies of the main unit from a past `install.sh` run. User-space search order (first wins): `~/.config/systemd/user` → `~/.local/share/systemd/user` → `/etc/systemd/user` → `/usr/lib/systemd/user`.

- [ ] **Step 1: Discover every unit and copy**

```bash
systemctl --user cat ai-sandbox-playwright-global-proxy    # note its fragment path and ExecStart
systemctl --user list-unit-files | grep -i playwright
ls -l ~/.config/systemd/user/ ~/.local/share/systemd/user/ 2>/dev/null | grep -i -E 'playwright|sandbox'
```

- [ ] **Step 2: Apply the same lifecycle edit to each custom unit**

For `ai-sandbox-playwright-global-proxy.service` (and any other custom playwright unit found), keep its own `Description`/`ExecStart`, and make the same three changes:

```ini
[Unit]
# add (replacing any After=network.target):
After=graphical-session.target
PartOf=graphical-session.target

[Install]
WantedBy=graphical-session.target     # was: default.target
```

Then:
```bash
systemctl --user daemon-reload
systemctl --user reenable --now ai-sandbox-playwright-global-proxy
systemctl --user restart ai-sandbox-playwright-global-proxy
```

Note: if the unit's `ExecStart` goes through the launcher (`/usr/share/ai-sandbox/playwright-mcp` or `/usr/local/share/ai-sandbox/playwright-mcp`), it also inherits Task 1's fail-fast behavior automatically. If it invokes `playwright-mcp` directly, the fix still works: after `graphical-session.target` the user manager already has the session's `DISPLAY`/`WAYLAND_DISPLAY` imported, so the server captures a valid display.

- [ ] **Step 3: Resolve any shadowing copy of the main unit**

If `~/.local/share/systemd/user/ai-sandbox-playwright.service` exists (from a past `./install.sh`), it shadows the packaged `/usr/lib/systemd/user/` file. Choose one with the user:
- **Recommended (package-managed):** delete the copy so the packaged unit wins: `rm ~/.local/share/systemd/user/ai-sandbox-playwright.service && systemctl --user daemon-reload && systemctl --user reenable --now ai-sandbox-playwright` (and remove any `~/.local/bin`-installed `ai-sandbox` duplicates if the package owns `/usr/bin/ai-sandbox`).
- **Or regenerate it:** re-run `./install.sh` from the updated repo so the copy is regenerated with the new unit and launcher, then reenable as above.

- [ ] **Step 4: Neutralize the predecessor unit if still enabled**

```bash
systemctl --user is-enabled claude-sandboxed-playwright || true
```
If it reports anything other than `disabled`/`not-found` (it also binds port 8931 — conflict risk), run `systemctl --user disable --now claude-sandboxed-playwright`. Leave its file in place; it belongs to an old package.

### Task 6: End-to-end verification (host)

- [ ] **Step 1: Reboot (or fully log out and back in)**

This is the definitive test of the original bug: the services must come up correctly with **no** manual restart.

- [ ] **Step 2: Verify lifecycle and display choice from the journal**

```bash
systemctl --user status ai-sandbox-playwright ai-sandbox-playwright-global-proxy --no-pager
journalctl --user -b -u ai-sandbox-playwright -u ai-sandbox-playwright-global-proxy --no-pager \
    | grep -E 'using (Wayland|X11) display|no display found'
```
Expected: `using Wayland display: wayland-0` for each service (not `using X11 display: :0`). At most one or two `no display found` retry lines are acceptable if the unit won the race with the session target.

- [ ] **Step 3: Verify the browser actually launches**

Either drive any `browser_*` tool from a sandboxed agent session, or run the repo's handshake smoke test from the repo root:
```bash
bash tests/browser-mcp/test.sh
```
Expected: `handshake: MCP initialize accepted at default URL` PASS, `0 failed`.

- [ ] **Step 4: Confirm logout stops the services (optional but cheap)**

Log out and back in once more; after login `systemctl --user status` should show fresh (recent) start times / `ActiveEnterTimestamp` for both units, proving `PartOf=` stopped them at logout and `graphical-session.target` restarted them at login.

## Known limitations (documented, accepted)

- **Setups where `graphical-session.target` is never reached** (bare console, some exotic WMs): the service now never starts. Escape hatch for such machines: a drop-in overriding `WantedBy=default.target` plus `Environment=PLAYWRIGHT_MCP_HEADLESS=true` (or an explicit `Environment=DISPLAY=...`) — the unit comments already document these knobs.
- **Wayland socket other than `wayland-0` without `WAYLAND_DISPLAY` imported** is still not auto-detected (pre-existing limitation, unchanged). On DEs that import the environment (KDE/GNOME) the env var carries the right name.
- **Out of scope, follow-up:** the two services share one browser profile (`/home/ryey/.cache/ms-playwright-mcp/mcp-chromium-ebf54f5`); when both drive a browser simultaneously the second fails with `Browser is already in use ... use --isolated`. Decide separately: `--isolated` on the proxy, or distinct `--user-data-dir`s. Do not fold that into this fix.
