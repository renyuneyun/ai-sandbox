# CLAUDE.md

This is a Docker-sandboxed coding-agent launcher with first-class Claude Code and Codex CLI profiles. Read `README.md` for a full description of how it works.

## Files

| File | Purpose |
|---|---|
| `bin/ai-sandbox` | Interactive agent launcher (bash) |
| `bin/oc-sandbox` | OpenCode server + OpenChamber UI manager (bash) |
| `share/ai-sandbox/lib/` | Shared launcher engine sourced by both entry scripts |
| `share/ai-sandbox/docker-compose.yml` | Container definition and other runtime data files |
| `packaging/PKGBUILD` | Arch Linux package recipe (also the AUR package source, with `.SRCINFO` and `LICENSE`) |
| `install.sh` | Cross-platform install script (macOS, WSL, Linux) |
| `scripts/bump-version.sh` | Dev-only version-bump helper (not installed) |
| `scripts/aur-publish.sh` | Dev-only AUR publish helper (not installed) |
| `website/` | Starlight docs site; English pages are generated from `README.md` + `docs/` |
| `.github/workflows/pages.yml` | Install, test, build, link-check, and deploy the website to GitHub Pages |
| `README.md` | Full documentation |

## Rules

- Keep `README.md` and the docs under `docs/` up to date whenever you change behaviour, CLI interface, volumes, config/env knobs, or install paths.
- Follow the "Keeping docs in sync" checklist in `docs/development.md` for any change, including auditing docs for drift from older commits — do not leave it for the user to re-check manually.
- **Commit your own work, without waiting to be asked.** Land each unit as you finish it instead of leaving the changes staged for the user to commit. Commit in coherent reviewable units, not per step of the work. A feature, its tests, and its docs may each be their own commit (or be bundled) — whichever is sensible and keeps the count small. Fold later edits or review fixes into the commit they belong to (`git commit --amend`, or `--fixup` + `rebase --autosquash`). See "Commit granularity" in `docs/development.md`.
- Do not break the invariants listed in `docs/development.md`.
- The English pages under `website/src/content/docs/` are **generated** from the user-facing docs (`configuration`, `architecture`, `tradeoffs`) by `website/scripts/sync-docs.mjs`; edit the canonical Markdown, never the generated files. `README.md` is the GitHub front page and `docs/development.md` is contributor-only; neither is published, and links to them point at GitHub. The landing pages, `quickstart.mdx`, and `zh-cn/` are site-owned and edited directly. Update them when the behavior they describe changes.
