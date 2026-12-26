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
# В тесте достаточно имени интерфейса. Не передаём тестовый профиль движку.
WARP_DEVICE=/tmp/lab-device.json
echo '{"iface":"z2ktun0"}' > "$WARP_DEVICE"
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
fw4 reload
nft list chain inet fw4 forward | grep -q 'comment "z2k-warp"'
iptables -t mangle -S PREROUTING | grep -q 'Z2K_WARP'
nft list table inet z2k >/dev/null
warp_disable || exit 1
if ip rule show | grep -q 'lookup 989'; then exit 1; fi
if nft list chain inet fw4 forward | grep -q 'comment "z2k-warp"'; then exit 1; fi
[ ! -e /usr/share/nftables.d/chain-pre/forward/90-z2k-warp.nft ]
ip link del z2ktun0
rm -f "$WARP_LISTS_DIR/lab.txt" "$WARP_DEVICES_FILE" "$WARP_DEVICE" "$CONFIG_FILE"
