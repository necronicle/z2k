#!/bin/sh
# Verify that S99zapret2.new excludes Telegram server UDP from NFQUEUE desync
# ONLY when Z2K_TG_UDP_RELAY=1, without altering TCP rules or stock Z2K_TG_UDP_RELAY=0 output.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/z2k-tg-nfq.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
export TMP

PASSED=0
FAILED=0
pass() { PASSED=$((PASSED + 1)); printf '[PASS] %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf '[FAIL] %s\n' "$1"; }

# Extract real production functions from files/S99zapret2.new so tests guard
# the actual script implementation rather than copied helpers.
python3 - "$ROOT/files/S99zapret2.new" "$TMP/fw_funcs.sh" <<'PY'
import sys
from pathlib import Path

src = Path(sys.argv[1]).read_text().splitlines()
out = []
capturing = False
for line in src:
    if line.startswith('z2k_tg_nfq_exclude()') or line.startswith('z2k_inbound_forward_tx()'):
        capturing = True
    elif line.startswith('z2k_udp_masquerade_fix_start()'):
        break
    if capturing:
        out.append(line)
Path(sys.argv[2]).write_text('\n'.join(out) + '\n')
PY

cat > "$TMP/harness.sh" <<'SH'
#!/bin/sh
set -eu
ROOT="$1"
TMP="$2"

ZAPRET_BASE="$TMP/zapret2"
DISABLE_IPV4=0
DISABLE_IPV6=0
DESYNC_MARK="0x40000000"
Z2K_CONNMARK_OK4=0
Z2K_CONNMARK_OK6=0
Z2K_CONNMARK_EXCLUDE="0x20000000/0x20000000"
IPSET_EXCLUDE="-m set ! --match-set nozapret"
IPSET_EXCLUDE6="-m set ! --match-set nozapret6"
TG_PROXY_USER_DISABLED="${TG_PROXY_USER_DISABLED:-0}"

ipt_print_op() { :; }
ipt_mark_filter() { printf '%s' "-m mark --mark 0x0/0x0"; }
log_call() {
    _tag="$1"; shift
    {
        printf '%s' "$_tag"
        for _a in "$@"; do
            printf ' | %s' "$_a"
        done
        printf '\n'
    } >> "$TMP/calls.log"
}
ipt_add_del() { log_call "IPT4" "$@"; }
ipt6_add_del() { log_call "IPT6" "$@"; }
_ipt_locked() { "$@"; }
_ipt_add() { log_call "INB_ADD" "$@"; }
_ipt_del() { log_call "INB_DEL" "$@"; }
_ipt_cmd() { log_call "INB_CMD" "$@"; }
ipset() { return 0; }
logger() { :; }

. "$TMP/fw_funcs.sh"

: > "$TMP/calls.log"
"$3" "$4" "$5" "$6" "$7"
SH
chmod +x "$TMP/harness.sh"

mkdir -p "$TMP/zapret2"
cp "$ROOT/files/z2k-tg-redirect.sh" "$TMP/zapret2/z2k-tg-redirect.sh"

run_case() {
    sh "$TMP/harness.sh" "$ROOT" "$TMP" "$1" "$2" "$3" "$4" "$5"
}

# 1. Default-off (Z2K_TG_UDP_RELAY=0): exact stock rules without z2k_tg_dc exclusion
printf 'Z2K_TG_UDP_RELAY=0\n' > "$TMP/zapret2/config"
run_case _fw_nfqws_post4 1 "-p udp --dport 443" 200 eth3
if ! grep -q 'z2k_tg_dc' "$TMP/calls.log" \
   && grep -Fq 'IPT4 | 1 | POSTROUTING | -t | mangle | -o | eth3 | -m | mark | --mark | 0x0/0x0 | -m | mark | ! | --mark | 0x40000000/0x40000000 | -p | udp | --dport | 443 | -m | set | ! | --match-set | nozapret | dst | -j | NFQUEUE | --queue-num | 200 | --queue-bypass' "$TMP/calls.log"; then
    pass "Z2K_TG_UDP_RELAY=0 keeps post4 UDP NFQUEUE rule identical to stock"
else
    fail "Z2K_TG_UDP_RELAY=0 altered post4 rule: $(cat "$TMP/calls.log")"
fi

run_case _fw_nfqws_pre6 1 "-p udp --sport 443" 201 eth3
if ! grep -q 'z2k_tg_dc6' "$TMP/calls.log"; then
    pass "Z2K_TG_UDP_RELAY=0 keeps pre6 UDP NFQUEUE rule free of z2k_tg_dc6"
else
    fail "Z2K_TG_UDP_RELAY=0 unexpectedly added z2k_tg_dc6"
fi

# 2. Enabled (Z2K_TG_UDP_RELAY=1): UDP excluded on all 4 builders with proper word splitting, TCP untouched
printf 'Z2K_TG_UDP_RELAY=1\n' > "$TMP/zapret2/config"

run_case _fw_nfqws_post4 1 "-p udp --dport 443" 200 eth3
if grep -Fq '| nozapret | dst | -m | set | ! | --match-set | z2k_tg_dc | dst | -j | NFQUEUE' "$TMP/calls.log"; then
    pass "Z2K_TG_UDP_RELAY=1 excludes z2k_tg_dc dst in post4 UDP rule (word-split cleanly)"
else
    fail "post4 UDP exclusion wrong: $(cat "$TMP/calls.log")"
fi

run_case _fw_nfqws_post6 1 "-p udp --dport 443" 200 eth3
if grep -Fq '| nozapret6 | dst | -m | set | ! | --match-set | z2k_tg_dc6 | dst | -j | NFQUEUE' "$TMP/calls.log"; then
    pass "Z2K_TG_UDP_RELAY=1 excludes z2k_tg_dc6 dst in post6 UDP rule"
else
    fail "post6 UDP exclusion wrong: $(cat "$TMP/calls.log")"
fi

run_case _fw_nfqws_pre4 1 "-p udp --sport 443" 201 eth3
if grep -Fq 'IPT4 | 1 | INPUT | -t | mangle | -i | eth3 | -p | udp | --sport | 443 | -m | set | ! | --match-set | nozapret | src | -m | set | ! | --match-set | z2k_tg_dc | src | -j | NFQUEUE' "$TMP/calls.log" \
   && grep -Fq 'INB_ADD | 4 | -I | FORWARD | -t | mangle | -i | eth3 | -p | udp | --sport | 443 | -m | set | ! | --match-set | nozapret | src | -m | set | ! | --match-set | z2k_tg_dc | src | -j | NFQUEUE' "$TMP/calls.log"; then
    pass "Z2K_TG_UDP_RELAY=1 excludes z2k_tg_dc src in pre4 INPUT and FORWARD"
else
    fail "pre4 UDP exclusion wrong: $(cat "$TMP/calls.log")"
fi

run_case _fw_nfqws_pre6 1 "-p udp --sport 443" 201 eth3
if grep -Fq '| nozapret6 | src | -m | set | ! | --match-set | z2k_tg_dc6 | src | -j | NFQUEUE' "$TMP/calls.log"; then
    pass "Z2K_TG_UDP_RELAY=1 excludes z2k_tg_dc6 src in pre6 INPUT and FORWARD"
else
    fail "pre6 UDP exclusion wrong: $(cat "$TMP/calls.log")"
fi

# TCP must never get Telegram UDP exclusion
for fn in _fw_nfqws_post4 _fw_nfqws_post6 _fw_nfqws_pre4 _fw_nfqws_pre6; do
    run_case "$fn" 1 "-p tcp --dport 443" 200 eth3
    if grep -q 'z2k_tg_dc' "$TMP/calls.log"; then
        fail "$fn unexpectedly excluded Telegram ipset on TCP: $(cat "$TMP/calls.log")"
    else
        pass "$fn leaves TCP rules unmodified when Z2K_TG_UDP_RELAY=1"
    fi
done

# 3. No-interface branch ($4="") and TG_PROXY_USER_DISABLED=1 on add
run_case _fw_nfqws_post4 1 "-p udp --dport 443" 200 ""
if grep -Fq 'IPT4 | 1 | POSTROUTING | -t | mangle | -m | mark | --mark | 0x0/0x0' "$TMP/calls.log" \
   && grep -Fq '| z2k_tg_dc | dst |' "$TMP/calls.log"; then
    pass "post4 excludes z2k_tg_dc even when wan iface list is empty"
else
    fail "post4 no-iface branch wrong: $(cat "$TMP/calls.log")"
fi

TG_PROXY_USER_DISABLED=1 run_case _fw_nfqws_post4 1 "-p udp --dport 443" 200 eth3
if ! grep -q 'z2k_tg_dc' "$TMP/calls.log"; then
    pass "TG_PROXY_USER_DISABLED=1 skips exclusion on rule add"
else
    fail "TG_PROXY_USER_DISABLED=1 added exclusion unexpectedly"
fi

# 4. Toggling Z2K_TG_UDP_RELAY 1 -> 0 and stopping ($1=0) cleans BOTH plain and excluded rules via word-split alt_rule
printf 'Z2K_TG_UDP_RELAY=0\n' > "$TMP/zapret2/config"
for fn in _fw_nfqws_post4 _fw_nfqws_post6 _fw_nfqws_pre4 _fw_nfqws_pre6; do
    TG_PROXY_USER_DISABLED=1 run_case "$fn" 0 "-p udp --dport 443" 200 eth3
    if grep -Eq '\| --match-set \| z2k_tg_dc6? \| (src|dst) \| -j \| NFQUEUE' "$TMP/calls.log" \
       && [ "$(grep -c -E '^(IPT4 \| 0|IPT6 \| 0)' "$TMP/calls.log")" -ge 2 ]; then
        pass "$fn stop deletes both plain rule and previously added word-split alt_rule after 1->0 toggle"
    else
        fail "$fn stop failed alt_rule word-split deletion: $(cat "$TMP/calls.log")"
    fi
done

printf '\nResults: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
