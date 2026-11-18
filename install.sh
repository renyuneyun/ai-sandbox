#!/usr/bin/env bash
set -e

usage() {
    cat <<'EOF'
Usage: install.sh [--prefix DIR] [--no-systemd] [--uninstall]

Install ai-sandbox (asb, oc-sandbox) and its data files under DIR, or remove
them again with --uninstall.

Options:
  --prefix DIR   Install prefix; binaries go to DIR/bin, data to
                 DIR/share/ai-sandbox. Default: /usr/local.
  --no-systemd   Do not install the systemd user unit (used when a package
                 manager installs the unit itself, e.g. packaging/PKGBUILD).
                 With --uninstall, leave that unit in place.
  --uninstall    Remove the files installed under DIR. User configuration and
                 state (config/ai-sandbox and local state) are left untouched.
                 Package installs should be removed with the package manager.
  -h, --help     Show this help and exit.

The PREFIX environment variable is also supported when --prefix is omitted;
the command-line flag wins when both are set.

Examples:
  sudo ./install.sh
  ./install.sh --prefix "$HOME/.local"
  ./install.sh --prefix "$pkgdir/usr" --no-systemd
  ./install.sh --prefix "$HOME/.local" --uninstall
EOF
}

# Preferred CLI spelling; PREFIX remains supported for backwards compatibility
# and for packaging scripts.
PREFIX_ARG=""
SKIP_SYSTEMD=false
UNINSTALL=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix|--prefix=*)
            if [[ "$1" == --prefix=* ]]; then
                PREFIX_ARG="${1#*=}"
                shift
            else
                [[ $# -ge 2 ]] || { echo "install.sh: --prefix requires a directory" >&2; exit 2; }
                PREFIX_ARG="$2"
                shift 2
            fi
            [[ -n "$PREFIX_ARG" ]] || { echo "install.sh: --prefix requires a non-empty directory" >&2; exit 2; }
            ;;
        --no-systemd)
            SKIP_SYSTEMD=true
            shift
            ;;
        --uninstall)
            UNINSTALL=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "install.sh: unknown argument: $1" >&2
            echo "Try 'install.sh --help'." >&2
            exit 2
            ;;
    esac
done

if [[ -n "$PREFIX_ARG" ]]; then
    PREFIX="$PREFIX_ARG"
else
    PREFIX="${PREFIX:-/usr/local}"
fi
# Expand a leading ~ even for the --prefix=~/... form, which the shell does not
# expand inside the single token.
case "$PREFIX" in
    "~") PREFIX="$HOME" ;;
    "~/"*) PREFIX="$HOME/${PREFIX#\~/}" ;;
esac
BIN_DIR="$PREFIX/bin"
DATA_DIR="$PREFIX/share/ai-sandbox"
USER_UNIT_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/systemd/user"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Remove one installed artifact, tolerating an already-absent path.
remove_installed() {  # PATH
    if [[ -e "$1" || -L "$1" ]]; then
        rm -f -- "$1"
        echo "Removed $1"
    fi
}

uninstall() {
    local f
    echo "Uninstalling ai-sandbox from $PREFIX"
    for f in ai-sandbox oc-sandbox asb asb-claude asb-codex asb-opencode ocs; do
        remove_installed "$BIN_DIR/$f"
    done
    if [[ -d "$DATA_DIR" ]]; then
        rm -rf -- "$DATA_DIR"
        echo "Removed $DATA_DIR"
    fi
    for f in ai-sandbox asb asb-claude asb-codex asb-opencode oc-sandbox ocs; do
        remove_installed "$PREFIX/share/bash-completion/completions/$f"
    done
    for f in _ai-sandbox _oc-sandbox; do
        remove_installed "$PREFIX/share/zsh/site-functions/$f"
    done
    if [[ "$SKIP_SYSTEMD" == "true" ]]; then
        echo "Leaving the systemd user unit in place (--no-systemd)."
    else
        remove_installed "$USER_UNIT_DIR/ai-sandbox-playwright.service"
    fi
    echo "User configuration and state were left in place:"
    echo "  config: ${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox"
    echo "  state:  ${XDG_STATE_HOME:-$HOME/.local/state}/ai-sandbox"
    echo "If the systemd unit was removed, run: systemctl --user daemon-reload"
}

if [[ "$UNINSTALL" == "true" ]]; then
    uninstall
    exit 0
fi

echo "Installing ai-sandbox (asb) to $PREFIX"

mkdir -p "$BIN_DIR"
install -m755 "$SCRIPT_DIR/bin/ai-sandbox" "$BIN_DIR/ai-sandbox"
install -m755 "$SCRIPT_DIR/bin/oc-sandbox" "$BIN_DIR/oc-sandbox"
# Short alias and per-tool entrypoints: thin symlinks; the launcher auto-detects
# the chosen tool from the invoked name (asb-claude / asb-codex / asb-opencode).
ln -sf ai-sandbox "$BIN_DIR/asb"
ln -sf ai-sandbox "$BIN_DIR/asb-claude"
ln -sf ai-sandbox "$BIN_DIR/asb-codex"
ln -sf ai-sandbox "$BIN_DIR/asb-opencode"
# oc-sandbox's short alias.
ln -sf oc-sandbox "$BIN_DIR/ocs"

mkdir -p "$DATA_DIR"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/docker-compose.yml" "$DATA_DIR/docker-compose.yml"
install -m755 "$SCRIPT_DIR/share/ai-sandbox/git-wrapper" "$DATA_DIR/git-wrapper"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/config.example.yaml" "$DATA_DIR/config.example.yaml"
# Launcher for the optional host-side Playwright MCP browser service. It is a
# secondary helper invoked by the systemd user unit, so it lives in the package
# data dir (like git-wrapper) and is referenced by absolute path there.
install -m755 "$SCRIPT_DIR/share/ai-sandbox/playwright-mcp" "$DATA_DIR/playwright-mcp"

# Shared shell library sourced by bin/ai-sandbox and bin/oc-sandbox.
mkdir -p "$DATA_DIR/lib"
for _lib in common mounts docker bwrap host seatbelt; do
    install -m644 "$SCRIPT_DIR/share/ai-sandbox/lib/$_lib.sh" "$DATA_DIR/lib/$_lib.sh"
done

# Fixed Seatbelt baseline profile (macOS backend).
mkdir -p "$DATA_DIR/seatbelt"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/seatbelt/base.sbpl" "$DATA_DIR/seatbelt/base.sbpl"

# Shell completions (bash + zsh). Authoritative copies live in the data dir;
# the shell-specific dirs place them where bash-completion / zsh compinit look
# automatically (for standard prefixes). No user rc files are modified.
mkdir -p "$DATA_DIR/completions"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/completions/ai-sandbox.bash" "$DATA_DIR/completions/ai-sandbox.bash"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/completions/_ai-sandbox" "$DATA_DIR/completions/_ai-sandbox"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/completions/oc-sandbox.bash" "$DATA_DIR/completions/oc-sandbox.bash"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/completions/_oc-sandbox" "$DATA_DIR/completions/_oc-sandbox"

# bash-completion: one file per command name (the loader matches by name), so
# the aliases are symlinks, mirroring the $BIN_DIR layout.
mkdir -p "$PREFIX/share/bash-completion/completions"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/completions/ai-sandbox.bash" "$PREFIX/share/bash-completion/completions/ai-sandbox"
for _c in asb asb-claude asb-codex asb-opencode; do
    ln -sf ai-sandbox "$PREFIX/share/bash-completion/completions/$_c"
done
install -m644 "$SCRIPT_DIR/share/ai-sandbox/completions/oc-sandbox.bash" "$PREFIX/share/bash-completion/completions/oc-sandbox"
ln -sf oc-sandbox "$PREFIX/share/bash-completion/completions/ocs"

# zsh: a single _<cmd> function with a #compdef line covers every name.
mkdir -p "$PREFIX/share/zsh/site-functions"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/completions/_ai-sandbox" "$PREFIX/share/zsh/site-functions/_ai-sandbox"
install -m644 "$SCRIPT_DIR/share/ai-sandbox/completions/_oc-sandbox" "$PREFIX/share/zsh/site-functions/_oc-sandbox"

# Install the systemd user unit for the host-side Playwright MCP browser service
# into the standard per-user unit directory (already on the systemd user search
# path), so enabling is `systemctl --user reenable --now` (which also migrates
# the old `default.target` enablement). Fill in the launcher's absolute path
# (the unit's @PLAYWRIGHT_MCP_BIN@ marker) at install time, since the data dir
# differs per PREFIX.
if [[ "$SKIP_SYSTEMD" == "true" ]]; then
    echo "Skipping the systemd browser-service unit (--no-systemd)."
elif [[ "$(uname -s)" == Linux ]] && command -v systemctl >/dev/null 2>&1; then
    mkdir -p "$USER_UNIT_DIR"
    sed "s|@PLAYWRIGHT_MCP_BIN@|$DATA_DIR/playwright-mcp|g" \
        "$SCRIPT_DIR/share/ai-sandbox/systemd/ai-sandbox-playwright.service" \
        > "$USER_UNIT_DIR/ai-sandbox-playwright.service"
    chmod 644 "$USER_UNIT_DIR/ai-sandbox-playwright.service"
    echo "Installed systemd user unit to $USER_UNIT_DIR"
    echo "Enable the browser service (optional, once):"
    echo "  systemctl --user daemon-reload && systemctl --user reenable --now ai-sandbox-playwright"
    echo "  (reenable also migrates an older default.target enablement)"
    echo "  This copy shadows a package-installed unit; remove $USER_UNIT_DIR/ai-sandbox-playwright.service"
    echo "  if you switch to the package-managed one."
else
    echo "Skipping the systemd browser-service unit (not a systemd Linux host)."
    echo "On macOS the browser service must be started manually; see README."
fi

echo "Done. Make sure $BIN_DIR is in your PATH."
echo "Shell completion: bash-completion/zsh pick up the files in"
echo "  $PREFIX/share/bash-completion/completions and $PREFIX/share/zsh/site-functions"
echo "  automatically. If your shell does not, source or add to fpath the copies in"
echo "  $DATA_DIR/completions (see README)."
