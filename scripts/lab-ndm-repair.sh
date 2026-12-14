#!/bin/sh
# Run with the lab image only, in its own network namespace.
set -eu
if [ "${1:-}" != inside ]; then
    cd "$(dirname "$0")/.."
    : "${NFQWS2:?Set NFQWS2 to the path to the Linux lab binary}"
    COPYFILE_DISABLE=1 tar cf - files/000-zapret2.sh files/S99zapret2.new lib/install.sh scripts/lab-ndm-repair.sh -C "$(dirname "$NFQWS2")" nfqws2 |
        docker run -i --rm --network none --cap-add NET_ADMIN -w /src d2k-firewall-1421 \
            sh -c 'tar xf - && sh scripts/lab-ndm-repair.sh inside'
    exit $?
fi
[ -f /.dockerenv ] || exit 1
FWTYPE=iptables DISABLE_IPV4=0 DISABLE_IPV6=0 ZAPRET2_DIR=/tmp
echo ENABLED=1 >/tmp/config
get_wan_ifaces4() { echo eth0; }
get_wan_ifaces6() { echo eth0; }
logger() { echo "$*" >&2; }
eval "$(sed -n '/^z2k_fw_snapshot()/,/^)/p' files/S99zapret2.new)"
eval "$(sed -n '/^# z2k:shared:own_rules:begin/,/^# z2k:shared:own_rules:end/p' lib/install.sh)"
dump() {
    local t
    for t in iptables ip6tables; do
        "$t" -t mangle -S
    done
    iptables -t nat -S
}
for t in iptables ip6tables; do
    "$t" -t mangle -N D2K_IN
    "$t" -t mangle -N Z2K_MSS_OTHER
    "$t" -t mangle -A FORWARD -j D2K_IN
    "$t" -t mangle -A FORWARD -j Z2K_MSS_OTHER
    "$t" -t mangle -A D2K_IN -j RETURN
    "$t" -t mangle -A OUTPUT -m comment --comment z2k-other -j ACCEPT
    "$t" -t mangle -A OUTPUT -j NFQUEUE --queue-num 210 --queue-bypass
    # The NDM coalescing check requires a live engine queue, DNS alone is insufficient.
    for proto in tcp udp; do
        "$t" -t mangle -A POSTROUTING -p "$proto" -j NFQUEUE --queue-num 200 --queue-bypass
    done
done
dump >/tmp/before
./nfqws2 --qnum=200 >/tmp/engine.log 2>&1 &
pid=$!
sleep 1
kill -0 "$pid" || { cat /tmp/engine.log; exit 1; }
head -1 /tmp/engine.log
for t in iptables ip6tables; do
    "$t" -t mangle -A OUTPUT -p udp --sport 53 -m string --algo bm --icase --string googlevideo -j NFQUEUE --queue-num 210 --queue-bypass
    "$t" -t mangle -N Z2K_MSS
    "$t" -t mangle -I FORWARD 2 -p tcp --tcp-flags SYN,RST SYN -j Z2K_MSS
    for i in 1 2 3; do
        "$t" -t mangle -A Z2K_MSS -i eth$i -p tcp --tcp-flags SYN,RST SYN -m comment --comment z2k-inbound-mss -j TCPMSS --clamp-mss-to-pmtu -c 8 800
    done
done
iptables -t nat -N zapret2_nat
iptables -t nat -A POSTROUTING -j zapret2_nat
iptables -t nat -A zapret2_nat -o eth0 -m mark --mark 0x40000000/0x40000000 -p udp -j MASQUERADE
iptables -t nat -A zapret2_nat -o eth0 -m mark --mark 0x40000000/0x40000000 -p tcp --dport 443 -j MASQUERADE
dump >/tmp/expected
z2k_fw_snapshot save
check() {
    z2k_fw_snapshot repair
    dump >/tmp/actual
    diff -u /tmp/expected /tmp/actual
    kill -0 "$pid"
}
for t in iptables ip6tables; do
    "$t" -t mangle -D OUTPUT 3
    check
    "$t" -t mangle -D Z2K_MSS 2
    check
    "$t" -t mangle -L Z2K_MSS -vnx | awk '$1==8 && $2==800 {n++} END{exit n!=2}'
    "$t" -t mangle -F Z2K_MSS
    iptables -t nat -F zapret2_nat
    check
    "$t" -t mangle -D FORWARD 2
    "$t" -t mangle -F Z2K_MSS
    "$t" -t mangle -X Z2K_MSS
    check
    echo "$t order, counters and PID OK"
done
iptables -t nat -D POSTROUTING -j zapret2_nat
iptables -t nat -F zapret2_nat
iptables -t nat -X zapret2_nat
mkdir /tmp/bin
ln -s /bin/false /tmp/bin/iptables-restore
if PATH=/tmp/bin:$PATH z2k_fw_snapshot repair; then exit 1; fi
kill -0 "$pid"
check
iptables -t mangle -D FORWARD 2
iptables -t mangle -I FORWARD -j ACCEPT
if z2k_fw_snapshot repair; then exit 1; fi
iptables -t mangle -D FORWARD 1
check
# Run the real NDM mutex with a minimal init exposing only the repair entry.
cat >/tmp/init <<'INIT'
#!/bin/sh
[ "$1" = start_fw ] && [ "$Z2K_NDM_REPAIR" = 1 ] || exit 1
FWTYPE=iptables DISABLE_IPV4=0 DISABLE_IPV6=0 ZAPRET2_DIR=/tmp
get_wan_ifaces4() { echo eth0; }
get_wan_ifaces6() { echo eth0; }
eval "$(sed -n '/^z2k_fw_snapshot()/,/^)/p' files/S99zapret2.new)"
z2k_fw_snapshot repair && echo ok >>/tmp/runs
INIT
chmod +x /tmp/init
iptables -t nat -D zapret2_nat 1
jobs=""
for i in $(seq 1 12); do
    table=nat type=iptables INIT_SCRIPT=/tmp/init HOOK_SETTLE=.3 ZAPRET_CONFIG=/tmp/config sh files/000-zapret2.sh &
    jobs="$jobs $!"
done
for child in $jobs; do wait "$child"; done
for i in $(seq 1 5); do
    [ -d /tmp/zapret2-restart-fw.lock ] || break
    sleep 1
done
[ "$(cat /tmp/runs)" = ok ]
dump >/tmp/actual
diff -u /tmp/expected /tmp/actual
kill -0 "$pid"
echo "12 NDM events OK"
# With only dynamic chains remaining, recreate static entries without
# replaying deleted third-party jumps. Restore the lab peers independently.
for t in iptables ip6tables; do
    "$t" -t mangle -F FORWARD
    "$t" -t mangle -F Z2K_MSS
    "$t" -t mangle -X Z2K_MSS
    z2k_fw_snapshot repair
    "$t" -t mangle -I FORWARD 1 -j D2K_IN
    "$t" -t mangle -A FORWARD -j Z2K_MSS_OTHER
    check
done
kill "$pid"
wait "$pid" || :
# Run the fallback cleanup blocks with no init script installed.
for pass in 1 2; do
    (
        set +e
        eval "$(sed -n '/^    for chain in zapret2_nat z2k_masq_fix; do/,/^    done/p' lib/install.sh)"
        _z2k_sweep_our_rules
    )
    dump >/tmp/actual
    diff -u /tmp/before /tmp/actual
done
echo "retry, ambiguity, double cleanup OK"
