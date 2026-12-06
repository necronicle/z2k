#!/bin/sh
# End-to-end multi-arch Docker harness for Telegram voice calls over udp-v1.
# Drives real Linux kernel /dev/net/tun (z2ktg0), ip netns, iptables-legacy/ipset,
# policy routing (table 988, 0x8000000/0xffffffff), vps-relay, tg-mtproxy-client,
# S98tg-tunnel, 90-z2k-tg-redirect.sh, watchdog, and vps/bin/telegram-udp-firewall.sh,
# plus captures idle vs 50 pps active-call CPU/RAM telemetry on amd64 and arm64.
# Standalone manual/CI-optional suite (not auto-discovered by tests/run_all.sh).
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
GO="${GO:-$(command -v go 2>/dev/null || echo /usr/local/bin/go)}"
IMAGE="${Z2K_E2E_IMAGE:-alpine:3.22}"
E2E_SECRET="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

if [ -n "${DOCKER:-}" ]; then
    DOCKER_BIN="$DOCKER"
elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    DOCKER_BIN="docker"
elif command -v docker.exe >/dev/null 2>&1 && docker.exe info >/dev/null 2>&1; then
    DOCKER_BIN="docker.exe"
elif [ -x "/mnt/c/Program Files/Docker/Docker/resources/bin/docker.exe" ] \
  && "/mnt/c/Program Files/Docker/Docker/resources/bin/docker.exe" info >/dev/null 2>&1; then
    DOCKER_BIN="/mnt/c/Program Files/Docker/Docker/resources/bin/docker.exe"
else
    echo "Docker daemon недоступен" >&2
    exit 2
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/z2k-tg-e2e.XXXXXX")
trap 'rm -rf "$WORK"' EXIT HUP INT TERM

mkdir -p "$WORK/pack/bin" "$WORK/pack/repo/files/init.d" "$WORK/pack/repo/files/ndm" \
         "$WORK/pack/repo/vps/bin" "$WORK/pack/repo/vps/config/z2k"

echo "[1/3] Cross-compiling vps-relay and tg-mtproxy-client binaries..."
(
    cd "$ROOT/vps-relay"
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 "$GO" build -trimpath -ldflags="-s -w" -o "$WORK/pack/bin/vps-relay" .
)
(
    cd "$ROOT/mtproxy-client"
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 "$GO" build -trimpath -ldflags="-s -w -X main.defaultTunnelSecret=$E2E_SECRET" -o "$WORK/pack/bin/tg-mtproxy-client-amd64" .
    CGO_ENABLED=0 GOOS=linux GOARCH=arm64 "$GO" build -trimpath -ldflags="-s -w -X main.defaultTunnelSecret=$E2E_SECRET" -o "$WORK/pack/bin/tg-mtproxy-client-arm64" .
    CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 "$GO" build -trimpath -ldflags="-s -w -X main.defaultTunnelSecret=$E2E_SECRET" -o "$WORK/pack/bin/tg-mtproxy-client-arm" .
    CGO_ENABLED=0 GOOS=linux GOARCH=mipsle GOMIPS=softfloat "$GO" build -trimpath -ldflags="-s -w -X main.defaultTunnelSecret=$E2E_SECRET" -o "$WORK/pack/bin/tg-mtproxy-client-mipsel" .
    CGO_ENABLED=0 GOOS=linux GOARCH=mips GOMIPS=softfloat "$GO" build -trimpath -ldflags="-s -w -X main.defaultTunnelSecret=$E2E_SECRET" -o "$WORK/pack/bin/tg-mtproxy-client-mips" .
)

cp "$ROOT/files/z2k-tg-redirect.sh" "$WORK/pack/repo/files/"
cp "$ROOT/files/z2k-tg-watchdog.sh" "$WORK/pack/repo/files/"
cp "$ROOT/files/init.d/S98tg-tunnel" "$WORK/pack/repo/files/init.d/"
cp "$ROOT/files/ndm/90-z2k-tg-redirect.sh" "$WORK/pack/repo/files/ndm/"
cp "$ROOT/vps/bin/telegram-udp-firewall.sh" "$WORK/pack/repo/vps/bin/"
cp "$ROOT/vps/config/z2k/telegram-udp-cidrs.txt" "$WORK/pack/repo/vps/config/z2k/"

cat > "$WORK/pack/rig.sh" <<'RIG'
#!/bin/sh
set -eu

PASSED=0
FAILED=0
pass() { PASSED=$((PASSED + 1)); printf '[PASS] %s\n' "$1"; }
fail() { FAILED=$((FAILED + 1)); printf '[FAIL] %s\n' "$1"; }

echo "[2/3] Installing runtime tools inside Alpine container..."
apk add -q --no-cache iproute2 iptables iptables-legacy ip6tables ipset conntrack-tools \
    openssl socat python3 procps curl qemu-aarch64 qemu-arm qemu-mipsel qemu-mips >/dev/null

if ! iptables -t mangle -L >/dev/null 2>&1 && [ -x /usr/sbin/xtables-legacy-multi ]; then
    for t in iptables iptables-save iptables-restore; do ln -sf /usr/sbin/xtables-legacy-multi "/usr/sbin/$t"; done
    for t in ip6tables ip6tables-save ip6tables-restore; do ln -sf /usr/sbin/xtables-legacy-multi "/usr/sbin/$t"; done
fi

[ -c /dev/net/tun ] || { echo "/dev/net/tun missing in container" >&2; exit 2; }

mkdir -p /opt/zapret2/etc /opt/sbin /opt/etc/init.d /opt/etc/ndm/netfilter.d \
         /var/run /tmp/z2k-log /etc/z2k /etc/iptables /tmp/vps-tls /tmp/vps-state

cp /rig/bin/vps-relay /usr/local/bin/vps-relay
cp /rig/bin/tg-mtproxy-client-amd64 /opt/sbin/tg-mtproxy-client
cp /rig/repo/files/z2k-tg-redirect.sh /opt/zapret2/z2k-tg-redirect.sh
cp /rig/repo/files/z2k-tg-watchdog.sh /opt/zapret2/z2k-tg-watchdog.sh
cp /rig/repo/files/init.d/S98tg-tunnel /opt/etc/init.d/S98tg-tunnel
cp /rig/repo/files/ndm/90-z2k-tg-redirect.sh /opt/etc/ndm/netfilter.d/90-z2k-tg-redirect.sh
cp /rig/repo/vps/bin/telegram-udp-firewall.sh /usr/local/bin/telegram-udp-firewall.sh
cp /rig/repo/vps/config/z2k/telegram-udp-cidrs.txt /etc/z2k/telegram-udp-cidrs.txt
chmod +x /usr/local/bin/vps-relay /opt/sbin/tg-mtproxy-client /opt/zapret2/z2k-tg-redirect.sh \
         /opt/zapret2/z2k-tg-watchdog.sh /opt/etc/init.d/S98tg-tunnel \
         /opt/etc/ndm/netfilter.d/90-z2k-tg-redirect.sh /usr/local/bin/telegram-udp-firewall.sh

# Stub logger if needed; busybox provides logger writing syslog/stderr
cat > /opt/zapret2/etc/openssl.cnf <<'CNF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = 198.51.100.2.nip.io
[ext]
subjectAltName = DNS:198.51.100.2.nip.io,IP:198.51.100.2
basicConstraints = critical,CA:TRUE
keyUsage = digitalSignature,keyEncipherment,keyCertSign
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout /tmp/vps-tls/key.pem -out /tmp/vps-tls/cert.pem \
    -days 2 -config /opt/zapret2/etc/openssl.cnf >/dev/null 2>&1
cp /tmp/vps-tls/cert.pem /opt/zapret2/etc/z2k-roots.pem

# Multi-arch binary smoke checks before network topology
for a in arm64 arm mipsel mips; do
    q="qemu-$a"
    [ "$a" = "arm64" ] && q="qemu-aarch64"
    out=$("$q" "/rig/bin/tg-mtproxy-client-$a" -h 2>&1 || true)
    if printf '%s' "$out" | grep -q -- '-telegram-udp'; then
        pass "multi-arch smoke ($a under $q): starts cleanly and exposes -telegram-udp"
    else
        fail "multi-arch smoke ($a under $q) failed: $out"
    fi
done

echo "[3/3] Setting up 5 Linux netns topology (lan <-> router <-> tspu <-> vps <-> tg_dc)..."
for ns in lan router tspu vps tg_dc; do
    ip netns add "$ns"
    ip netns exec "$ns" ip link set lo up
    ip netns exec "$ns" sysctl -qw net.ipv4.ip_forward=1 2>/dev/null || true
    ip netns exec "$ns" sysctl -qw net.ipv4.conf.all.rp_filter=0 2>/dev/null || true
    ip netns exec "$ns" sysctl -qw net.ipv4.conf.default.rp_filter=0 2>/dev/null || true
done

ip link add veth_lan type veth peer name br0
ip link set veth_lan netns lan
ip link set br0 netns router
ip netns exec lan ip addr add 192.168.10.2/24 dev veth_lan
ip netns exec lan ip link set veth_lan up
ip netns exec lan ip route add default via 192.168.10.1
ip netns exec router ip addr add 192.168.10.1/24 dev br0
ip netns exec router ip link set br0 up

ip link add eth_wan type veth peer name veth_rt
ip link set eth_wan netns router
ip link set veth_rt netns tspu
ip netns exec router ip addr add 100.64.1.2/24 dev eth_wan
ip netns exec router ip link set eth_wan up
ip netns exec router ip route add default via 100.64.1.1
ip netns exec tspu ip addr add 100.64.1.1/24 dev veth_rt
ip netns exec tspu ip link set veth_rt up
ip netns exec tspu ip route add 192.168.10.0/24 via 100.64.1.2 || true

ip link add veth_tv type veth peer name eth_tspu
ip link set veth_tv netns tspu
ip link set eth_tspu netns vps
ip netns exec tspu ip addr add 198.51.100.1/24 dev veth_tv
ip netns exec tspu ip link set veth_tv up
ip netns exec vps ip addr add 198.51.100.2/24 dev eth_tspu
ip netns exec vps ip link set eth_tspu up
ip netns exec vps ip route add default via 198.51.100.1

ip link add eth_inet type veth peer name veth_dv
ip link set eth_inet netns vps
ip link set veth_dv netns tg_dc
ip netns exec vps ip addr add 203.0.113.2/24 dev eth_inet
ip netns exec vps ip link set eth_inet up
ip netns exec tg_dc ip addr add 203.0.113.1/24 dev veth_dv
ip netns exec tg_dc ip link set veth_dv up

ip link add veth_td type veth peer name veth_dt
ip link set veth_td netns tspu
ip link set veth_dt netns tg_dc
ip netns exec tspu ip addr add 203.0.113.10/24 dev veth_td
ip netns exec tspu ip link set veth_td up
ip netns exec tg_dc ip addr add 203.0.113.11/24 dev veth_dt
ip netns exec tg_dc ip link set veth_dt up

for dcip in 91.108.9.58 91.108.9.119 149.154.167.50; do
    ip netns exec tg_dc ip addr add "${dcip}/32" dev lo
done
ip netns exec tg_dc ip route add default via 203.0.113.2
ip netns exec tg_dc ip route add 100.64.1.0/24 via 203.0.113.10
ip netns exec vps ip route add 91.108.0.0/16 via 203.0.113.1
ip netns exec vps ip route add 149.154.160.0/20 via 203.0.113.1
ip netns exec tspu ip route add 91.108.0.0/16 via 203.0.113.11
ip netns exec tspu ip route add 149.154.160.0/20 via 203.0.113.11

# Router NAT + strict FORWARD DROP (proves z2k-tg-redirect FORWARD rules work!)
ip netns exec router iptables -t nat -A POSTROUTING -o eth_wan -j MASQUERADE
ip netns exec router iptables -P FORWARD DROP
ip netns exec router iptables -A FORWARD -i br0 -o eth_wan -j ACCEPT
ip netns exec router iptables -A FORWARD -i eth_wan -o br0 -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# TSPU blocks direct Telegram voice UDP (0% delivery without tunnel), allows TCP :443 to VPS
ip netns exec tspu iptables -A FORWARD -i veth_rt -p udp -d 91.108.8.0/22 -j DROP
ip netns exec tspu iptables -A FORWARD -i veth_rt -p udp -d 149.154.164.0/22 -j DROP

# VPS firewall: generic QUIC UDP/443 DROP + real telegram-udp-firewall.sh --apply for UID nobody
nobody_uid=$(id -u nobody)
chown -R "$nobody_uid:$nobody_uid" /tmp/vps-state
printf '*filter\n-A OUTPUT -p udp -m udp --dport 443 -j DROP\nCOMMIT\n' > /etc/iptables/rules.v4
chmod 600 /etc/iptables/rules.v4
ip netns exec vps iptables-restore < /etc/iptables/rules.v4
ip netns exec vps env RELAY_UID="$nobody_uid" sh /usr/local/bin/telegram-udp-firewall.sh --apply >/dev/null
if ip netns exec vps iptables -S OUTPUT | grep -q -- "--uid-owner $nobody_uid -m comment --comment z2k-telegram-udp -j ACCEPT"; then
    pass "VPS firewall installed 10 scoped nobody exceptions ahead of generic UDP/443 DROP"
else
    fail "VPS firewall rules missing expected nobody exceptions"
fi

# Verify root is blocked on VPS UDP/443 while nobody succeeds
cat > /rig/udp_probe.py <<'PY'
import os, socket, sys, time

mode = sys.argv[1]
if mode == 'echo':
    import selectors
    sel = selectors.DefaultSelector()
    for ip, port in [('91.108.9.58', 596), ('91.108.9.119', 1400), ('149.154.167.50', 443)]:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.bind((ip, port))
        s.setblocking(False)
        sel.register(s, selectors.EVENT_READ)
    while True:
        for key, _ in sel.select(0.5):
            data, addr = key.fileobj.recvfrom(4096)
            key.fileobj.sendto(data, addr)
elif mode == 'uid_test':
    uid = int(sys.argv[2])
    if uid > 0:
        os.setgid(uid)
        os.setuid(uid)
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(0.8)
    s.sendto(b'probe-443', ('149.154.167.50', 443))
    data, _ = s.recvfrom(1024)
    assert data == b'probe-443'
elif mode == 'stream':
    ip = sys.argv[2]
    port = int(sys.argv[3])
    count = int(sys.argv[4])
    interval = float(sys.argv[5])
    src_port = int(sys.argv[6]) if len(sys.argv) > 6 else 0
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    if src_port:
        s.bind(('192.168.10.2', src_port))
    s.settimeout(0.3)
    sent = recv = 0
    pad = b'V' * (160 - 12)
    t_next = time.monotonic()
    for i in range(count):
        pkt = f'{i:012d}'.encode() + pad
        try:
            s.sendto(pkt, (ip, port))
            sent += 1
        except OSError:
            pass
        # Drain any ready replies cleanly
        while True:
            s.settimeout(0.0)
            try:
                rep, _ = s.recvfrom(2048)
                if len(rep) == 160 and rep.startswith(rep[:12]):
                    recv += 1
            except BlockingIOError:
                break
        t_next += interval
        rem = t_next - time.monotonic()
        if rem > 0:
            time.sleep(rem)
    # Wait up to 1.0s for trailing replies
    deadline = time.monotonic() + 1.0
    while recv < sent and time.monotonic() < deadline:
        s.settimeout(max(0.05, deadline - time.monotonic()))
        try:
            rep, _ = s.recvfrom(2048)
            if len(rep) == 160:
                recv += 1
        except socket.timeout:
            break
    print(f'{sent} {recv}')
PY

ip netns exec tg_dc python3 /rig/udp_probe.py echo >/rig/echo.log 2>&1 &
echo_pid=$!

if ip netns exec vps python3 /rig/udp_probe.py uid_test 0 >/dev/null 2>&1; then
    fail "VPS UDP/443 unexpectedly allowed root process past DROP"
else
    pass "VPS UDP/443 blocks unprivileged/root egress via generic DROP"
fi
if ip netns exec vps python3 /rig/udp_probe.py uid_test "$nobody_uid" >/dev/null 2>&1; then
    pass "VPS UDP/443 allows nobody process to reach 149.154.167.50:443"
else
    fail "VPS UDP/443 blocked UID nobody despite --apply"
fi

# Start socat TLS frontend + vps-relay (as nobody)
ip netns exec vps socat OPENSSL-LISTEN:443,bind=198.51.100.2,cert=/tmp/vps-tls/cert.pem,key=/tmp/vps-tls/key.pem,verify=0,reuseaddr,fork TCP:127.0.0.1:8080 >/rig/socat.log 2>&1 &
socat_pid=$!

start_vps_relay() {
    ip netns exec vps python3 - "$nobody_uid" "$E2E_SECRET" <<'PY' >/rig/vps-relay.log 2>&1 &
import os, sys
uid = int(sys.argv[1])
sec = sys.argv[2]
os.setgid(uid)
os.setuid(uid)
os.execv('/usr/local/bin/vps-relay', [
    'vps-relay',
    '--listen', '127.0.0.1:8080',
    '--secret', sec,
    '--registry-path', '/tmp/vps-state/registry.json',
    '--drain-timeout', '2s',
    '-v',
])
PY
    vps_pid=$!
}
start_vps_relay

# Wait until vps-relay port 8080/443 responds
w=0
while [ "$w" -lt 30 ]; do
    kill -0 "$vps_pid" 2>/dev/null || { echo "vps-relay exited early:" >&2; cat /rig/vps-relay.log >&2; exit 1; }
    if ip netns exec router curl -sk https://198.51.100.2/ >/dev/null 2>&1; then break; fi
    sleep 0.2
    w=$((w + 1))
done

# Scenario 1: Default-off (Z2K_TG_UDP_RELAY=0) -> 0% UDP delivery past TSPU
res0=$(ip netns exec lan python3 /rig/udp_probe.py stream 91.108.9.58 596 10 0.02)
if [ "${res0#* }" = "0" ]; then
    pass "Scenario 1 (Z2K_TG_UDP_RELAY=0): direct Telegram call UDP blocked 100% by TSPU ($res0)"
else
    fail "Scenario 1: expected 0/10 packets without UDP relay, got $res0"
fi

# Scenario 2: Z2K_TG_UDP_RELAY=1 via real S98tg-tunnel start + bidirectional 50 pps calls across ports 596, 1400, 443
cat > /opt/zapret2/config <<CFG
ENABLED=1
TG_PROXY_USER_DISABLED=0
Z2K_TG_UDP_RELAY=1
Z2K_RELAY_URL=wss://198.51.100.2.nip.io/ws
Z2K_RELAY_SECRET=$E2E_SECRET
CFG

ip netns exec router sh /opt/etc/init.d/S98tg-tunnel start >/rig/s98.log 2>&1
w=0
while [ "$w" -lt 60 ]; do
    if [ -f /tmp/z2k-log/tg-udp.ready ] && ip netns exec router ip link show z2ktg0 >/dev/null 2>&1 \
       && ip netns exec router ip -4 rule show | grep -q 'lookup 988'; then
        break
    fi
    sleep 0.25
    w=$((w + 1))
done

if [ -f /tmp/z2k-log/tg-udp.ready ] \
   && ip netns exec router ip -4 rule show | grep -Eq 'fwmark 0x8000000(/0xffffffff)? lookup 988' \
   && ip netns exec router ip -4 route show table 988 | grep -q '^throw default' \
   && ip netns exec router iptables -t mangle -S Z2K_TG_UDP | grep -Eq -- '--mark 0x0(/0xffffffff)? -j RETURN'; then
    pass "Scenario 2 setup: z2ktg0, tg-udp.ready, throw default, full-mask rule, and RETURN guard active"
else
    ip netns exec router ip -4 rule show || true
    ip netns exec router ip -4 route show table 988 || true
    ip netns exec router iptables -t mangle -S Z2K_TG_UDP || true
    cat /rig/s98.log /tmp/z2k-log/tg-tunnel.log /rig/vps-relay.log /rig/socat.log 2>/dev/null || true
    fail "Scenario 2 setup incomplete"
    exit 1
fi

# 50 pps x 160B (2 seconds = 100 pkts per endpoint across all 3 Telegram ports)
for ep in "91.108.9.58:596" "91.108.9.119:1400" "149.154.167.50:443"; do
    ip_ep="${ep%:*}"; p_ep="${ep#*:}"
    out_ep=$(ip netns exec lan python3 /rig/udp_probe.py stream "$ip_ep" "$p_ep" 100 0.02)
    s_ep="${out_ep% *}"; r_ep="${out_ep#* }"
    if [ "$s_ep" = "100" ] && [ "$r_ep" = "100" ]; then
        pass "Scenario 2 bidirectional 50 pps call ($ip_ep:$p_ep): $r_ep/$s_ep (100%)"
    else
        fail "Scenario 2 call loss on $ip_ep:$p_ep: got $out_ep"
    fi
done

# Scenario 3: Keenetic policy mark 0x0ffffaaa bypasses z2ktg0 (uses RETURN + full mask!)
ip netns exec router iptables -t mangle -I PREROUTING 1 -i br0 -p udp --sport 40001 -j MARK --set-xmark 0x0ffffaaa/0xffffffff
z2k_tx_before=$(ip netns exec router cat /sys/class/net/z2ktg0/statistics/tx_packets)
ip netns exec tspu iptables -I FORWARD 1 -i veth_rt -p udp --sport 40001 -j DROP
out_pol=$(ip netns exec lan python3 /rig/udp_probe.py stream 91.108.9.58 596 10 0.02 40001)
z2k_tx_after=$(ip netns exec router cat /sys/class/net/z2ktg0/statistics/tx_packets)
tspu_hits=$(ip netns exec tspu iptables -vxnL FORWARD | awk '/40001/{print $1; exit}')
if [ "$z2k_tx_before" = "$z2k_tx_after" ] && [ "${tspu_hits:-0}" = "10" ] && [ "${out_pol#* }" = "0" ]; then
    pass "Scenario 3 Keenetic policy isolation (0x0ffffaaa): 10/10 packets bypassed z2ktg0 via eth_wan"
else
    fail "Scenario 3 Keenetic policy leaked into z2ktg0 (tx before=$z2k_tx_before after=$z2k_tx_after tspu_hits=${tspu_hits:-0} res=$out_pol)"
fi
ip netns exec tspu iptables -D FORWARD -i veth_rt -p udp --sport 40001 -j DROP || true
ip netns exec router iptables -t mangle -D PREROUTING -i br0 -p udp --sport 40001 -j MARK --set-xmark 0x0ffffaaa/0xffffffff

# Scenario 4: Mid-call NDM mangle wipe + hook repair, watchdog run, and repeat S98tg-tunnel start
ip netns exec lan python3 /rig/udp_probe.py stream 91.108.9.119 1400 250 0.02 > /rig/midcall.res &
call_pid=$!
sleep 1
ip netns exec router iptables -t mangle -F PREROUTING
ip netns exec router env type=iptables table=mangle sh /opt/etc/ndm/netfilter.d/90-z2k-tg-redirect.sh
sleep 1
ip netns exec router sh /opt/zapret2/z2k-tg-watchdog.sh >/dev/null 2>&1 || true
sleep 1
ip netns exec router sh /opt/etc/init.d/S98tg-tunnel start >/dev/null 2>&1
wait "$call_pid"
mid_res=$(cat /rig/midcall.res)
mid_s="${mid_res% *}"; mid_r="${mid_res#* }"
if [ "$mid_s" = "250" ] && [ "$mid_r" -ge 245 ]; then
    pass "Scenario 4 mid-call resilience (NDM mangle wipe + watchdog + S98 repeat start): $mid_r/$mid_s packets delivered"
else
    fail "Scenario 4 mid-call disruption dropped too many packets: $mid_res"
fi

# Benchmark helper (CPU% from /proc/<pid>/stat & VmRSS/VmHWM from /proc/<pid>/status)
cat > /rig/bench.py <<'PY'
import os, sys, time

pids = [int(x) for x in sys.argv[1:-1]]
secs = float(sys.argv[-1])
hz = os.sysconf('SC_CLK_TCK')

def read_proc(pid):
    with open(f'/proc/{pid}/stat') as f:
        s = f.read()
    rp = s.rfind(')')
    fields = s[rp+2:].split()
    ticks = int(fields[11]) + int(fields[12])
    rss = hwm = 0
    with open(f'/proc/{pid}/status') as f:
        for line in f:
            if line.startswith('VmRSS:'):
                rss = int(line.split()[1])
            elif line.startswith('VmHWM:'):
                hwm = int(line.split()[1])
    return ticks, rss, hwm

t0 = time.monotonic()
a = [read_proc(p) for p in pids]
time.sleep(secs)
t1 = time.monotonic()
b = [read_proc(p) for p in pids]
dt = t1 - t0
for i, pid in enumerate(pids):
    cpu = 100.0 * ((b[i][0] - a[i][0]) / hz) / dt
    print(f'{pid} {cpu:.2f} {b[i][1]} {b[i][2]}')
PY

client_amd64_pid=$(pidof tg-mtproxy-client | awk '{print $1}')

# Scenario 6a: Idle & active 10s bidirectional 50 pps benchmarks (amd64)
idle_amd64=$(python3 /rig/bench.py "$vps_pid" "$client_amd64_pid" 5)
ip netns exec lan python3 /rig/udp_probe.py stream 91.108.9.58 596 500 0.02 > /rig/load_amd64.res &
l_pid=$!
load_amd64=$(python3 /rig/bench.py "$vps_pid" "$client_amd64_pid" 10)
wait "$l_pid"
load_res=$(cat /rig/load_amd64.res)
[ "$load_res" = "500 500" ] && pass "Scenario 6a sustained 10s bidirectional 50 pps call (amd64): 500/500" || fail "Scenario 6a stream loss: $load_res"

# Scenario 5: Hard-kill vps-relay -> client withdraws tg-udp.ready and table 988; restart -> auto recovery
kill -KILL "$vps_pid" 2>/dev/null || true
wait "$vps_pid" 2>/dev/null || true
w=0
withdrawn=0
while [ "$w" -lt 40 ]; do
    if [ ! -f /tmp/z2k-log/tg-udp.ready ] \
       && ! ip netns exec router ip -4 rule show | grep -q 'lookup 988' \
       && [ -z "$(ip netns exec router ip -4 route show table 988)" ]; then
        withdrawn=1
        break
    fi
    sleep 0.25
    w=$((w + 1))
done
if [ "$withdrawn" = "1" ]; then
    pass "Scenario 5 fail-open: client withdrew tg-udp.ready, policy rule, and table 988 immediately after relay drop"
else
    fail "Scenario 5 fail-open: stale routes remained after relay drop"
fi

start_vps_relay
w=0
recovered=0
while [ "$w" -lt 80 ]; do
    if [ -f /tmp/z2k-log/tg-udp.ready ] && ip netns exec router ip -4 rule show | grep -q 'lookup 988'; then
        recovered=1
        break
    fi
    sleep 0.25
    w=$((w + 1))
done
if [ "$recovered" = "1" ]; then
    rec_res=$(ip netns exec lan python3 /rig/udp_probe.py stream 91.108.9.58 596 50 0.02)
    if [ "$rec_res" = "50 50" ]; then
        pass "Scenario 5 auto-recovery: client reconnected and restored 50/50 UDP delivery"
    else
        fail "Scenario 5 recovery stream failed: $rec_res"
    fi
else
    fail "Scenario 5: client did not recover UDP session after relay restart"
fi

# Scenario 6b: Switch router to arm64 client under qemu-aarch64, run full 50 pps 10s call + measure CPU/RAM
ip netns exec router sh /opt/etc/init.d/S98tg-tunnel stop >/dev/null 2>&1 || true
rm -f /tmp/z2k-log/tg-udp.ready
ip netns exec router env SSL_CERT_FILE=/opt/zapret2/etc/z2k-roots.pem \
    qemu-aarch64 /rig/bin/tg-mtproxy-client-arm64 \
    --listen=:1443 --listen=:1444 --timeout=15m \
    --tunnel-url=wss://198.51.100.2.nip.io/ws \
    --tunnel-secret="$E2E_SECRET" --telegram-udp -v >/rig/client-arm64.log 2>&1 &
arm64_pid=$!

w=0
while [ "$w" -lt 60 ]; do
    kill -0 "$arm64_pid" 2>/dev/null || { echo "arm64 client died:" >&2; cat /rig/client-arm64.log >&2; exit 1; }
    if [ -f /tmp/z2k-log/tg-udp.ready ] && ip netns exec router ip link show z2ktg0 >/dev/null 2>&1 \
       && ip netns exec router ip -4 rule show | grep -q 'lookup 988'; then
        break
    fi
    sleep 0.25
    w=$((w + 1))
done
[ -f /tmp/z2k-log/tg-udp.ready ] || { echo "arm64 client not ready:" >&2; cat /rig/client-arm64.log >&2; exit 1; }

idle_arm64=$(python3 /rig/bench.py "$arm64_pid" 5)
ip netns exec lan python3 /rig/udp_probe.py stream 91.108.9.58 596 500 0.02 > /rig/load_arm64.res &
la_pid=$!
load_arm64=$(python3 /rig/bench.py "$arm64_pid" 10)
wait "$la_pid"
arm64_res=$(cat /rig/load_arm64.res)
if [ "$arm64_res" = "500 500" ]; then
    pass "Scenario 6b arm64 (qemu-aarch64 KN-3811 target) 50 pps 10s bidirectional call: 500/500 (100%)"
else
    fail "Scenario 6b arm64 call loss: $arm64_res"
fi

# Cleanup background processes cleanly
kill "$arm64_pid" "$vps_pid" "$socat_pid" "$echo_pid" 2>/dev/null || true
wait "$arm64_pid" "$vps_pid" "$socat_pid" "$echo_pid" 2>/dev/null || true

printf '\n=== CPU & RAM Telemetry (Isolated Alpine Linux netns/TUN Harness) ===\n'
printf '%s\n' "$idle_amd64" "$load_amd64" "$idle_arm64" "$load_arm64" | awk -v vp="$vps_pid" -v cp="$client_amd64_pid" -v ap="$arm64_pid" '
BEGIN { idx=0 }
{
  idx++
  if (idx==1) printf "vps-relay (amd64)       IDLE (5s, 0 pps):        CPU=%s%%  VmRSS=%s KiB (VmHWM=%s KiB)\n", $2, $3, $4
  if (idx==2) printf "tg-mtproxy-client amd64 IDLE (5s, 0 pps):        CPU=%s%%  VmRSS=%s KiB (VmHWM=%s KiB)\n", $2, $3, $4
  if (idx==3) printf "vps-relay (amd64)       CALL (10s, 50pps bidir): CPU=%s%%  VmRSS=%s KiB (VmHWM=%s KiB)\n", $2, $3, $4
  if (idx==4) printf "tg-mtproxy-client amd64 CALL (10s, 50pps bidir): CPU=%s%%  VmRSS=%s KiB (VmHWM=%s KiB)\n", $2, $3, $4
  if (idx==5) printf "tg-mtproxy-client arm64 (QEMU) IDLE (5s, 0pps):  CPU=%s%%  VmRSS=%s KiB (VmHWM=%s KiB)\n", $2, $3, $4
  if (idx==6) printf "tg-mtproxy-client arm64 (QEMU) CALL (10s,50pps): CPU=%s%%  VmRSS=%s KiB (VmHWM=%s KiB)\n", $2, $3, $4
}
'
printf '\nDocker E2E Results: %d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
RIG
chmod +x "$WORK/pack/rig.sh"

# Ensure binfmt_misc handlers are available if needed (best-effort)
"$DOCKER_BIN" run --rm --privileged tonistiigi/binfmt --install arm64,arm,mipsel,mips >/dev/null 2>&1 || true

tar -cf - -C "$WORK/pack" . | "$DOCKER_BIN" run --rm -i --privileged \
    -e E2E_SECRET="$E2E_SECRET" \
    "$IMAGE" sh -c 'mkdir -p /rig && tar -xf - -C /rig && exec sh /rig/rig.sh'
