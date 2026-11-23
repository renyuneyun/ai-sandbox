#!/usr/bin/env bash
set -e

usage() {
    cat <<'EOF'
Usage: install.sh [--prefix DIR] [--no-systemd] [--uninstall] [--verbose]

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
  --verbose      Print the files and paths involved in the install/uninstall.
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
VERBOSE=false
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
        --verbose)
            VERBOSE=true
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
        if [[ "$VERBOSE" == "true" ]]; then echo "Removed $1"; fi
    else
        if [[ "$VERBOSE" == "true" ]]; then echo "Already absent: $1"; fi
    fi
}

uninstall() {
    local f unit unit_removed=false
    if [[ "$VERBOSE" == "true" ]]; then echo "Uninstalling ai-sandbox from $PREFIX"; fi
    for f in ai-sandbox oc-sandbox asb asb-claude asb-codex asb-opencode ocs; do
        remove_installed "$BIN_DIR/$f"
    done
    if [[ -d "$DATA_DIR" ]]; then
        rm -rf -- "$DATA_DIR"
        if [[ "$VERBOSE" == "true" ]]; then echo "Removed $DATA_DIR"; fi
    fi
    for f in ai-sandbox asb asb-claude asb-codex asb-opencode oc-sandbox ocs; do
        remove_installed "$PREFIX/share/bash-completion/completions/$f"
    done
    for f in _ai-sandbox _oc-sandbox; do
        remove_installed "$PREFIX/share/zsh/site-functions/$f"
    done
    unit="$USER_UNIT_DIR/ai-sandbox-playwright.service"
    if [[ "$SKIP_SYSTEMD" == "true" ]]; then
        if [[ "$VERBOSE" == "true" ]]; then echo "Leaving the systemd user unit in place (--no-systemd)."; fi
    elif [[ -e "$unit" || -L "$unit" ]]; then
        remove_installed "$unit"
        unit_removed=true
    fi
    echo "Removed ai-sandbox files from $PREFIX."
    echo "Kept user config and state (${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox, ${XDG_STATE_HOME:-$HOME/.local/state}/ai-sandbox)."
    if [[ "$unit_removed" == "true" ]]; then echo "Run: systemctl --user daemon-reload"; fi
}

if [[ "$UNINSTALL" == "true" ]]; then
    uninstall
    exit 0
fi

if [[ "$VERBOSE" == "true" ]]; then echo "Installing ai-sandbox (asb) to $PREFIX"; fi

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
install -m755 "$SCRIPT_DIR/share/ai-sandbox/git-ssh-wrapper" "$DATA_DIR/git-ssh-wrapper"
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
    if [[ "$VERBOSE" == "true" ]]; then echo "Skipped the systemd user unit (--no-systemd)."; fi
elif [[ "$(uname -s)" == Linux ]] && command -v systemctl >/dev/null 2>&1; then
    mkdir -p "$USER_UNIT_DIR"
    sed "s|@PLAYWRIGHT_MCP_BIN@|$DATA_DIR/playwright-mcp|g" \
        "$SCRIPT_DIR/share/ai-sandbox/systemd/ai-sandbox-playwright.service" \
        > "$USER_UNIT_DIR/ai-sandbox-playwright.service"
    chmod 644 "$USER_UNIT_DIR/ai-sandbox-playwright.service"
    echo "Installed systemd user unit (enable with: systemctl --user daemon-reload && systemctl --user reenable --now ai-sandbox-playwright)."
    if [[ "$VERBOSE" == "true" ]]; then
        echo "Unit path: $USER_UNIT_DIR/ai-sandbox-playwright.service"
        echo "A user-level unit shadows the package-managed /usr/lib/systemd/user copy; remove this one if you switch packages."
    fi
else
    if [[ "$VERBOSE" == "true" ]]; then echo "Skipped the systemd user unit (not a systemd Linux host; see README for the manual browser-service setup)."; fi
fi

echo "Installed ai-sandbox to $PREFIX."
case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *) echo "Add $BIN_DIR to PATH to run ai-sandbox." ;;
esac
# Only system prefixes are reliably on the shells' completion search paths.
# For a user/custom prefix, point at the authoritative files instead of
# claiming the shells load them automatically.
case "$PREFIX" in
    /usr|/usr/local) ;;
    *) echo "Shell completions: $DATA_DIR/completions (see README if your shell does not load them automatically)." ;;
esac
if [[ "$VERBOSE" == "true" ]]; then
    echo "Binaries: $BIN_DIR"
    echo "Data: $DATA_DIR"
    echo "Completion dirs: $PREFIX/share/bash-completion/completions, $PREFIX/share/zsh/site-functions"
fi
