#!/bin/sh
# Use d2k-firewall-1421 with Debian ipset installed. No host networking.
set -e
if [ "${1:-}" != inside ]; then
    cd "$(dirname "$0")/.."
    : "${NFQWS2:?Set NFQWS2 to the Linux nfqws2 path}"
    COPYFILE_DISABLE=1 tar cf - files/S99zapret2.new common/ipt.sh scripts/lab-ndm-queue.sh -C "$(dirname "$NFQWS2")" nfqws2 |
        docker run -i --rm --network none --cap-add NET_ADMIN -w /src z2k-lab-892 \
            sh -c 'tar xf - && sh scripts/lab-ndm-queue.sh inside'
    exit $?
fi
[ -f /.dockerenv ] || exit 1
. ./common/ipt.sh
eval "$(sed -n '/^z2k_fw_snapshot()/,/^)/p; /^start_fw()/,/^}/p; /^_fw_nfqws_post4()/,/^z2k_udp_masquerade_fix_start()/p' files/S99zapret2.new | sed '/^z2k_udp_masquerade_fix_start()/d')"
eval "$(sed -n '/^z2k_udp_masquerade_fix_start()/,/^}/p' files/S99zapret2.new)"
ZAPRET2_DIR=/tmp FWTYPE=iptables DISABLE_IPV4=0 DISABLE_IPV6=0 QNUM=200
NFQWS2_ENABLE=1 NFQWS2_PORTS_TCP=443 NFQWS2_PORTS_UDP=443
NFQWS2_TCP_PKT_OUT=20 NFQWS2_TCP_PKT_IN=10 NFQWS2_UDP_PKT_OUT=8 NFQWS2_UDP_PKT_IN=8
NFQWS2_OPT="--name=GooglevideoWS --filter-tcp=443" Z2K_IPT_NAT_CHAIN=zapret2_nat DESYNC_MARK=0x40000000
echo ENABLED=1 >/tmp/config
get_wan_ifaces4() { echo eth3; }
get_wan_ifaces6() { echo eth3; }
eval "$(sed -n '/^# BEGIN youtube-ws-fw$/,/^# END youtube-ws-fw$/p' files/S99zapret2.new)"
ip6tablesw() { ip6tables -w "$@" 2>/dev/null; }
iptablesw() { iptables -w "$@" 2>/dev/null; }
logger() { echo "$*" >&2; }
on_off_function() { local add="$1"; shift 3; "$add" "$@"; }
for name in linux_fwtype z2k_connmark_init z2k_conntrack_tune_start z2k_sweep_stale_wan_nfqueue \
    z2k_ensure_user_exclude_file z2k_seed_local_exclusions z2k_seed_user_exclusions z2k_fw_is_iptables \
    exists z2k_policy_connmark_start z2k_rst_filter_purge z2k_retire_video_dns z2k_gvsub_fw_start ipt_print_op; do
    eval "$name() { :; }"
done
zapret_apply_firewall() {
    for family in 4 6; do
        for proto in tcp udp; do
            "_fw_nfqws_post$family" 1 "-p $proto -m set --match-set zport_$proto dst" "$QNUM" eth3
            "_fw_nfqws_pre$family" 1 "-p $proto -m set --match-set zport_$proto src" "$QNUM" eth3
        done
    done
}
ipset create nozapret hash:net
ipset create nozapret6 hash:net family inet6
for proto in tcp udp; do
    ipset create zport_$proto bitmap:port range 0-65535
    ipset add zport_$proto 443
done
./nfqws2 --qnum=200 >engine.log 2>&1 &
pid=$!
sleep 1
kill -0 "$pid"
for t in iptables ip6tables; do
    "$t" -t mangle -N _NDM_FORWARD
    "$t" -t mangle -A FORWARD -j _NDM_FORWARD
    for c in OUTPUT FORWARD; do
        for pattern in googlevideo youtube gvt1; do
            "$t" -t mangle -I "$c" -p udp --sport 53 -m string --algo bm --string "$pattern" -j NFQUEUE --queue-num 210 --queue-bypass
        done
    done
done
# The real init does not use errexit. Its -C checks return 1 for absent rules.
apply() ( set +e; start_fw )
apply
test -s /var/run/z2k-fw-static/key
counts() {
    "$1" -t mangle -S | awk '
        / --queue-num 210 / {dns++}
        / --queue-num 200 / {if ($2=="POSTROUTING") out++; else if ($2=="INPUT" || $2=="FORWARD") inc++}
        END{print out+0,inc+0,dns+0}'
}
Z2K_NDM_REPAIR=1
for t in iptables ip6tables; do
    test "$(counts "$t")" = "2 4 6"
    # Losing just one outbound rule leaves five engine and six DNS rules.
    # An incomplete installation must never be accepted as the new baseline.
    "$t" -t mangle -S POSTROUTING | grep ' --queue-num 200 ' | head -1 | sed 's/^-A /-D /' |
        while read -r rule; do "$t" -t mangle $rule; done
    test "$(counts "$t")" = "1 4 6"
    if z2k_fw_snapshot save; then
        echo "accepted incomplete $t snapshot" >&2
        exit 1
    fi
    test ! -e /var/run/z2k-fw-static/key
    apply
    test -s /var/run/z2k-fw-static/key
    test "$(counts "$t")" = "2 4 6"
    "$t" -t mangle -F POSTROUTING
    "$t" -t mangle -F INPUT
    "$t" -t mangle -S FORWARD | grep -E ' --queue-num 200 | -j Z2K_MSS$' | sed 's/^-A /-D /' |
        while read -r rule; do "$t" -t mangle $rule; done
    "$t" -t mangle -F Z2K_MSS
    "$t" -t mangle -X Z2K_MSS
    "$t" -t mangle -I FORWARD -m comment --comment firmware -j RETURN
    echo "$t after NDM: $(counts "$t")"
    test "$(counts "$t")" = "0 0 6"
    apply
    echo "$t after repair: $(counts "$t")"
    test "$(counts "$t")" = "2 4 6"
    "$t" -t mangle -C FORWARD -m comment --comment firmware -j RETURN
    "$t" -t mangle -C FORWARD -j _NDM_FORWARD
    "$t" -t mangle -S Z2K_MSS | grep -q TCPMSS
    apply
    test "$(counts "$t")" = "2 4 6"
    "$t" -t mangle -S POSTROUTING | grep -q -- '-j Z2K_WS_OUT'
    "$t" -t mangle -F Z2K_WS_OUT
    "$t" -t nat -F Z2K_WS_TAG
    apply
    test "$("$t" -t mangle -S Z2K_WS_OUT | grep -c ' --queue-num 200 ')" = 1
    test "$("$t" -t nat -S Z2K_WS_TAG | grep -c ' -j CONNMARK ')" = 1
    kill -0 "$pid"
done
z2k_ws_fw_stop
for t in iptables ip6tables; do
    for table in mangle nat; do
        if "$t" -t "$table" -S | grep -q Z2K_WS; then exit 1; fi
    done
done
