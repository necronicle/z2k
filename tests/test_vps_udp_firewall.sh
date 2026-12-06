#!/bin/sh
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
export TMP

PASSED=0
FAILED=0

pass() { PASSED=$((PASSED + 1)); printf '[PASS] %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf '[FAIL] %s\n' "$1"; }

cat > "$TMP/iptables" <<'PY'
#!/usr/bin/env python3
import json
import os
import shlex
import sys
from pathlib import Path

p = Path(os.environ['TMP']) / 'live.json'
log_p = Path(os.environ['TMP']) / 'ipt_calls.log'
s = json.loads(p.read_text())
args = sys.argv[1:]
with log_p.open('a') as f:
    f.write(' '.join(args) + '\n')

if args == ['-w', '-S', 'OUTPUT']:
    print('\n'.join(s))
elif args[:4] == ['-w', '-I', 'OUTPUT', '1']:
    rule = args[4:]
    # Normalize as kernel iptables-save prints (-p udp -m udp ...)
    out = ['-A', 'OUTPUT']
    i = 0
    while i < len(rule):
        if rule[i] == '-p' and i + 1 < len(rule) and rule[i + 1] == 'udp':
            out.extend(['-p', 'udp', '-m', 'udp'])
            i += 2
        else:
            out.append(rule[i])
            i += 1
    s.insert(0, shlex.join(out))
elif args[:3] == ['-w', '-D', 'OUTPUT']:
    target = ['-A', *args[2:]]
    idx = next(i for i, line in enumerate(s) if shlex.split(line) == target)
    s.pop(idx)
else:
    raise RuntimeError(f'unexpected iptables args: {args!r}')

p.write_text(json.dumps(s))
PY

cat > "$TMP/restore" <<'SH'
#!/bin/sh
[ "${1:-}" = "--test" ] || exit 1
cat > /dev/null
SH

chmod +x "$TMP/iptables" "$TMP/restore"

FW="$ROOT/vps/bin/telegram-udp-firewall.sh"
CIDRS="$ROOT/vps/config/z2k/telegram-udp-cidrs.txt"

# 1. Invalid CLI args rejected with exit 2
if sh "$FW" --bogus >/dev/null 2>&1; then
    fail "invalid argument should fail"
else
    pass "invalid CLI flag rejected cleanly"
fi

# 2. Seed rules.v4 + live OUTPUT (with QUIC DROP anchor, unrelated rule, and stale/misplaced rules)
python3 - "$CIDRS" <<'PY'
import json
import os
from pathlib import Path
import sys

root = Path(os.environ['TMP'])
prefixes = [s for s in Path(sys.argv[1]).read_text().split() if s and not s.startswith('#')]
assert len(prefixes) == 10, prefixes

anchor = '-A OUTPUT -p udp -m udp --dport 443 -j DROP'
other = '-A OUTPUT -p tcp --dport 443 -m comment --comment unrelated -j ACCEPT'
stale = '-A OUTPUT -d 1.2.3.0/24 -p udp -m udp --dport 443 -m owner --uid-owner 999 -m comment --comment z2k-telegram-udp -j ACCEPT'
misplaced = f'-A OUTPUT -d {prefixes[0]} -p udp -m udp --dport 443 -m owner --uid-owner 65534 -m comment --comment z2k-telegram-udp -j ACCEPT'

(root / 'rules').write_text('*filter\n' + '\n'.join([stale, anchor, other]) + '\nCOMMIT\n')
(root / 'rules').chmod(0o600)
(root / 'orig_clean').write_text('*filter\n' + '\n'.join([anchor, other]) + '\nCOMMIT\n')
# Live has stale + anchor + misplaced AFTER DROP
(root / 'live.json').write_text(json.dumps([stale, anchor, misplaced, other]))
PY

RULES_FILE="$TMP/rules" CIDRS_FILE="$CIDRS" RELAY_UID=65534 IPTABLES="$TMP/iptables" IPTABLES_RESTORE="$TMP/restore" \
    sh "$FW" --apply >/dev/null

python3 - "$CIDRS" <<'PY'
import json
import os
import stat
import sys
from pathlib import Path

root = Path(os.environ['TMP'])
prefixes = [s for s in Path(sys.argv[1]).read_text().split() if s and not s.startswith('#')]
rules_txt = (root / 'rules').read_text().splitlines()
anchor = '-A OUTPUT -p udp -m udp --dport 443 -j DROP'
other = '-A OUTPUT -p tcp --dport 443 -m comment --comment unrelated -j ACCEPT'

expected_rules = [
    f'-A OUTPUT -d {p} -p udp -m udp --dport 443 -m owner --uid-owner 65534 -m comment --comment z2k-telegram-udp -j ACCEPT'
    for p in prefixes
]
assert rules_txt == ['*filter', *expected_rules, anchor, other, 'COMMIT'], rules_txt
assert stat.S_IMODE((root / 'rules').stat().st_mode) == 0o600
assert (root / 'rules.z2k-udp.bak').exists()

live = json.loads((root / 'live.json').read_text())
assert len(live) == len(prefixes) + 2, live
drop_idx = live.index(anchor)
assert drop_idx == len(prefixes), f'all exceptions must precede DROP: {live}'
for i, p in enumerate(prefixes):
    assert f'-d {p} ' in live[i] and '--uid-owner 65534' in live[i], live[i]
assert live[-1] == other
PY
pass "--apply inserts all 10 CIDRs before UDP/443 DROP and removes stale/misplaced rules"

# 3. Second --apply pass must be strictly idempotent (zero -I / -D calls)
: > "$TMP/ipt_calls.log"
RULES_FILE="$TMP/rules" CIDRS_FILE="$CIDRS" RELAY_UID=65534 IPTABLES="$TMP/iptables" IPTABLES_RESTORE="$TMP/restore" \
    sh "$FW" --apply >/dev/null

if grep -qE -- ' -(I|D) ' "$TMP/ipt_calls.log"; then
    fail "second --apply was not idempotent: $(cat "$TMP/ipt_calls.log")"
else
    pass "second --apply is strictly idempotent with zero iptables mutations"
fi

# 4. --retire cleanly removes only tagged exceptions even without RELAY_UID / nobody lookup
RULES_FILE="$TMP/rules" CIDRS_FILE="$CIDRS" IPTABLES="$TMP/iptables" IPTABLES_RESTORE="$TMP/restore" \
    sh "$FW" --retire >/dev/null

if cmp -s "$TMP/rules" "$TMP/orig_clean"; then
    pass "--retire restores clean rules.v4 preserving UDP/443 DROP and unrelated rules"
else
    fail "--retire did not restore clean rules.v4"
fi

python3 - <<'PY'
import json, os, stat
from pathlib import Path
root = Path(os.environ['TMP'])
live = json.loads((root / 'live.json').read_text())
assert live == [
    '-A OUTPUT -p udp -m udp --dport 443 -j DROP',
    '-A OUTPUT -p tcp --dport 443 -m comment --comment unrelated -j ACCEPT',
], live
assert stat.S_IMODE((root / 'rules').stat().st_mode) == 0o600
assert (root / 'rules.z2k-udp-retired.bak').exists()
PY
pass "--retire cleans live OUTPUT, keeps permissions 0600, and creates retirement backup"

# 5. Alternative anchor (-p udp --dport 443 without -m udp) works too
printf '*filter\n-A OUTPUT -p udp --dport 443 -j DROP\nCOMMIT\n' > "$TMP/rules2"
chmod 600 "$TMP/rules2"
printf '["-A OUTPUT -p udp --dport 443 -j DROP"]\n' > "$TMP/live.json"
RULES_FILE="$TMP/rules2" CIDRS_FILE="$CIDRS" RELAY_UID=65534 IPTABLES="$TMP/iptables" IPTABLES_RESTORE="$TMP/restore" \
    sh "$FW" --apply >/dev/null
if grep -q -- '--comment z2k-telegram-udp -j ACCEPT' "$TMP/rules2"; then
    pass "--apply supports anchor without explicit -m udp"
else
    fail "--apply failed on anchor without explicit -m udp"
fi

printf 'Results: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
