#!/bin/sh
# Настоящие TUN, ipset, fw4 и PBR в отдельном netns. Без регистрации,
# реальных ключей, связи с Cloudflare или обращения к релею.
set -e
Z2K_WARP_SOURCE_ONLY=1
. /opt/zapret2/z2k-warp.sh
[ ! -f "$WARP_DEVICE" ]
mkdir -p /opt/etc/z2k-warp
if ow_warp_prepare 2>/dev/null; then echo 'claimed a foreign Warp directory' >&2; exit 1; fi
rmdir /opt/etc/z2k-warp
ow_warp_prepare
[ "$(readlink /opt/etc/z2k-warp)" = "$ZAPRET2_DIR/state/warp" ]
echo lab > /opt/etc/z2k-warp/edge-cache.json
[ -x "$WARP_BIN" ]
mkdir -p "$WARP_LISTS_DIR"
# Зарезервированные TEST-NET штатный фильтр намеренно отбрасывает.
printf '%s\n' 1.1.1.1 2606:4700:4700::1111 > "$WARP_LISTS_DIR/lab.txt"
echo '02:00:00:00:00:01' > "$WARP_DEVICES_FILE"
warp_devices_ips | grep -qx '192.168.77.8'
ip tuntap add mode tun dev z2ktun0
ip addr add 192.0.2.21/32 dev z2ktun0
ip link set z2ktun0 up
# Адрес нужен для выбора маршрута уже установленных соединений.
WARP_DEVICE=/tmp/lab-device.json
echo '{"iface":"z2ktun0","addr_v4":"192.0.2.21"}' > "$WARP_DEVICE"
fw4 start
nft list table inet z2k >/dev/null
ip route add blackhole 198.51.100.0/24 table 989
if ow_warp_claim 2>/dev/null; then echo 'claimed a foreign route' >&2; exit 1; fi
ip route del blackhole 198.51.100.0/24 table 989
ip -6 route add blackhole 2001:db8::/32 table 989
if ow_warp_claim 2>/dev/null; then echo 'claimed a foreign IPv6 route' >&2; exit 1; fi
warp_policy6_clear || :
ip -6 route show table 989 | grep -q '2001:db8::/32'
ip -6 route del blackhole 2001:db8::/32 table 989
ipset create z2k_warp hash:net
if ow_warp_claim 2>/dev/null; then echo 'claimed a foreign set' >&2; exit 1; fi
ipset list z2k_warp >/dev/null
ipset destroy z2k_warp
ipset create foreign_set hash:net
CONFIG_FILE=/tmp/lab-config
echo GAME_WARP_ENABLED=1 > "$CONFIG_FILE"
warp_ipset_all || exit 1
ipset test "$WARP_IPSET" 1.1.1.1
ipset test "$WARP_IPSET6" 2606:4700:4700::1111
warp_pbr_up || exit 1
ip rule show | grep -q 'lookup 989'
ip route show table 989 | grep -q 'dev z2ktun0'
nft list chain inet fw4 forward | grep -q 'comment "z2k-warp"'
# В изолированном контейнере lan-peer играет роль выбранной консоли.
# До conntrack заменяем локальный адрес на адрес консоли, как в telegram.sh.
ip addr add 192.0.2.2/32 dev lan-peer
ip route add 1.1.1.1/32 dev lan-peer
ip neigh replace 1.1.1.1 lladdr "$(cat /sys/class/net/lan0/address)" nud permanent dev lan-peer
check_lan_nat() {
    local rules
    nft -f - <<'EOF'
table inet warp_test {
    chain client { type filter hook prerouting priority raw; policy accept;
        iifname "lan0" ip saddr 192.0.2.2 ip daddr 1.1.1.1 ip saddr set 192.168.77.8
    }
    chain after_nat { type filter hook postrouting priority srcnat + 1; policy accept;
        oifname "z2ktun0" ip daddr 1.1.1.1 tcp dport 18081 counter
        oifname "z2ktun0" ip daddr 1.1.1.1 tcp dport 18081 ip saddr 192.0.2.21 ct reply ip daddr 192.0.2.21 counter
    }
}
EOF
    curl-real -s --noproxy '*' --max-time 1 http://1.1.1.1:18081/ >/dev/null || :
    rules=$(nft list chain inet warp_test after_nat)
    nft delete table inet warp_test
    echo "$rules" | grep -q '18081 counter packets [1-9]' || { echo 'LAN SYN missed the tunnel'; echo "$rules"; exit 1; }
    echo "$rules" | grep -q '192.0.2.21 counter packets [1-9]' || { echo 'Missing WARP source NAT for LAN'; echo "$rules"; exit 1; }
}
check_lan_nat
warp_pbr_up || exit 1
[ "$(nft list chain inet fw4 srcnat | grep -c 'comment "z2k-warp"')" = 1 ]
fw4 reload
nft list chain inet fw4 forward | grep -q 'comment "z2k-warp"'
[ "$(nft list chain inet fw4 srcnat | grep -c 'comment "z2k-warp"')" = 1 ]
check_lan_nat
# Если пропал только NAT, целое правило forward не должно мешать восстановлению.
handle=$(nft -a list chain inet fw4 srcnat | awk '/comment "z2k-warp"/ {print $NF}')
nft delete rule inet fw4 srcnat handle "$handle"
warp_forward_ensure
check_lan_nat
ip route del 1.1.1.1/32 dev lan-peer
ip addr del 192.0.2.2/32 dev lan-peer
iptables -t mangle -S PREROUTING | grep -q 'Z2K_WARP'
nft list table inet z2k >/dev/null
# Ручной SNAT пользователя не принадлежит Z2K.
nft 'add rule inet fw4 srcnat oifname "z2ktun0" snat ip to 192.0.2.21 comment "manual-snat"'
warp_disable || exit 1
if ip rule show | grep -q 'lookup 989'; then exit 1; fi
if nft list chain inet fw4 forward | grep -q 'comment "z2k-warp"'; then exit 1; fi
if nft list chain inet fw4 srcnat | grep -q 'comment "z2k-warp"'; then exit 1; fi
[ ! -e /usr/share/nftables.d/chain-pre/forward/90-z2k-warp.nft ]
[ ! -e /usr/share/nftables.d/chain-pre/srcnat/90-z2k-warp.nft ]
handle=$(nft -a list chain inet fw4 srcnat | awk '/comment "manual-snat"/ {print $NF}')
nft delete rule inet fw4 srcnat handle "$handle"
ip link del z2ktun0
rm -f "$WARP_LISTS_DIR/lab.txt" "$WARP_DEVICES_FILE" "$WARP_DEVICE" "$CONFIG_FILE"
