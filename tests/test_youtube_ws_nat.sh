#!/bin/sh
# За NAT TCP-ответ должен идти в тот же conntrack движка, что и SYN из LAN.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
mkdir -p "$tmp/ipset"
: >"$tmp/ipset/zapret-hosts-user-exclude.txt"
sed -e "s|^Z=/opt/zapret2|Z=$tmp|" -e "s|/var/run/|$tmp/|g" \
    -e 's|^busybox flock 9$|:|' lib/openwrt/network.sh >"$tmp/network"
cat >"$tmp/nft" <<'EOF'
#!/bin/sh
case "$1" in list) exit 1 ;; -c) cat "$3" ;; *) exit 1 ;; esac
EOF
chmod +x "$tmp/nft"
export PATH="$tmp:$PATH"
generate() {
    printf '%s\n' 'WAN_IFACE=wan' 'NFQWS2_PORTS_TCP=443,8443' 'NFQWS2_TCP_PKT_OUT=20' \
        'NFQWS2_PORTS_UDP=443' 'NFQWS2_UDP_PKT_IN=8' 'NFQWS2_UDP_PKT_OUT=8' \
        'DESYNC_MARK=0x40000000' 'QNUM=200' "NFQWS2_TCP_PKT_IN=$2" "NFQWS2_OPT='$1'" >"$tmp/config"
    sh "$tmp/network" check
}
generate '--name=GooglevideoWS --filter-tcp=443' 10 >"$tmp/on"
generate '--filter-tcp=443' 10 >"$tmp/off"
generate '--name=GooglevideoWS --filter-tcp=443' 0 >"$tmp/no-replies"
grep -q 'ws_reply { type filter hook prerouting priority -99;' "$tmp/on"
for family in 4 6; do
    grep -q "z2k incoming meta nfproto ipv$family .*tcp sport 443 ct mark .* return" "$tmp/on"
    grep -q "z2k ws_reply meta nfproto ipv$family .*tcp sport 443 ct mark .*ct reply packets 1-10 counter queue num 200 bypass" "$tmp/on"
done
if grep -Eq 'ws_reply|ws_mark' "$tmp/off" "$tmp/no-replies"; then exit 1; fi
grep ' udp ' "$tmp/on" >"$tmp/a"
grep ' udp ' "$tmp/off" >"$tmp/b"
cmp "$tmp/a" "$tmp/b"
echo '[PASS] OpenWrt WS, ответы отмеченных TCP-соединений после DNAT'

generate '--filter-tcp=443 --lua-desync=z2k_preflight:timeout=4' 10 >"$tmp/pf"
grep -q 'preflight_reply { type filter hook prerouting priority -99;' "$tmp/pf"
for family in 4 6; do
    grep -q "z2k incoming meta nfproto ipv$family .*tcp sport 443 return" "$tmp/pf"
    grep -q "z2k preflight_reply meta nfproto ipv$family .*tcp sport 443 ct reply packets 1-10 counter queue num 200 bypass" "$tmp/pf"
done
if grep -Eq 'ws_reply|ws_mark' "$tmp/pf"; then exit 1; fi
grep ' udp ' "$tmp/pf" >"$tmp/c"
cmp "$tmp/b" "$tmp/c"
echo '[PASS] OpenWrt Preflight, ответы TCP/443 после DNAT без WS'
