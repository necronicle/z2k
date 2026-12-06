#!/bin/sh
# Manage scoped Telegram UDP/443 egress exceptions for the nobody-owned relay
# ahead of the existing general QUIC block, or cleanly retire them with --retire.
# Preserves every unrelated live and persistent iptables rule and file permissions.
set -eu

MODE="${1:-}"
case "$MODE" in
    --apply|--retire) ;;
    *) echo "usage: $0 {--apply|--retire}" >&2; exit 2 ;;
esac

CIDRS_FILE=${CIDRS_FILE:-/etc/z2k/telegram-udp-cidrs.txt}
RULES_FILE=${RULES_FILE:-/etc/iptables/rules.v4}
IPTABLES=${IPTABLES:-iptables}
IPTABLES_RESTORE=${IPTABLES_RESTORE:-iptables-restore}
if [ "$MODE" = "--apply" ]; then
    RELAY_UID=${RELAY_UID:-$(id -u nobody)}
else
    RELAY_UID=${RELAY_UID:-0}
fi

tmp=$(mktemp "${RULES_FILE}.udp.XXXXXX")
trap 'rm -f "$tmp"' EXIT HUP INT TERM

python3 - "$MODE" "$RULES_FILE" "$CIDRS_FILE" "$RELAY_UID" "$tmp" <<'PY'
import ipaddress
import shlex
import sys
from pathlib import Path

mode, rules_path, cidrs_path, uid, out_path = sys.argv[1:]
lines = Path(rules_path).read_text().splitlines()

def owned(line: str) -> bool:
    words = shlex.split(line)
    return any(words[i:i+2] == ['--comment', 'z2k-telegram-udp'] for i in range(len(words) - 1))

cleaned = [s for s in lines if not owned(s)]

if mode == '--apply':
    assert uid.isdecimal(), 'non-numeric relay UID'
    raw_cidrs = [
        line.split('#', 1)[0].strip()
        for line in Path(cidrs_path).read_text().splitlines()
    ]
    prefixes = [str(ipaddress.IPv4Network(s)) for s in raw_cidrs if s]
    assert prefixes and len(set(prefixes)) == len(prefixes)
    anchors = {
        '-A OUTPUT -p udp -m udp --dport 443 -j DROP',
        '-A OUTPUT -p udp --dport 443 -j DROP',
    }
    matches = [i for i, s in enumerate(cleaned) if s in anchors]
    assert len(matches) == 1, 'expected exactly one existing UDP/443 block'
    idx = matches[0]
    extra = [
        f'-A OUTPUT -d {p} -p udp -m udp --dport 443 -m owner --uid-owner {uid} -m comment --comment z2k-telegram-udp -j ACCEPT'
        for p in prefixes
    ]
    cleaned[idx:idx] = extra

Path(out_path).write_text('\n'.join(cleaned) + '\n')
PY

"$IPTABLES_RESTORE" --test < "$tmp"

if [ "$MODE" = "--retire" ]; then
    # Parse save output as arguments, never eval shell text from a rule.
    python3 - "$IPTABLES" <<'PY'
import shlex
import subprocess
import sys

ipt = sys.argv[1]
for line in subprocess.check_output([ipt, '-w', '-S', 'OUTPUT'], text=True).splitlines():
    words = shlex.split(line)
    if words[:2] != ['-A', 'OUTPUT']:
        continue
    if not any(words[i:i+2] == ['--comment', 'z2k-telegram-udp'] for i in range(len(words) - 1)):
        continue
    subprocess.run([ipt, '-w', '-D', *words[1:]], check=True)
PY
else
    python3 - "$IPTABLES" "$CIDRS_FILE" "$RELAY_UID" <<'PY'
import ipaddress
import shlex
import subprocess
import sys
from pathlib import Path

ipt, cidrs_path, uid = sys.argv[1:]
raw_cidrs = [
    line.split('#', 1)[0].strip()
    for line in Path(cidrs_path).read_text().splitlines()
]
prefixes = [str(ipaddress.IPv4Network(s)) for s in raw_cidrs if s]
wanted = set(prefixes)

live_lines = subprocess.check_output([ipt, '-w', '-S', 'OUTPUT'], text=True).splitlines()

def is_drop_443(words):
    return (
        words[:2] == ['-A', 'OUTPUT']
        and any(words[i:i+2] == ['-p', 'udp'] for i in range(len(words) - 1))
        and any(words[i:i+2] == ['--dport', '443'] for i in range(len(words) - 1))
        and any(words[i:i+2] == ['-j', 'DROP'] for i in range(len(words) - 1))
    )

def rule_cidr(words):
    for i in range(len(words) - 1):
        if words[i] == '-d':
            try:
                return str(ipaddress.IPv4Network(words[i + 1], strict=False))
            except ValueError:
                return None
    return None

def rule_uid(words):
    for i in range(len(words) - 1):
        if words[i] == '--uid-owner':
            return words[i + 1]
    return None

drop_idx = next((i for i, l in enumerate(live_lines) if is_drop_443(shlex.split(l))), len(live_lines))
present_before_drop = set()

for i, line in enumerate(live_lines):
    words = shlex.split(line)
    if words[:2] != ['-A', 'OUTPUT']:
        continue
    if not any(words[j:j+2] == ['--comment', 'z2k-telegram-udp'] for j in range(len(words) - 1)):
        continue
    c = rule_cidr(words)
    u = rule_uid(words)
    if (
        i < drop_idx
        and c in wanted
        and u == uid
        and c not in present_before_drop
        and any(words[j:j+2] == ['-j', 'ACCEPT'] for j in range(len(words) - 1))
    ):
        present_before_drop.add(c)
    else:
        subprocess.run([ipt, '-w', '-D', *words[1:]], check=True)

for cidr in reversed(prefixes):
    if cidr in present_before_drop:
        continue
    subprocess.run([
        ipt, '-w', '-I', 'OUTPUT', '1',
        '-d', cidr, '-p', 'udp', '--dport', '443',
        '-m', 'owner', '--uid-owner', uid,
        '-m', 'comment', '--comment', 'z2k-telegram-udp',
        '-j', 'ACCEPT',
    ], check=True)
PY
fi

if ! cmp -s "$tmp" "$RULES_FILE"; then
    bak="$RULES_FILE.z2k-udp.bak"
    [ "$MODE" = "--retire" ] && bak="$RULES_FILE.z2k-udp-retired.bak"
    [ -e "$bak" ] || cp -p "$RULES_FILE" "$bak"
    python3 - "$RULES_FILE" "$tmp" <<'PYMODE'
import os
import stat
import sys

src, dst = sys.argv[1:]
s = os.stat(src)
os.chmod(dst, stat.S_IMODE(s.st_mode))
os.chown(dst, s.st_uid, s.st_gid)
PYMODE
    mv "$tmp" "$RULES_FILE"
fi

if [ "$MODE" = "--retire" ]; then
    echo 'Retired Telegram UDP exceptions removed'
else
    echo 'Telegram UDP/443: scoped relay exception installed and persisted'
fi
