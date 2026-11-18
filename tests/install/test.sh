#!/bin/bash
# Tests for install.sh argument handling and the installed layout.
# Run: bash tests/install/test.sh

set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
INSTALL="$ROOT/install.sh"

pass=0
fail=0
ok() { echo "PASS: $1"; pass=$((pass + 1)); }
bad() { echo "FAIL: $1"; fail=$((fail + 1)); }

BASE="${TMPDIR:-/tmp}"
[[ "$BASE" == */ ]] && BASE="${BASE%/}"
TMP="$(mktemp -d "$BASE/ai-sandbox-install-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# --help documents the prefix flag and exits successfully.
help_out="$(bash "$INSTALL" --help 2>&1)" || true
[[ "$help_out" == *"--prefix DIR"* && "$help_out" == *"--no-systemd"* && "$help_out" == *"--uninstall"* && "$help_out" == *"--verbose"* && "$help_out" == *"PREFIX environment variable"* ]] &&
  ok "install: --help documents --prefix, --no-systemd, --uninstall, --verbose, and PREFIX" ||
  bad "install: --help output"

bash "$INSTALL" --help >/dev/null 2>&1 &&
  ok "install: --help exits zero" || bad "install: --help exit status"

# A prefix with spaces installs the complete layout.
DST="$TMP/prefix with spaces"
bash "$INSTALL" --prefix "$DST" >/dev/null 2>&1 &&
  ok "install: --prefix installs" || bad "install: --prefix install"
[[ -x "$DST/bin/asb" && -x "$DST/bin/oc-sandbox" ]] &&
  ok "install: launchers are installed" || bad "install: launchers"
[[ -f "$DST/share/ai-sandbox/lib/seatbelt.sh" &&
   -f "$DST/share/ai-sandbox/seatbelt/base.sbpl" ]] &&
  ok "install: Seatbelt runtime files are installed" ||
  bad "install: Seatbelt runtime files"
"$DST/bin/asb" --version 2>/dev/null | grep -q '^ai-sandbox ' &&
  ok "install: the installed launcher runs" || bad "install: installed launcher"

# The CLI flag wins over PREFIX.
ENVDST="$TMP/env-only"
CLIDST="$TMP/cli-wins"
PREFIX="$ENVDST" bash "$INSTALL" --prefix "$CLIDST" >/dev/null 2>&1 || true
if [[ -x "$CLIDST/bin/asb" && ! -e "$ENVDST/bin/asb" ]]; then
  ok "install: --prefix wins over PREFIX"
else
  bad "install: --prefix precedence over PREFIX"
fi

# The --prefix=DIR form works, and expands a leading ~.
ENVDST="$TMP/env-fallback"
PREFIX="$ENVDST" bash "$INSTALL" >/dev/null 2>&1 || true
[[ -x "$ENVDST/bin/asb" ]] &&
  ok "install: PREFIX env still works" || bad "install: PREFIX env fallback"

bash "$INSTALL" --prefix="$TMP/equals" >/dev/null 2>&1 || true
[[ -x "$TMP/equals/bin/asb" ]] &&
  ok "install: --prefix=DIR form" || bad "install: --prefix=DIR form"

mkdir -p "$TMP/home"
HOME="$TMP/home" bash "$INSTALL" --prefix=~/tilde-prefix >/dev/null 2>&1 || true
[[ -x "$TMP/home/tilde-prefix/bin/asb" ]] &&
  ok "install: --prefix=~ expands HOME" || bad "install: --prefix=~ expansion"

# --no-systemd omits the per-user unit (package managers install their own).
NODST="$TMP/no-systemd"
XDG_DATA_HOME="$TMP/xdg-data" HOME="$TMP/home-nosystemd" \
  bash "$INSTALL" --prefix "$NODST" --no-systemd >/dev/null 2>&1 || true
if [[ -x "$NODST/bin/asb" && ! -e "$TMP/xdg-data/systemd/user/ai-sandbox-playwright.service" ]]; then
  ok "install: --no-systemd skips the per-user unit"
else
  bad "install: --no-systemd unit handling"
fi

# Uninstall removes installed files but keeps user config/state and does not
# touch unrelated files in the prefix.
UNDST="$TMP/uninstall target"
U_HOME="$TMP/uninstall-home"
U_XDG="$TMP/uninstall-xdg"
mkdir -p "$U_HOME/.config/ai-sandbox" "$U_HOME/.local/state/ai-sandbox"
printf 'user config\n' > "$U_HOME/.config/ai-sandbox/config.yaml"
printf 'user state\n' > "$U_HOME/.local/state/ai-sandbox/serve.state"
XDG_DATA_HOME="$U_XDG" HOME="$U_HOME" bash "$INSTALL" --prefix "$UNDST" --no-systemd >/dev/null 2>&1 || true
printf 'not ours\n' > "$UNDST/bin/unrelated-tool"
mkdir -p "$U_XDG/systemd/user"
printf 'dummy unit\n' > "$U_XDG/systemd/user/ai-sandbox-playwright.service"

XDG_DATA_HOME="$U_XDG" HOME="$U_HOME" \
  bash "$INSTALL" --prefix "$UNDST" --no-systemd --uninstall >/dev/null 2>&1 || true
if [[ ! -e "$UNDST/bin/asb" && ! -e "$UNDST/bin/oc-sandbox" &&
      ! -e "$UNDST/share/ai-sandbox" &&
      ! -e "$UNDST/share/bash-completion/completions/ai-sandbox" &&
      ! -e "$UNDST/share/zsh/site-functions/_ai-sandbox" &&
      -e "$UNDST/bin/unrelated-tool" &&
      -e "$U_HOME/.config/ai-sandbox/config.yaml" &&
      -e "$U_HOME/.local/state/ai-sandbox/serve.state" &&
      -e "$U_XDG/systemd/user/ai-sandbox-playwright.service" ]]; then
  ok "install: --uninstall removes installed files, keeps config/state, honors --no-systemd"
else
  bad "install: --uninstall behavior"
fi

# A second uninstall (without --no-systemd) is idempotent, removes the unit,
# and stays terse by default.
unout="$(XDG_DATA_HOME="$U_XDG" HOME="$U_HOME" \
  bash "$INSTALL" --prefix "$UNDST" --uninstall 2>&1)"
rc=$?
if [[ "$rc" -eq 0 && ! -e "$U_XDG/systemd/user/ai-sandbox-playwright.service" ]]; then
  ok "install: --uninstall is idempotent and removes the systemd unit"
else
  bad "install: --uninstall systemd/idempotence (rc=$rc)"
fi
if [[ "$unout" == *"Removed ai-sandbox files from $UNDST."* &&
      "$unout" != *"Removed $UNDST/bin"* ]]; then
  ok "install: default uninstall is terse"
else
  bad "install: default uninstall output ($unout)"
fi

# --verbose prints the individual files, and install's skip note only appears
# in verbose mode.
VDST="$TMP/verbose-uninstall"
iout="$(bash "$INSTALL" --prefix "$VDST" --no-systemd 2>&1)"
if [[ "$iout" == *"Installed ai-sandbox to $VDST."* &&
      "$iout" != *"Skipped the systemd user unit"* ]]; then
  ok "install: default install is terse"
else
  bad "install: default install output ($iout)"
fi
vout="$(bash "$INSTALL" --prefix "$VDST" --no-systemd --verbose 2>&1)"
[[ "$vout" == *"Skipped the systemd user unit"* ]] &&
  ok "install: --verbose reports skipped systemd" ||
  bad "install: verbose install output ($vout)"
vout="$(bash "$INSTALL" --prefix "$VDST" --uninstall --verbose 2>&1)"
if [[ "$vout" == *"Uninstalling ai-sandbox from $VDST"* &&
      "$vout" == *"Removed $VDST/bin/asb"* ]]; then
  ok "install: --verbose uninstall lists removed files"
else
  bad "install: verbose uninstall output ($vout)"
fi

# Bad arguments fail before installing anything.
UNKNOWN="$TMP/unknown"
if PREFIX="$UNKNOWN" bash "$INSTALL" --bogus >/dev/null 2>&1; then
  bad "install: unknown argument is rejected"
else
  [[ ! -e "$UNKNOWN/bin/asb" ]] &&
    ok "install: unknown argument is rejected before installing" ||
    bad "install: unknown argument installed anyway"
fi

if bash "$INSTALL" --prefix >/dev/null 2>&1; then
  bad "install: --prefix without a value is rejected"
else
  ok "install: --prefix without a value is rejected"
fi

echo ""
if [[ "$fail" -ne 0 ]]; then
  echo "FAILED: $fail check(s) failed, $pass passed."
  exit 1
fi
echo "All $pass checks passed."