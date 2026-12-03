#!/bin/sh
# tests/test_lua_guard_mutants.sh — мутационная проверка защитных механизмов Lua:
# на временной копии портится критический инвариант и проверяется, что Lua-сьют падает.
# POSIX sh + lua5.3/lua/luajit (без зависимости от zapret2-z2k-fork и GNU coreutils).

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

LUA="${LUA:-}"
if [ -z "$LUA" ]; then
    for cand in lua5.3 lua5.4 lua luajit lua5.1; do
        if command -v "$cand" >/dev/null 2>&1; then
            LUA="$cand"
            break
        fi
    done
fi

if [ -z "$LUA" ]; then
    printf "[PASS] lua_guard_mutants: skipped (lua not installed locally)\n"
    exit 0
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/z2k-lua-mut.XXXXXX") || exit 1
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT INT TERM

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf "[PASS] %s\n" "$1"; }
fail() { FAIL=$((FAIL + 1)); printf "[FAIL] %s\n" "$1"; }

SEQ=0

lua_replace() {
    MUT_PATH="$1" MUT_FRM="$2" MUT_TO="$3" "$LUA" -e '
        local path = assert(os.getenv("MUT_PATH"))
        local frm = assert(os.getenv("MUT_FRM"))
        local to = assert(os.getenv("MUT_TO"))
        local f = assert(io.open(path, "rb"))
        local s = f:read("*a")
        f:close()
        local i, j = s:find(frm, 1, true)
        if not i then os.exit(2) end
        local out = s:sub(1, i - 1) .. to .. s:sub(j + 1)
        local wf = assert(io.open(path, "wb"))
        wf:write(out)
        wf:close()
    '
}

run_persist_mutant() {
    desc="$1"; frm="$2"; to="$3"
    SEQ=$((SEQ + 1))
    mdir="$WORK/m.$SEQ"
    mkdir -p "$mdir/files/lua" "$mdir/tests" "$mdir/st" "$mdir/fb"
    cp "$PROJECT_ROOT/files/lua/z2k-state-persist.lua" "$mdir/files/lua/"
    cp "$PROJECT_ROOT/tests/test_z2k_state_persist.lua" "$mdir/tests/"

    lua_replace "$mdir/files/lua/z2k-state-persist.lua" "$frm" "$to"
    rc=$?
    if [ "$rc" -eq 2 ]; then
        fail "stale mutant (anchor not found): $desc"
        return
    elif [ "$rc" -ne 0 ]; then
        fail "mutant patch error ($rc): $desc"
        return
    fi

    if (
        cd "$mdir" || exit 1
        Z2K_STATE_DIR_OVERRIDE="$mdir/st" \
        Z2K_AUTOCIRCULAR_FALLBACK_OVERRIDE="$mdir/fb" \
            "$LUA" tests/test_z2k_state_persist.lua >/dev/null 2>&1
    ); then
        fail "survived: $desc"
    else
        pass "killed: $desc"
    fi
}

# Baseline: немодифицированный сьют обязан проходить.
mkdir -p "$WORK/base/files/lua" "$WORK/base/tests" "$WORK/base/st" "$WORK/base/fb"
cp "$PROJECT_ROOT/files/lua/z2k-state-persist.lua" "$WORK/base/files/lua/"
cp "$PROJECT_ROOT/tests/test_z2k_state_persist.lua" "$WORK/base/tests/"
if (
    cd "$WORK/base" || exit 1
    Z2K_STATE_DIR_OVERRIDE="$WORK/base/st" \
    Z2K_AUTOCIRCULAR_FALLBACK_OVERRIDE="$WORK/base/fb" \
        "$LUA" tests/test_z2k_state_persist.lua >/dev/null 2>&1
); then
    pass "baseline test_z2k_state_persist.lua passes before mutations"
else
    fail "baseline test_z2k_state_persist.lua failed"
fi

run_persist_mutant \
    "auto_pinned burst protection disabled (AUTO_PIN_FAIL_ROUNDS 2->1)" \
    "local AUTO_PIN_FAIL_ROUNDS = 2" \
    "local AUTO_PIN_FAIL_ROUNDS = 1"

run_persist_mutant \
    "neutral connection falsely arms auto_pinned" \
    "if same_strat and not neutral_after and not server_active_after then" \
    "if same_strat and not server_active_after then"

# PR 3: мутанты автопилота YouTube / preflight / stall_guard.
if [ -f "$PROJECT_ROOT/files/lua/z2k-gv-autopilot.lua" ] && [ -f "$PROJECT_ROOT/tests/test_z2k_gv_autopilot.lua" ]; then
    mkdir -p "$WORK/ap-base/files/lua" "$WORK/ap-base/tests"
    cp "$PROJECT_ROOT/files/lua/z2k-quic-reject.lua" \
       "$PROJECT_ROOT/files/lua/z2k-gv-autopilot.lua" \
       "$PROJECT_ROOT/files/lua/z2k-preflight.lua" \
       "$WORK/ap-base/files/lua/"
    cp "$PROJECT_ROOT/tests/test_z2k_gv_autopilot.lua" \
       "$PROJECT_ROOT/tests/test_z2k_gv_autopilot_edge.lua" \
       "$WORK/ap-base/tests/"

    if (
        cd "$WORK/ap-base" || exit 1
        TMPDIR="$WORK/ap-base" "$LUA" tests/test_z2k_gv_autopilot.lua >/dev/null 2>&1 \
            && TMPDIR="$WORK/ap-base" "$LUA" tests/test_z2k_gv_autopilot_edge.lua >/dev/null 2>&1
    ); then
        pass "baseline test_z2k_gv_autopilot.lua + edge passes before mutations"
    else
        fail "baseline test_z2k_gv_autopilot.lua + edge failed"
    fi

    run_autopilot_mutant() {
        desc="$1"; relfile="$2"; frm="$3"; to="$4"
        SEQ=$((SEQ + 1))
        mdir="$WORK/m.$SEQ"
        cp -R "$WORK/ap-base" "$mdir"

        lua_replace "$mdir/$relfile" "$frm" "$to"
        rc=$?
        if [ "$rc" -eq 2 ]; then
            fail "stale mutant (anchor not found): $desc"
            return
        elif [ "$rc" -ne 0 ]; then
            fail "mutant patch error ($rc): $desc"
            return
        fi

        if (
            cd "$mdir" || exit 1
            TMPDIR="$mdir" "$LUA" tests/test_z2k_gv_autopilot.lua >/dev/null 2>&1 \
                && TMPDIR="$mdir" "$LUA" tests/test_z2k_gv_autopilot_edge.lua >/dev/null 2>&1
        ); then
            fail "survived: $desc"
        else
            pass "killed: $desc"
        fi
    }

    run_autopilot_mutant \
        "Safety Fuse disabled (usable>=0 sends RST during total outage)" \
        "files/lua/z2k-gv-autopilot.lua" \
        "return ((header.usable_v4 or 0) + (header.usable_v6 or 0)) >= 1" \
        "return ((header.usable_v4 or 0) + (header.usable_v6 or 0)) >= 0"

    run_autopilot_mutant \
        "Play/GFE TCP fast-fail protection removed" \
        "files/lua/z2k-gv-autopilot.lua" \
        'if entry.kind ~= "google" and entry.kind ~= "isp" then' \
        'if entry.kind == "never" then'

    run_autopilot_mutant \
        "stalled_ggc quarantines sole usable node" \
        "files/lua/z2k-gv-autopilot.lua" \
        "and usable_total >= 2" \
        "and usable_total >= 1"

    run_autopilot_mutant \
        "gvsub Google Contour-2 probe skips z2k_preflight" \
        "files/lua/z2k-preflight.lua" \
        'and (not ap_entry or ap_entry.kind ~= "google") then' \
        "and true then"
fi

printf "\nPASSED: %d\nFAILED: %d\n" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
