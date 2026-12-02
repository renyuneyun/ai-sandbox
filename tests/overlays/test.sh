#!/bin/bash
# Tests for the `ai-sandbox overlays` command and its bwrap discovery helpers.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LAUNCHER="$SCRIPT_DIR/../../bin/ai-sandbox"

pass=0; fail=0; skip=0
ok() { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }
skipmsg() { echo "SKIP: $1"; skip=$((skip+1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
HOME="$TMP/home"; mkdir -p "$HOME"
XDG_STATE_HOME="$HOME/.local/state"; mkdir -p "$XDG_STATE_HOME"
XDG_RUNTIME_DIR="$TMP/runtime"; mkdir -p "$XDG_RUNTIME_DIR"
TMPDIR="$TMP/tmp"; mkdir -p "$TMPDIR"
export HOME XDG_STATE_HOME XDG_RUNTIME_DIR TMPDIR

AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox"
export AI_SANDBOX_DIR
# shellcheck source=/dev/null
source "$LAUNCHER"

STATE_ROOT="$XDG_STATE_HOME/ai-sandbox/runtime/bwrap"
SERVE_ROOT="$XDG_STATE_HOME/ai-sandbox/serve"
mkdir -p "$STATE_ROOT" "$SERVE_ROOT"

# --- fixtures: every historical overlay layout ---------------------------
WS_CURRENT="$TMP/ws-current"; mkdir -p "$WS_CURRENT"
WS_RUNTIME="$TMP/ws-runtime"; mkdir -p "$WS_RUNTIME"
WS_TMP="$TMP/ws-tmp"; mkdir -p "$WS_TMP"
WS_LEGACY="$TMP/ws-legacy"; mkdir -p "$WS_LEGACY"
WS_PERSIST="$TMP/ws-persist"; mkdir -p "$WS_PERSIST"

CUR="$STATE_ROOT/aaaaaaaaaaaa/sessions/session.current"
mkdir -p "$CUR/home" "$CUR/work"
printf 'home=%s\nworkspace=%s\n' "$HOME" "$WS_CURRENT" > "$CUR/meta"

RUNTIME_HASH="bbbbbbbbbbbb"
RT="$XDG_RUNTIME_DIR/ai-sandbox/home-sessions/$RUNTIME_HASH/session.runtime"
mkdir -p "$RT/home" "$RT/work"
printf 'home=%s\nworkspace=%s\n' "$HOME" "$WS_RUNTIME" > "$RT/meta"

TMP_HASH="cccccccccccc"
TMPL="$TMPDIR/ai-sandbox-$(id -u)/home-sessions/$TMP_HASH/session.tmp"
mkdir -p "$TMPL/home" "$TMPL/work"
printf 'home=%s\nworkspace=%s\n' "$HOME" "$WS_TMP" > "$TMPL/meta"

LEGACY_HASH="$(printf '%s' "$WS_LEGACY" | git hash-object --stdin | cut -c1-12)"
LEGACY="$STATE_ROOT/$LEGACY_HASH"
mkdir -p "$LEGACY/home" "$LEGACY/work"
printf 'legacy data\n' > "$LEGACY/home/old.txt"

PERSIST_HASH="$(printf '%s' "$WS_PERSIST" | git hash-object --stdin | cut -c1-12)"
PERSIST="$STATE_ROOT/$PERSIST_HASH"
mkdir -p "$PERSIST/home"
printf 'persistent data\n' > "$PERSIST/home/keep.txt"

# A serve record resolves a meta-less session (runtime/tmp) by home_session,
# and a legacy hash dir by workspace.
mkdir -p "$SERVE_ROOT/ai-sandbox-serve-1-${RUNTIME_HASH}"
cat > "$SERVE_ROOT/ai-sandbox-serve-1-${RUNTIME_HASH}/serve.state" <<EOF
runtime=bwrap
workspace=$WS_RUNTIME
pgid=999999
home_session=$RT
EOF
mkdir -p "$SERVE_ROOT/ai-sandbox-serve-1-${LEGACY_HASH}"
cat > "$SERVE_ROOT/ai-sandbox-serve-1-${LEGACY_HASH}/serve.state" <<EOF
runtime=bwrap
workspace=$WS_LEGACY
pgid=999999
EOF
mkdir -p "$SERVE_ROOT/ai-sandbox-serve-1-${PERSIST_HASH}"
cat > "$SERVE_ROOT/ai-sandbox-serve-1-${PERSIST_HASH}/serve.state" <<EOF
runtime=bwrap
workspace=$WS_PERSIST
pgid=999999
EOF

# --- discovery -----------------------------------------------------------
rows="$(bwrap_overlay_collect)"

echo "$rows" | grep -q "^read-home|state|$WS_CURRENT|$HOME|" &&
    ok "discovery: current session layout with meta workspace/home" ||
    bad "discovery: current session row ($rows)"

echo "$rows" | grep -q "^read-home|runtime|$WS_RUNTIME|$HOME|" &&
    ok "discovery: historical runtime session layout" ||
    bad "discovery: runtime session row ($rows)"

echo "$rows" | grep -q "^read-home|tmp|$WS_TMP|$HOME|" &&
    ok "discovery: historical TMPDIR session layout" ||
    bad "discovery: TMPDIR session row ($rows)"

echo "$rows" | grep -q "^legacy|state|$WS_LEGACY|-|" &&
    ok "discovery: pre-sessions legacy layer resolved by workspace hash" ||
    bad "discovery: legacy layer row ($rows)"

echo "$rows" | grep -q "^persistent|state|$WS_PERSIST|-|" &&
    ok "discovery: current persistent workspace layer shown separately" ||
    bad "discovery: persistent layer row ($rows)"

if echo "$rows" | grep -q "session.current" &&
    echo "$rows" | grep -q "session.runtime" &&
    echo "$rows" | grep -q "session.tmp" &&
    echo "$rows" | grep -q "$LEGACY" &&
    echo "$rows" | grep -q "$PERSIST"; then
    ok "discovery: all layouts are enumerated"
else
    bad "discovery: a layout is missing ($rows)"
fi

# A session without meta resolves through a serve.state home_session.
NOMETA="$STATE_ROOT/dddddddddddd/sessions/session.nometa"
mkdir -p "$NOMETA/home" "$NOMETA/work"
mkdir -p "$SERVE_ROOT/ai-sandbox-serve-1-dddddddddddd"
cat > "$SERVE_ROOT/ai-sandbox-serve-1-dddddddddddd/serve.state" <<EOF
runtime=bwrap
workspace=$WS_CURRENT
pgid=999999
home_session=$NOMETA
EOF
rows="$(bwrap_overlay_collect)"
echo "$rows" | grep -q "^read-home|state|$WS_CURRENT|-|" &&
    ok "discovery: meta-less session resolves through serve.state" ||
    bad "discovery: serve.state home_session resolution ($rows)"

# --- listing -------------------------------------------------------------
out="$(bwrap_overlay_list)"
if echo "$out" | grep -q '^read-home overlays:'; then
    ok "list: prints the read-home section"
else
    bad "list: read-home section missing ($out)"
fi
if echo "$out" | grep -q '^workspace home layers:'; then
    ok "list: prints the workspace home layer section"
else
    bad "list: workspace home layer section missing ($out)"
fi
if echo "$out" | grep -q 'KIND.*SOURCE.*WORKSPACE.*HOME' &&
    echo "$out" | grep -q 'SIZE.*AGE.*STATUS.*PATH'; then
    ok "list: column headings are present"
else
    bad "list: column headings ($out)"
fi
if echo "$out" | grep -q "$WS_CURRENT" && echo "$out" | grep -q "$WS_LEGACY"; then
    ok "list: rows carry workspace paths"
else
    bad "list: workspace paths missing ($out)"
fi

empty_home="$TMP/empty-home"
empty_out="$(HOME="$empty_home" XDG_STATE_HOME="$empty_home/.local/state" \
    XDG_RUNTIME_DIR="$TMP/empty-runtime" TMPDIR="$TMP/empty-tmp" \
    bwrap_overlay_list 2>&1)"
echo "$empty_out" | grep -q "no bwrap overlays" &&
    ok "list: empty state is reported clearly" ||
    bad "list: empty state ($empty_out)"

# --- live detection ------------------------------------------------------
LIVE_PID="$$"
LIVE="$STATE_ROOT/eeeeeeeeeeee/sessions/session.live"
mkdir -p "$LIVE/home" "$LIVE/work"
printf 'pid=%s\n' "$LIVE_PID" > "$LIVE/pid"
rows="$(bwrap_overlay_collect)"
echo "$rows" | grep -q "^read-home|state|unknown (eeeeeeeeeeee)|-|.*|live|$LIVE$" &&
    ok "status: a live owner pid marks the overlay live" ||
    bad "status: live detection ($rows)"

if [[ -d /proc ]]; then
    LIVE_LEGACY="$STATE_ROOT/222222222222"
    mkdir -p "$LIVE_LEGACY/home" "$LIVE_LEGACY/work"
    ( exec -a "bwrap --overlay-src $HOME --overlay $LIVE_LEGACY/home $LIVE_LEGACY/work $HOME" sleep 5 ) &
    bg_pid=$!
    sleep 1
    rows="$(bwrap_overlay_collect)"
    echo "$rows" | grep -q "^legacy|state|.*|live|$LIVE_LEGACY$" &&
        ok "status: a live bwrap process marks a legacy workspace layer live" ||
        bad "status: legacy live detection ($rows)"
    if ! bwrap_overlay_remove --legacy "$LIVE_LEGACY" >/dev/null 2>&1 &&
        [[ -d "$LIVE_LEGACY/home" ]]; then
        ok "rm: refuses a live legacy workspace layer"
    else
        bad "rm: live legacy workspace layer was removed"
    fi
    kill "$bg_pid" 2>/dev/null || true
    wait "$bg_pid" 2>/dev/null || true
else
    skipmsg "no /proc to exercise live legacy layer detection"
fi

# --- removal -------------------------------------------------------------
STALE="$STATE_ROOT/ffffffffffff/sessions/session.stale"
mkdir -p "$STALE/home" "$STALE/work"
printf 'home=%s\nworkspace=%s\n' "$HOME" "$WS_CURRENT" > "$STALE/meta"
if bwrap_overlay_remove "$STALE" >/dev/null 2>&1 && [[ ! -e "$STALE" ]]; then
    ok "rm: removes a stale session layer"
else
    bad "rm: stale session was not removed"
fi

before="$(find "$LIVE" -maxdepth 1 2>/dev/null | wc -l)"
if ! bwrap_overlay_remove "$LIVE" >/dev/null 2>&1 && [[ -d "$LIVE" ]] &&
    [[ "$(find "$LIVE" -maxdepth 1 2>/dev/null | wc -l)" == "$before" ]]; then
    ok "rm: refuses a live overlay"
else
    bad "rm: live overlay was removed or its contents changed"
fi

if bwrap_overlay_remove "$TMP/not-an-overlay" >/dev/null 2>&1; then
    bad "rm: unknown path was accepted"
else
    ok "rm: unknown path is refused"
fi

if bwrap_overlay_remove "$LEGACY" >/dev/null 2>&1 && [[ -d "$LEGACY" ]]; then
    bad "rm: legacy layer removed without --legacy"
else
    ok "rm: legacy layer requires --legacy"
fi
if bwrap_overlay_remove --legacy "$LEGACY" >/dev/null 2>&1 && [[ ! -e "$LEGACY" ]]; then
    ok "rm: --legacy removes the legacy home layer"
else
    bad "rm: --legacy did not remove the legacy layer"
fi

if bwrap_overlay_remove --legacy "$PERSIST" >/dev/null 2>&1 && [[ ! -e "$PERSIST" ]]; then
    ok "rm: --legacy removes the persistent home layer"
else
    bad "rm: --legacy did not remove the persistent layer"
fi

# A workspace directory that also has current session layers must not be
# removed wholesale by a legacy/persistent cleanup.
MIXED="$STATE_ROOT/111111111111"
mkdir -p "$MIXED/home" "$MIXED/work" "$MIXED/sessions/session.keep/home"
if bwrap_overlay_remove --legacy "$MIXED" >/dev/null 2>&1 && [[ -d "$MIXED/sessions/session.keep" ]]; then
    bad "rm: legacy cleanup removed sibling session layers"
else
    ok "rm: legacy cleanup refuses when session layers live under the hash"
fi

# --- CLI ----------------------------------------------------------------
out="$(bash "$LAUNCHER" overlays list 2>&1)"
if echo "$out" | grep -q "$WS_CURRENT"; then
    ok "cli: 'overlays list' dispatches without a workspace"
else
    bad "cli: 'overlays list' ($out)"
fi
out="$(bash "$LAUNCHER" overlays 2>&1)"
if echo "$out" | grep -q "$WS_CURRENT"; then
    ok "cli: bare 'overlays' lists by default"
else
    bad "cli: bare 'overlays' ($out)"
fi
if bash "$LAUNCHER" overlays list extra >/dev/null 2>&1; then
    bad "cli: 'overlays list' accepted an extra argument"
else
    ok "cli: 'overlays list' rejects extra arguments"
fi
out="$(bash "$LAUNCHER" overlays --help 2>&1)"
if echo "$out" | grep -q "ai-sandbox overlays" &&
    echo "$out" | grep -q "rm" &&
    echo "$out" | grep -q -- "--legacy"; then
    ok "cli: 'overlays --help' documents list and rm"
else
    bad "cli: 'overlays --help' ($out)"
fi
if bash "$LAUNCHER" overlays bogus >/dev/null 2>&1; then
    bad "cli: unknown overlays action was accepted"
else
    ok "cli: unknown overlays action is rejected"
fi

echo
echo "$pass passed, $fail failed, $skip skipped"
[[ "$fail" -eq 0 ]]