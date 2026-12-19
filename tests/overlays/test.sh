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
export HOME XDG_STATE_HOME

AI_SANDBOX_DIR="$SCRIPT_DIR/../../share/ai-sandbox"
export AI_SANDBOX_DIR
# shellcheck source=/dev/null
source "$LAUNCHER"

STATE_ROOT="$XDG_STATE_HOME/ai-sandbox/runtime/bwrap"
SERVE_ROOT="$XDG_STATE_HOME/ai-sandbox/serve"
mkdir -p "$STATE_ROOT" "$SERVE_ROOT"

# --- fixtures: current and pre-sessions overlay layouts ------------------
WS_CURRENT="$TMP/ws-current"; mkdir -p "$WS_CURRENT"
WS_LEGACY="$TMP/ws-legacy"; mkdir -p "$WS_LEGACY"
WS_PERSIST="$TMP/ws-persist"; mkdir -p "$WS_PERSIST"

CUR="$STATE_ROOT/aaaaaaaaaaaa/sessions/session.current"
mkdir -p "$CUR/home" "$CUR/work"
printf 'home=%s\nworkspace=%s\n' "$HOME" "$WS_CURRENT" > "$CUR/meta"

LEGACY_HASH="$(printf '%s' "$WS_LEGACY" | git hash-object --stdin | cut -c1-12)"
LEGACY="$STATE_ROOT/$LEGACY_HASH"
mkdir -p "$LEGACY/home" "$LEGACY/work"
printf 'legacy data\n' > "$LEGACY/home/old.txt"

PERSIST_HASH="$(printf '%s' "$WS_PERSIST" | git hash-object --stdin | cut -c1-12)"
PERSIST="$STATE_ROOT/$PERSIST_HASH"
mkdir -p "$PERSIST/home"
printf 'persistent data\n' > "$PERSIST/home/keep.txt"

# A serve record resolves a pre-sessions legacy hash dir by workspace.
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

echo "$rows" | grep -q "^read-home|$WS_CURRENT|$HOME|" &&
    ok "discovery: current session layout with meta workspace/home" ||
    bad "discovery: current session row ($rows)"

echo "$rows" | grep -q "^legacy|$WS_LEGACY|-|" &&
    ok "discovery: pre-sessions legacy layer resolved by workspace hash" ||
    bad "discovery: legacy layer row ($rows)"

echo "$rows" | grep -q "^persistent|$WS_PERSIST|-|" &&
    ok "discovery: current persistent workspace layer shown separately" ||
    bad "discovery: persistent layer row ($rows)"

if echo "$rows" | grep -q "session.current" &&
    echo "$rows" | grep -q "$LEGACY" &&
    echo "$rows" | grep -q "$PERSIST"; then
    ok "discovery: current session and legacy layers are enumerated"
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
echo "$rows" | grep -q "^read-home|$WS_CURRENT|-|" &&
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
if echo "$out" | grep -q 'KIND.*WORKSPACE.*HOME' &&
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
echo "$rows" | grep -q "^read-home|unknown (eeeeeeeeeeee)|-|.*|live|$LIVE$" &&
    ok "status: a live owner pid marks the overlay live" ||
    bad "status: live detection ($rows)"

if [[ -d /proc ]]; then
    LIVE_LEGACY="$STATE_ROOT/222222222222"
    mkdir -p "$LIVE_LEGACY/home" "$LIVE_LEGACY/work"
    ( exec -a "bwrap --overlay-src $HOME --overlay $LIVE_LEGACY/home $LIVE_LEGACY/work $HOME" sleep 5 ) &
    bg_pid=$!
    sleep 1
    rows="$(bwrap_overlay_collect)"
    echo "$rows" | grep -q "^legacy|.*|live|$LIVE_LEGACY$" &&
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

# --- empty detection and pruning -----------------------------------------
# A session layer that captured no $HOME writes is empty; any entry (file,
# symlink, directory, whiteout) means the layer recorded something and must be
# kept for inspection.
PRUNE_WS="$TMP/ws-prune"; mkdir -p "$PRUNE_WS"
PRUNE_BASE="$STATE_ROOT/333333333333"
EMPTY_LAYER="$PRUNE_BASE/sessions/session.empty"
DIR_LAYER="$PRUNE_BASE/sessions/session.dir"
FILE_LAYER="$PRUNE_BASE/sessions/session.file"
mkdir -p "$EMPTY_LAYER/home" "$EMPTY_LAYER/work"
mkdir -p "$DIR_LAYER/home/.cache/opencode" "$DIR_LAYER/work"
mkdir -p "$FILE_LAYER/home" "$FILE_LAYER/work"
printf 'x\n' > "$FILE_LAYER/home/x.txt"
for d in "$EMPTY_LAYER" "$DIR_LAYER" "$FILE_LAYER"; do
    printf 'home=%s\nworkspace=%s\n' "$HOME" "$PRUNE_WS" > "$d/meta"
done

if bwrap_overlay_session_empty "$EMPTY_LAYER"; then
    ok "empty: a zero-write layer is empty"
else
    bad "empty: a zero-write layer was not detected as empty"
fi
if bwrap_overlay_session_empty "$DIR_LAYER"; then
    bad "empty: a created directory was treated as empty"
else
    ok "empty: a created directory counts as content"
fi
if bwrap_overlay_session_empty "$FILE_LAYER"; then
    bad "empty: a written file was treated as empty"
else
    ok "empty: a written file counts as content"
fi

# Backdate a layer's mtime for the --older-than tests (GNU and BSD date).
age_layer() {  # DIR SECONDS_OLD
    local target stamp
    target=$(( $(date +%s) - $2 ))
    if stamp="$(date -d "@$target" +%Y%m%d%H%M 2>/dev/null)"; then :
    else stamp="$(date -r "$target" +%Y%m%d%H%M)"; fi
    touch -t "$stamp" "$1"
}

OLD_FILE="$PRUNE_BASE/sessions/session.oldfile"
mkdir -p "$OLD_FILE/home" "$OLD_FILE/work"
printf 'old write\n' > "$OLD_FILE/home/old.txt"
printf 'home=%s\nworkspace=%s\n' "$HOME" "$PRUNE_WS" > "$OLD_FILE/meta"
age_layer "$OLD_FILE" $((10 * 86400))

out="$(bwrap_overlay_prune 2>&1)"
if [[ ! -e "$EMPTY_LAYER" ]]; then
    ok "prune: the default removes a stale empty session layer"
else
    bad "prune: the default kept a stale empty session layer ($out)"
fi
if [[ -d "$DIR_LAYER" && -d "$FILE_LAYER" ]]; then
    ok "prune: the default keeps layers that captured writes"
else
    bad "prune: the default removed a layer with content"
fi
if [[ -d "$OLD_FILE" ]]; then
    ok "prune: the default keeps a non-empty stale layer"
else
    bad "prune: the default removed a non-empty stale layer"
fi
if [[ -d "$LIVE" ]]; then
    ok "prune: the default keeps a live empty layer"
else
    bad "prune: the default removed a live layer"
fi

OLD_EMPTY="$PRUNE_BASE/sessions/session.oldempty"
mkdir -p "$OLD_EMPTY/home" "$OLD_EMPTY/work"
printf 'home=%s\nworkspace=%s\n' "$HOME" "$PRUNE_WS" > "$OLD_EMPTY/meta"
age_layer "$OLD_EMPTY" $((10 * 86400))

out="$(bwrap_overlay_prune --older-than 7d 2>&1)"
if [[ ! -e "$OLD_FILE" && ! -e "$OLD_EMPTY" ]]; then
    ok "prune: --older-than removes stale layers of any content past the age"
else
    bad "prune: --older-than did not remove old layers ($out)"
fi
if [[ -d "$DIR_LAYER" && -d "$FILE_LAYER" ]]; then
    ok "prune: --older-than keeps recent layers"
else
    bad "prune: --older-than removed a recent layer"
fi

OLD_FILE2="$PRUNE_BASE/sessions/session.oldfile2"
OLD_EMPTY2="$PRUNE_BASE/sessions/session.oldempty2"
mkdir -p "$OLD_FILE2/home" "$OLD_FILE2/work" "$OLD_EMPTY2/home" "$OLD_EMPTY2/work"
printf 'old write\n' > "$OLD_FILE2/home/old.txt"
printf 'home=%s\nworkspace=%s\n' "$HOME" "$PRUNE_WS" > "$OLD_FILE2/meta"
printf 'home=%s\nworkspace=%s\n' "$HOME" "$PRUNE_WS" > "$OLD_EMPTY2/meta"
age_layer "$OLD_FILE2" $((10 * 86400))
age_layer "$OLD_EMPTY2" $((10 * 86400))

out="$(bwrap_overlay_prune --older-than 7d --empty 2>&1)"
if [[ ! -e "$OLD_EMPTY2" && -d "$OLD_FILE2" ]]; then
    ok "prune: --older-than --empty removes only old empty layers"
else
    bad "prune: --older-than --empty selection was wrong ($out)"
fi

PERSIST_EMPTY="$STATE_ROOT/555555555555"
mkdir -p "$PERSIST_EMPTY/home"
out="$(bwrap_overlay_prune --older-than 1d --empty 2>&1)"
if [[ -d "$PERSIST_EMPTY" ]]; then
    ok "prune: never removes a workspace home layer"
else
    bad "prune: a workspace home layer was removed ($out)"
fi

if bwrap_overlay_prune --older-than 7x >/dev/null 2>&1; then
    bad "prune: an invalid duration was accepted"
else
    ok "prune: an invalid duration is refused"
fi
if bwrap_overlay_prune --bogus >/dev/null 2>&1; then
    bad "prune: an unknown option was accepted"
else
    ok "prune: an unknown option is refused"
fi

# Releasing a finished session keeps a layer with writes and removes a silent
# zero-write layer (both the interactive runner and `serve stop` use this).
KEEP_LAYER="$STATE_ROOT/777777777777/sessions/session.keepme"
mkdir -p "$KEEP_LAYER/home" "$KEEP_LAYER/work"
printf 'kept\n' > "$KEEP_LAYER/home/kept.txt"
rel_out="$(bwrap_release_session "$KEEP_LAYER" 2>&1)"
if [[ -d "$KEEP_LAYER" ]] && echo "$rel_out" | grep -q "read-home writes kept at"; then
    ok "release: a layer with writes is kept and reported"
else
    bad "release: layer with writes was not kept/reported ($rel_out)"
fi
DROP_LAYER="$STATE_ROOT/777777777777/sessions/session.dropme"
mkdir -p "$DROP_LAYER/home" "$DROP_LAYER/work"
rel_out="$(bwrap_release_session "$DROP_LAYER" 2>&1)"
if [[ ! -e "$DROP_LAYER" && -z "$rel_out" ]]; then
    ok "release: an empty layer is removed without a kept-path message"
else
    bad "release: empty layer handling ($rel_out)"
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
    echo "$out" | grep -q "prune" &&
    echo "$out" | grep -q -- "--older-than" &&
    echo "$out" | grep -q -- "--legacy"; then
    ok "cli: 'overlays --help' documents list, rm, and prune"
else
    bad "cli: 'overlays --help' ($out)"
fi
CLI_PRUNE="$STATE_ROOT/666666666666/sessions/session.cli-empty"
mkdir -p "$CLI_PRUNE/home" "$CLI_PRUNE/work"
out="$(bash "$LAUNCHER" overlays prune 2>&1)"
if [[ ! -e "$CLI_PRUNE" ]] && echo "$out" | grep -q "removed"; then
    ok "cli: 'overlays prune' removes a stale empty layer"
else
    bad "cli: 'overlays prune' ($out)"
fi
if bash "$LAUNCHER" overlays prune --older-than nope >/dev/null 2>&1; then
    bad "cli: 'overlays prune' accepted an invalid duration"
else
    ok "cli: 'overlays prune' refuses an invalid duration"
fi
if bash "$LAUNCHER" overlays bogus >/dev/null 2>&1; then
    bad "cli: unknown overlays action was accepted"
else
    ok "cli: unknown overlays action is rejected"
fi

echo
echo "$pass passed, $fail failed, $skip skipped"
[[ "$fail" -eq 0 ]]