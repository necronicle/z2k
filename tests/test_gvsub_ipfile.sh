#!/bin/sh
# В режиме WS масштаб разрешён только
# после установки селектора исходящих пакетов соответствующей семьи.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^# BEGIN youtube-ws-fw$/,/^# END youtube-ws-fw$/p' files/S99zapret2.new |
    sed "s@/var/run/z2k-ws@$tmp/z2k-ws@g" > "$tmp/fw"
. "$tmp/fw"
get_wan_ifaces4() { echo ppp0; }
get_wan_ifaces6() { echo wan6; }
logger() { :; }
mock_ipt() {
    echo "$*" >> "$tmp/cmd"
    case " $* " in
        *' -C '*|*' -D '*|*' -S '*) return 1 ;;
        *' -m u32 '*) [ "$broken" != 1 ] && [ "$broken" != "$family_stub" ] ;;
    esac
}
iptablesw() { family_stub=4 mock_ipt "$@"; }
ip6tablesw() { family_stub=6 mock_ipt "$@"; }
QNUM=203 NFQWS2_TCP_PKT_OUT=25 NFQWS2_TCP_PKT_IN=10 DESYNC_MARK=0x40000000 DISABLE_IPV4=0 DISABLE_IPV6=0
NFQWS2_OPT="--name=GooglevideoWS --filter-tcp=443"
NFQWS2_ENABLE=1 FWTYPE=iptables broken=0
z2k_ws_fw_start
for f in 4 6; do test -e "$tmp/z2k-ws.$f"; done
grep -q -- '--connbytes 26: .* --queue-num 203 --queue-bypass' "$tmp/cmd"
grep -q -- '-o ppp0 .*--u32 0>>22&0x3C@12&0xFFFF=1' "$tmp/cmd"
grep -q -- '-o wan6 .*--u32 52&0xFFFF=1' "$tmp/cmd"
! grep -Eq 'queue-num 210|--sport 53|gv-ips' "$tmp/cmd" || exit 1
# A failed reapply must revoke stale readiness for just that family.
for broken in 4 6; do
    if [ "$broken" = 4 ]; then intact=6; else intact=4; fi
    z2k_ws_fw_start
    test ! -e "$tmp/z2k-ws.$broken"
    test -e "$tmp/z2k-ws.$intact"
done
broken=0
z2k_ws_fw_start
for f in 4 6; do test -e "$tmp/z2k-ws.$f"; done
z2k_ws_fw_stop
for f in 4 6; do test ! -e "$tmp/z2k-ws.$f"; done
NFQWS2_TCP_PKT_IN=0
z2k_ws_fw_start
for f in 4 6; do test ! -e "$tmp/z2k-ws.$f"; done
NFQWS2_TCP_PKT_IN=10
broken=1
z2k_ws_fw_start
for f in 4 6; do test ! -e "$tmp/z2k-ws.$f"; done
: > "$tmp/cmd"
NFQWS2_OPT=''
z2k_ws_fw_start
! grep -q -- '-j NFQUEUE' "$tmp/cmd" || exit 1
echo 'PASS: WS queue readiness, rollback and disable'
