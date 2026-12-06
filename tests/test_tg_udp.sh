#!/bin/sh
# Unit and integration tests for opt-in Telegram UDP call relay routing
# (z2k-tg-redirect.sh, S98tg-tunnel, z2k-tg-watchdog.sh, 90-z2k-tg-redirect.sh,
# and lib/config_official.sh Z2K_TG_UDP_RELAY toggle persistence).
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/z2k-tg-udp.XXXXXX")
cleanup() {
    if [ -f "$TMP/sb/run/tg-tunnel.pid" ]; then
        _sp=$(cat "$TMP/sb/run/tg-tunnel.pid" 2>/dev/null || true)
        [ -n "${_sp:-}" ] && kill "$_sp" 2>/dev/null || true
    fi
    if [ -f "$TMP/sb/fake_daemon.pid" ]; then
        _cp=$(cat "$TMP/sb/fake_daemon.pid" 2>/dev/null || true)
        [ -n "${_cp:-}" ] && kill "$_cp" 2>/dev/null || true
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT HUP INT TERM
export TMP

PASSED=0
FAILED=0

pass() { PASSED=$((PASSED + 1)); printf '[PASS] %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf '[FAIL] %s\n' "$1"; }

assert_true() {
    if eval "$2"; then
        pass "$1"
    else
        fail "$1"
    fi
}

# ------------------------------------------------------------------------------
# 1. Config generator toggle default (0) and preservation across two rebuilds
# ------------------------------------------------------------------------------
(
    MOCK_CFG_DIR="$TMP/cfg_root"
    mkdir -p "$MOCK_CFG_DIR/extra_strats/TCP/YT" \
             "$MOCK_CFG_DIR/extra_strats/TCP/YT_GV" \
             "$MOCK_CFG_DIR/extra_strats/TCP/RKN" \
             "$MOCK_CFG_DIR/extra_strats/UDP/YT" \
             "$MOCK_CFG_DIR/lists" "$MOCK_CFG_DIR/lua"
    echo "youtube.com" > "$MOCK_CFG_DIR/extra_strats/TCP/YT/List.txt"
    echo "googlevideo.com" > "$MOCK_CFG_DIR/extra_strats/TCP/YT_GV/List.txt"
    echo "youtube.com" > "$MOCK_CFG_DIR/extra_strats/UDP/YT/List.txt"
    echo "rutracker.org" > "$MOCK_CFG_DIR/extra_strats/TCP/RKN/List.txt"
    echo "whitelisted.example.com" > "$MOCK_CFG_DIR/lists/whitelist.txt"
    for _p in TCP/YT TCP/YT_GV TCP/RKN; do
        echo "--filter-tcp=443 --filter-l7=tls --lua-desync=circular:fails=3:time=60:key=x --lua-desync=fake:strategy=1" \
            > "$MOCK_CFG_DIR/extra_strats/$_p/Strategy.txt"
    done
    echo "--filter-udp=443 --filter-l7=quic --lua-desync=circular:fails=3:time=60:key=q --lua-desync=fake:strategy=1" \
        > "$MOCK_CFG_DIR/extra_strats/UDP/YT/Strategy.txt"
    printf 'ENABLED=1\n' > "$MOCK_CFG_DIR/config"

    . "$ROOT/lib/utils.sh"
    . "$ROOT/lib/config_official.sh"
    ZAPRET2_DIR="$MOCK_CFG_DIR"
    CONFIG_DIR="$MOCK_CFG_DIR/etc"
    LISTS_DIR="$MOCK_CFG_DIR/lists"
    create_official_config "$MOCK_CFG_DIR/config" >/dev/null 2>&1
    grep -q '^Z2K_TG_UDP_RELAY=0$' "$MOCK_CFG_DIR/config"
) && pass "config_official defaults Z2K_TG_UDP_RELAY=0" || fail "config_official default Z2K_TG_UDP_RELAY=0"

(
    MOCK_CFG_DIR="$TMP/cfg_root2"
    mkdir -p "$MOCK_CFG_DIR/extra_strats/TCP/YT" \
             "$MOCK_CFG_DIR/extra_strats/TCP/YT_GV" \
             "$MOCK_CFG_DIR/extra_strats/TCP/RKN" \
             "$MOCK_CFG_DIR/extra_strats/UDP/YT" \
             "$MOCK_CFG_DIR/lists" "$MOCK_CFG_DIR/lua"
    echo "youtube.com" > "$MOCK_CFG_DIR/extra_strats/TCP/YT/List.txt"
    echo "googlevideo.com" > "$MOCK_CFG_DIR/extra_strats/TCP/YT_GV/List.txt"
    echo "youtube.com" > "$MOCK_CFG_DIR/extra_strats/UDP/YT/List.txt"
    echo "rutracker.org" > "$MOCK_CFG_DIR/extra_strats/TCP/RKN/List.txt"
    echo "whitelisted.example.com" > "$MOCK_CFG_DIR/lists/whitelist.txt"
    for _p in TCP/YT TCP/YT_GV TCP/RKN; do
        echo "--filter-tcp=443 --filter-l7=tls --lua-desync=circular:fails=3:time=60:key=x --lua-desync=fake:strategy=1" \
            > "$MOCK_CFG_DIR/extra_strats/$_p/Strategy.txt"
    done
    echo "--filter-udp=443 --filter-l7=quic --lua-desync=circular:fails=3:time=60:key=q --lua-desync=fake:strategy=1" \
        > "$MOCK_CFG_DIR/extra_strats/UDP/YT/Strategy.txt"
    printf 'ENABLED=1\nZ2K_TG_UDP_RELAY=1\n' > "$MOCK_CFG_DIR/config"

    . "$ROOT/lib/utils.sh"
    . "$ROOT/lib/config_official.sh"
    ZAPRET2_DIR="$MOCK_CFG_DIR"
    CONFIG_DIR="$MOCK_CFG_DIR/etc"
    LISTS_DIR="$MOCK_CFG_DIR/lists"
    create_official_config "$MOCK_CFG_DIR/config" >/dev/null 2>&1
    create_official_config "$MOCK_CFG_DIR/config" >/dev/null 2>&1
    [ "$(grep -c '^Z2K_TG_UDP_RELAY=' "$MOCK_CFG_DIR/config")" = "1" ] && grep -q '^Z2K_TG_UDP_RELAY=1$' "$MOCK_CFG_DIR/config"
) && pass "config_official preserves Z2K_TG_UDP_RELAY=1 across two rebuilds without duplication" \
  || fail "config_official did not preserve Z2K_TG_UDP_RELAY=1 across two rebuilds"

# ------------------------------------------------------------------------------
# 2. Stateful ip/iptables/ip6tables/ipset mock for z2k-tg-redirect.sh
# ------------------------------------------------------------------------------
cat > "$TMP/netmock.py" <<'PY'
import json
import os
import sys
from pathlib import Path

p = Path(os.environ['TMP']) / 'state.json'
s = json.loads(p.read_text()) if p.exists() else {
    'rules': [], 'chains': [], 'routes': [], 'policy': [], 'ipsets': {}, 'links': ['z2ktg0']
}

a = sys.argv[1:]
kind = a.pop(0)
rc = 0

if kind == 'ip':
    fam = a.pop(0) if a and a[0] in ('-4', '-6') else ''
    if a[:2] == ['link', 'show']:
        if len(a) > 2 and a[2] not in s['links']:
            rc = 1
    elif a[:2] == ['link', 'set']:
        pass
    elif a[:2] == ['route', 'replace']:
        if fam == '-6' and os.environ.get('FAIL6_ROUTE') == '1':
            rc = 1
        else:
            dst = a[3] if len(a) > 3 and a[2] == 'throw' else a[2]
            tab = a[a.index('table') + 1] if 'table' in a else 'main'
            s['routes'] = [
                v for v in s['routes']
                if not (v[0] == fam and (v[1][3] if v[1][2] == 'throw' else v[1][2]) == dst and (v[1][v[1].index('table') + 1] if 'table' in v[1] else 'main') == tab)
            ]
            s['routes'].append([fam, a])
    elif a[:2] == ['route', 'flush']:
        tab = a[-1]
        s['routes'] = [v for v in s['routes'] if not (v[0] == fam and v[1][-1] == tab)]
    elif a[:2] == ['rule', 'show']:
        if fam == '-6' and os.environ.get('FAIL6_IPT') == '1':
            rc = 1
        else:
            for f, r in s['policy']:
                if f == fam:
                    pref = r[r.index('pref') + 1]
                    fw = r[r.index('fwmark') + 1]
                    tb = r[r.index('table') + 1]
                    print(f'{pref}:\tfrom all fwmark {fw} lookup {tb}')
    elif a[:2] == ['rule', 'add']:
        s['policy'].append([fam, a])
    elif a[:2] == ['rule', 'del']:
        key = [fam, ['rule', 'add'] + a[2:]]
        if key in s['policy']:
            s['policy'].remove(key)
        else:
            rc = 1
    else:
        raise RuntimeError(f'unexpected ip call: {a}')
elif kind == 'ipset':
    op = a[0]
    if op == 'create':
        s['ipsets'].setdefault(a[1], [])
    elif op == 'add':
        s['ipsets'].setdefault(a[1], [])
        if a[2] not in s['ipsets'][a[1]]:
            s['ipsets'][a[1]].append(a[2])
    elif op == 'del':
        if a[1] in s['ipsets'] and a[2] in s['ipsets'][a[1]]:
            s['ipsets'][a[1]].remove(a[2])
else:
    if kind == '6' and os.environ.get('FAIL6_IPT') == '1':
        sys.exit(1)
    tab = 'filter'
    if a and a[0] == '-t':
        tab = a[1]
        a = a[2:]
    op, chain = a[0], a[1]
    rule = a[2:]
    if op == '-I':
        rule = rule[1:]  # drop explicit rule index '1'
    key = [kind, tab, chain, rule]
    ck = [kind, tab, chain]
    if op == '-S':
        if ck not in s['chains'] and chain not in ('PREROUTING', 'INPUT', 'FORWARD', 'OUTPUT', 'POSTROUTING'):
            rc = 1
        else:
            for r in s['rules']:
                if r[:3] == ck:
                    print('-A ' + chain + ' ' + ' '.join(r[3]))
    elif op == '-C':
        rc = 0 if key in s['rules'] else 1
    elif op == '-A':
        s['rules'].append(key)
    elif op == '-I':
        at = next((i for i, r in enumerate(s['rules']) if r[:3] == ck), len(s['rules']))
        s['rules'].insert(at, key)
    elif op == '-D':
        if key in s['rules']:
            s['rules'].remove(key)
        else:
            rc = 1
    elif op == '-N':
        if ck in s['chains']:
            rc = 1
        else:
            s['chains'].append(ck)
    elif op == '-F':
        s['rules'] = [r for r in s['rules'] if r[:3] != ck]
    elif op == '-X':
        if ck in s['chains']:
            s['chains'].remove(ck)
    else:
        raise RuntimeError(f'unexpected ipt call: {kind} {tab} {op} {chain} {rule}')

p.write_text(json.dumps(s))
sys.exit(rc)
PY

reset_mock() {
    rm -f "$TMP/state.json"
    cat > "$TMP/state.json" <<'JSON'
{"rules": [], "chains": [], "routes": [], "policy": [], "ipsets": {}, "links": ["z2ktg0"]}
JSON
}

(
    . "$ROOT/files/z2k-tg-redirect.sh"
    Z2K_TG_UDP_READY="$TMP/tg-udp.ready"
    Z2K_TG_CONFIG="$TMP/cfg"
    Z2K_PROC_NET="$TMP/proc_net"
    mkdir -p "$Z2K_PROC_NET/sys/net/ipv6/conf/all" "$Z2K_PROC_NET/sys/net/ipv6/conf/z2ktg0"
    echo 0 > "$Z2K_PROC_NET/sys/net/ipv6/conf/all/disable_ipv6"
    echo 0 > "$Z2K_PROC_NET/sys/net/ipv6/conf/z2ktg0/disable_ipv6"

    ip() { python3 "$TMP/netmock.py" ip "$@"; }
    ipset() { python3 "$TMP/netmock.py" ipset "$@"; }
    _z2k_tg_ipt() { python3 "$TMP/netmock.py" 4 "$@"; }
    _z2k_tg_ipt6() { python3 "$TMP/netmock.py" 6 "$@"; }
    ip6tables() { _z2k_tg_ipt6 "$@"; }

    # 2a. Z2K_TG_UDP_RELAY=0 must NOT raise UDP routes even when ready file exists
    reset_mock
    printf 'Z2K_TG_UDP_RELAY=0\n' > "$Z2K_TG_CONFIG"
    : > "$Z2K_TG_UDP_READY"
    Z2K_TG_V6_AVAILABLE=1 z2k_tg_udp_ensure
    python3 - <<'CHECK'
import json, os
from pathlib import Path
s = json.loads((Path(os.environ['TMP']) / 'state.json').read_text())
assert not s['policy'] and not s['routes'] and not s['chains'] and not s['rules'], s
assert not (Path(os.environ['TMP']) / 'tg-udp.ready').exists()
CHECK
    printf 'OK_2A\n'

    # 2b. Z2K_TG_UDP_RELAY=1 installs throw default, full-mask fwmark, RETURN guard, FORWARD ACCEPT, removes legacy single-bit rule, preserves native Keenetic mark
    reset_mock
    python3 - <<'SEED'
import json, os
from pathlib import Path
p = Path(os.environ['TMP']) / 'state.json'
s = json.loads(p.read_text())
for f in ('-4', '-6'):
    s['policy'].append([f, ['rule', 'add', 'pref', '89', 'fwmark', '0x8000000/0x8000000', 'table', '988']])
    s['policy'].append([f, ['rule', 'add', 'pref', '90', 'fwmark', '0x0ffffaaa/0xffffffff', 'table', '50']])
s['rules'].append(['4', 'mangle', 'PREROUTING', ['-i', 'eth3', '-j', 'NDM_POLICY']])
p.write_text(json.dumps(s))
SEED
    printf 'Z2K_TG_UDP_RELAY=1\n' > "$Z2K_TG_CONFIG"
    : > "$Z2K_TG_UDP_READY"
    Z2K_TG_V6_AVAILABLE=1 z2k_tg_udp_ensure
    # Run second time for idempotency
    Z2K_TG_V6_AVAILABLE=1 z2k_tg_udp_ensure
    python3 - <<'CHECK'
import json, os
from pathlib import Path
s = json.loads((Path(os.environ['TMP']) / 'state.json').read_text())
for fam in ('-4', '-6'):
    p988 = [r for f, r in s['policy'] if f == fam and r[-1] == '988']
    assert len(p988) == 1, f'expected single full-mask rule for {fam}: {p988}'
    assert p988[0][r_idx := p988[0].index('fwmark') + 1] == '0x8000000/0xffffffff', p988
    # Legacy single-bit mask must be gone, native Keenetic 0x0ffffaaa kept
    assert [r for f, r in s['policy'] if f == fam and '0x8000000/0x8000000' in r] == []
    assert any(f == fam and '0x0ffffaaa/0xffffffff' in r for f, r in s['policy'])
    routes = [r for f, r in s['routes'] if f == fam and r[-1] == '988']
    assert any(r[2:4] == ['throw', 'default'] for r in routes), routes
    expected_n = 10 if fam == '-4' else 4
    dev_routes = [r for r in routes if 'z2ktg0' in r]
    assert len(dev_routes) == expected_n, dev_routes
for f in ('4', '6'):
    zchain = [r[3] for r in s['rules'] if r[:3] == [f, 'mangle', 'Z2K_TG_UDP']]
    assert zchain[0] == ['-m', 'mark', '!', '--mark', '0x0/0xffffffff', '-j', 'RETURN'], zchain
    assert zchain[1] == ['-j', 'MARK', '--set-xmark', '0x8000000/0x8000000'], zchain
    assert zchain[2] == ['-j', 'ACCEPT'], zchain
    fwd = [r[3] for r in s['rules'] if r[:3] == [f, 'filter', 'FORWARD']]
    assert any('-o' in r and 'z2ktg0' in r and 'ACCEPT' in r for r in fwd), fwd
    assert any('-i' in r and 'z2ktg0' in r and 'ESTABLISHED' in r and 'ACCEPT' in r for r in fwd), fwd
CHECK
    printf 'OK_2B\n'

    # 2c. IPv4-only router (Z2K_TG_V6_AVAILABLE=0) succeeds cleanly without ip6tables/ip6 rules
    reset_mock
    : > "$Z2K_TG_UDP_READY"
    Z2K_TG_V6_AVAILABLE=0 z2k_tg_udp_ensure
    python3 - <<'CHECK'
import json, os
from pathlib import Path
s = json.loads((Path(os.environ['TMP']) / 'state.json').read_text())
assert any(f == '-4' and r[-1] == '988' for f, r in s['policy']), s
assert not any(f == '-6' for f, _ in s['policy']), s
assert not any(r[0] == '6' for r in s['rules']), s
CHECK
    printf 'OK_2C\n'

    # 2c2. Disabled IPv6 via /proc sysctl auto-detected cleanly without Z2K_TG_V6_AVAILABLE override
    reset_mock
    : > "$Z2K_TG_UDP_READY"
    echo 1 > "$Z2K_PROC_NET/sys/net/ipv6/conf/all/disable_ipv6"
    ( unset Z2K_TG_V6_AVAILABLE || true; z2k_tg_udp_ensure )
    echo 0 > "$Z2K_PROC_NET/sys/net/ipv6/conf/all/disable_ipv6"
    python3 - <<'CHECK'
import json, os
from pathlib import Path
s = json.loads((Path(os.environ['TMP']) / 'state.json').read_text())
assert any(f == '-4' and r[-1] == '988' for f, r in s['policy']), s
assert not any(f == '-6' for f, _ in s['policy']), s
CHECK
    printf 'OK_2C2\n'

    # 2d. Dual-stack IPv6 partial failure rolls back BOTH IPv6 and IPv4 cleanly and removes ready
    reset_mock
    : > "$Z2K_TG_UDP_READY"
    if FAIL6_ROUTE=1 Z2K_TG_V6_AVAILABLE=1 z2k_tg_udp_ensure 2>/dev/null; then
        exit 1
    fi
    python3 - <<'CHECK'
import json, os
from pathlib import Path
s = json.loads((Path(os.environ['TMP']) / 'state.json').read_text())
assert not s['policy'] and not s['routes'] and not s['chains'] and not s['rules'], s
assert not (Path(os.environ['TMP']) / 'tg-udp.ready').exists()
CHECK
    printf 'OK_2D\n'

    # 2e. Stale mkdir lock recovery (dead PID inside lockdir)
    reset_mock
    : > "$Z2K_TG_UDP_READY"
    sh -c 'exit 0' &
    dead_pid=$!
    wait "$dead_pid"
    mkdir -p "${Z2K_TG_UDP_READY}.lockdir"
    printf '%s\n' "$dead_pid" > "${Z2K_TG_UDP_READY}.lockdir/pid"
    Z2K_TG_V6_AVAILABLE=0 z2k_tg_udp_ensure
    [ ! -d "${Z2K_TG_UDP_READY}.lockdir" ]
    python3 - <<'CHECK'
import json, os
from pathlib import Path
s = json.loads((Path(os.environ['TMP']) / 'state.json').read_text())
assert any(f == '-4' and r[-1] == '988' for f, r in s['policy']), s
CHECK
    printf 'OK_2E\n'

    # 2f. Missing TUN device tears down routes & ready marker on ensure
    sed_tmp='{"rules": [], "chains": [], "routes": [], "policy": [], "ipsets": {}, "links": []}'
    printf '%s' "$sed_tmp" > "$TMP/state.json"
    if Z2K_TG_V6_AVAILABLE=0 z2k_tg_udp_ensure; then
        exit 1
    fi
    [ ! -f "$Z2K_TG_UDP_READY" ]
    printf 'OK_2F\n'
) > "$TMP/part2.out"

for tag in OK_2A OK_2B OK_2C OK_2C2 OK_2D OK_2E OK_2F; do
    if grep -q "^$tag$" "$TMP/part2.out"; then
        pass "z2k-tg-redirect check $tag"
    else
        fail "z2k-tg-redirect check $tag (output: $(cat "$TMP/part2.out"))"
    fi
done

# ------------------------------------------------------------------------------
# 3. S98tg-tunnel, watchdog, and 90-z2k-tg-redirect.sh sandboxed integration
# ------------------------------------------------------------------------------
SB="$TMP/sb"
mkdir -p "$SB/opt/zapret2" "$SB/opt/sbin" "$SB/opt/etc/init.d" "$SB/run" "$SB/z2k-log" "$SB/bin"
CUR_USER=$(id -un)

cat > "$SB/opt/sbin/tg-mtproxy-client" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$SB/client.launches"
trap 'exit 0' TERM INT
while :; do sleep 1; done
EOF
chmod +x "$SB/opt/sbin/tg-mtproxy-client"

cat > "$SB/bin/iptables" <<'SH'
#!/bin/sh
case " $* " in *" -C "*) exit 1 ;; esac
exit 0
SH
cat > "$SB/bin/ip6tables" <<'SH'
#!/bin/sh
case " $* " in *" -C "*) exit 1 ;; esac
exit 0
SH
cat > "$SB/bin/conntrack" <<'SH'
#!/bin/sh
echo "CONNMARK_FLUSH" >> "${SB_TRACE}"
exit 0
SH
cat > "$SB/bin/logger" <<'SH'
#!/bin/sh
exit 0
SH
cat > "$SB/bin/curl" <<'SH'
#!/bin/sh
exit 0
SH
cat > "$SB/bin/pidof" <<'SH'
#!/bin/sh
[ "${1:-}" = "tg-mtproxy-client" ] || exit 1
[ -f "${SB_PID:-}" ] || exit 1
cat "${SB_PID}"
SH
chmod +x "$SB/bin/iptables" "$SB/bin/ip6tables" "$SB/bin/conntrack" "$SB/bin/logger" "$SB/bin/curl" "$SB/bin/pidof"

cat > "$SB/opt/zapret2/z2k-tg-redirect.sh" <<'SH'
z2k_owned_relays_unexclude_legacy() { :; }
z2k_owned_relays_ensure() { echo "OWNED_ENSURE" >> "${SB_TRACE}"; }
z2k_owned_relays_remove() { echo "OWNED_REMOVE" >> "${SB_TRACE}"; }
z2k_tg_ensure_ipset() { return 0; }
z2k_tg_ensure_ipset6() { return 0; }
z2k_tg_rule_present() { return 0; }
z2k_tg_rule6_present() { return 0; }
z2k_tg_ensure_rules() { echo "RULES_ENSURE" >> "${SB_TRACE}"; }
z2k_tg_ensure_rules6() { echo "RULES6_ENSURE" >> "${SB_TRACE}"; }
z2k_tg_remove_rules() { z2k_tg_udp_down; echo "RULES_REMOVE" >> "${SB_TRACE}"; }
z2k_tg_remove_legacy_rules() { :; }
z2k_tg_flush_conntrack() { echo "FLUSH_CONNTRACK" >> "${SB_TRACE}"; }
z2k_tg_udp_ensure() { echo "UDP_ENSURE" >> "${SB_TRACE}"; }
z2k_tg_udp_down() { echo "UDP_DOWN" >> "${SB_TRACE}"; rm -f "${SB_READY}"; }
SH

python3 - "$ROOT" "$SB" "$CUR_USER" <<'PY'
import sys
from pathlib import Path

root, sb, user = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]

def rewrite(txt: str) -> str:
    txt = txt.replace('/opt/sbin/tg-mtproxy-client', f'{sb}/opt/sbin/tg-mtproxy-client')
    txt = txt.replace('/opt/etc/init.d/S98tg-tunnel', f'{sb}/opt/etc/init.d/S98tg-tunnel')
    txt = txt.replace('/opt/zapret2', f'{sb}/opt/zapret2')
    txt = txt.replace('/var/run', f'{sb}/run')
    txt = txt.replace('/tmp/z2k-log', f'{sb}/z2k-log')
    txt = txt.replace('/tmp/tg-tunnel-watchdog', f'{sb}/run/tg-tunnel-watchdog')
    txt = txt.replace('export PATH=/opt/sbin:/opt/bin:/sbin:/usr/sbin:/bin:/usr/bin',
                      f'export PATH={sb}/bin:/opt/sbin:/opt/bin:/sbin:/usr/sbin:/bin:/usr/bin')
    txt = txt.replace('export PATH=/opt/sbin:/opt/bin:/opt/usr/sbin:/opt/usr/bin:/sbin:/usr/sbin:/bin:/usr/bin',
                      f'export PATH={sb}/bin:/opt/sbin:/opt/bin:/sbin:/usr/sbin:/bin:/usr/bin')
    txt = txt.replace('!= root', f'!= {user}')
    txt = txt.replace('chown root ', 'true ')
    return txt

(sb / 'opt/etc/init.d/S98tg-tunnel').write_text(rewrite((root / 'files/init.d/S98tg-tunnel').read_text()))
(sb / 'z2k-tg-watchdog.sh').write_text(rewrite((root / 'files/z2k-tg-watchdog.sh').read_text()))
(sb / '90-z2k-tg-redirect.sh').write_text(rewrite((root / 'files/ndm/90-z2k-tg-redirect.sh').read_text()))
PY
chmod +x "$SB/opt/etc/init.d/S98tg-tunnel" "$SB/z2k-tg-watchdog.sh" "$SB/90-z2k-tg-redirect.sh"

export SB_TRACE="$SB/trace.log"
export SB_READY="$SB/z2k-log/tg-udp.ready"
export SB_PID="$SB/fake_daemon.pid"

# 3a. Z2K_TG_UDP_RELAY=0 starts daemon WITHOUT --telegram-udp
: > "$SB_TRACE"
: > "$SB/client.launches"
printf 'ENABLED=1\nTG_PROXY_USER_DISABLED=0\nZ2K_TG_UDP_RELAY=0\n' > "$SB/opt/zapret2/config"
sh "$SB/opt/etc/init.d/S98tg-tunnel" start >/dev/null
sh "$SB/opt/etc/init.d/S98tg-tunnel" stop >/dev/null
rm -f "$SB_PID"
if grep -q -- '--listen=:1443' "$SB/client.launches" && ! grep -q -- '--telegram-udp' "$SB/client.launches"; then
    pass "S98tg-tunnel omits --telegram-udp when Z2K_TG_UDP_RELAY=0"
else
    fail "S98tg-tunnel unexpectedly passed --telegram-udp: $(cat "$SB/client.launches")"
fi

# 3b. Z2K_TG_UDP_RELAY=1 passes --telegram-udp; repeat start keeps supervisor, preserves ready, calls ensure (NOT down)
: > "$SB_TRACE"
: > "$SB/client.launches"
printf 'ENABLED=1\nTG_PROXY_USER_DISABLED=0\nZ2K_TG_UDP_RELAY=1\n' > "$SB/opt/zapret2/config"
sh "$SB/opt/etc/init.d/S98tg-tunnel" start >/dev/null
# Make sure pidof returns a valid client pid from supervisor child for NDM/watchdog tests too
sup_pid=$(cat "$SB/run/tg-tunnel.pid")
child_pid=""
_w=0
while [ "$_w" -lt 5 ]; do
    child_pid=$(pgrep -P "$sup_pid" 2>/dev/null | head -1 || true)
    [ -n "$child_pid" ] && break
    sleep 1
    _w=$((_w + 1))
done
[ -n "$child_pid" ] && printf '%s\n' "$child_pid" > "$SB_PID"
if grep -q -- '--telegram-udp' "$SB/client.launches"; then
    pass "S98tg-tunnel passes --telegram-udp when Z2K_TG_UDP_RELAY=1"
else
    fail "S98tg-tunnel did not pass --telegram-udp when Z2K_TG_UDP_RELAY=1"
fi

: > "$SB_TRACE"
: > "$SB_READY"
before_cnt=$(wc -l < "$SB/client.launches" | tr -d ' ')
sh "$SB/opt/etc/init.d/S98tg-tunnel" start >/dev/null
after_cnt=$(wc -l < "$SB/client.launches" | tr -d ' ')

if [ "$before_cnt" = "$after_cnt" ] && [ -f "$SB_READY" ] \
   && grep -q '^UDP_ENSURE$' "$SB_TRACE" && ! grep -q '^UDP_DOWN$' "$SB_TRACE"; then
    pass "idempotent S98tg-tunnel start keeps supervisor, preserves tg-udp.ready, and calls z2k_tg_udp_ensure without z2k_tg_udp_down"
else
    fail "repeat S98tg-tunnel start broke active UDP session (before=$before_cnt after=$after_cnt ready=$(test -f "$SB_READY" && echo yes || echo no) trace=$(cat "$SB_TRACE"))"
fi

# 3c. NDM hook invokes z2k_tg_udp_ensure for all valid (iptables|ip6tables) x (nat|mangle|filter) without tearing down UDP
for fam in iptables ip6tables; do
    for tab in nat mangle filter; do
        : > "$SB_TRACE"
        type="$fam" table="$tab" sh "$SB/90-z2k-tg-redirect.sh"
        if grep -q '^UDP_ENSURE$' "$SB_TRACE" && ! grep -q '^UDP_DOWN$' "$SB_TRACE" && ! grep -q '^FLUSH_CONNTRACK$' "$SB_TRACE"; then
            if [ "$fam:$tab" = "iptables:mangle" ]; then
                grep -q '^OWNED_ENSURE$' "$SB_TRACE" || { fail "NDM $fam:$tab missing z2k_owned_relays_ensure"; continue; }
            fi
            pass "NDM hook $fam:$tab repairs UDP via z2k_tg_udp_ensure without flushing flows"
        else
            fail "NDM hook $fam:$tab trace unexpected: $(cat "$SB_TRACE")"
        fi
    done
done

# 3d. Watchdog ensures UDP routes without calling z2k_tg_udp_down or flushing conntrack
if [ -n "$child_pid" ]; then
    : > "$SB_TRACE"
    sh "$SB/z2k-tg-watchdog.sh"
    if [ -f "$SB_READY" ] && grep -q '^UDP_ENSURE$' "$SB_TRACE" && ! grep -q '^UDP_DOWN$' "$SB_TRACE"; then
        pass "watchdog calls z2k_tg_udp_ensure while tunnel is healthy and preserves tg-udp.ready"
    else
        fail "watchdog trace unexpected: $(cat "$SB_TRACE")"
    fi
else
    fail "supervisor did not spawn child process in sandbox"
fi

# Cleanly stop sandboxed supervisor & client
sh "$SB/opt/etc/init.d/S98tg-tunnel" stop >/dev/null
rm -f "$SB_PID"

printf '\nResults: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
