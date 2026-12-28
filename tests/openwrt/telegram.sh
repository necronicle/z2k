#!/bin/sh
# Inside the offline OpenWrt fixture only. The peer plays the client and
# appears AFTER the router has installed its rules. No external destinations
# are reachable. Observe a SYN after Z2K's input guard, before fw4.
set -eu
[ -f /fixture/telegram.sh ] && [ -f /tmp/version ] || exit 2
ip link add tailscale0 type veth peer name tg-peer
ip link set tailscale0 up
ip link set tg-peer up
ip addr add 100.70.0.1/32 dev tailscale0
ip addr add 192.0.2.2/32 dev tg-peer
ip -6 addr add fd7a:115c:a1e0::1/128 dev tailscale0 nodad
ip -6 addr add 2001:db8::2/128 dev tg-peer nodad
ip route add 100.70.0.2/32 dev tailscale0
ip -6 route add fd7a:115c:a1e0::2/128 dev tailscale0
mac=$(cat /sys/class/net/tailscale0/address)
for dst in 149.154.167.50 168.119.95.238 203.0.113.1 2001:67c:4e8::1; do
    ip route add "$dst" dev tg-peer
    ip neigh replace "$dst" lladdr "$mac" nud permanent dev tg-peer
done

# Both ends live in one namespace. Present a non-local source to the router
# before conntrack, so the kernel doesn't discard the packet as a local loop.
probe() {
    local dst=$1 port=$2 want=$3 src=${4:-100.70.0.2} rules
    nft -f - <<EOF
table inet tg_test {
    chain peer { type filter hook prerouting priority raw; policy accept;
        iifname "tailscale0" ip saddr 192.0.2.2 ip saddr set $src
        iifname "tailscale0" ip6 saddr 2001:db8::2 ip6 saddr set fd7a:115c:a1e0::2
        iifname "tailscale0" tcp dport { 1443, 1444 } ip daddr set 100.70.0.1
    }
    chain other_redirect { type nat hook prerouting priority dstnat; policy accept;
        iifname "tailscale0" ip daddr 203.0.113.1 tcp dport 8443 redirect to :1443
    }
    chain seen { type filter hook prerouting priority dstnat + 1; policy accept;
        iifname "tailscale0" meta l4proto tcp counter
        iifname "tailscale0" ct status dnat counter
        iifname "tailscale0" tcp dport != { 1443, 1444 } drop
    }
    chain arriving { type filter hook input priority filter - 6; policy accept;
        iifname "tailscale0" meta l4proto tcp counter
    }
    chain received { type filter hook input priority filter - 4; policy accept;
        iifname "tailscale0" tcp dport 1443 counter drop
        iifname "tailscale0" tcp dport 1444 counter drop
    }
}
EOF
    curl-real -gs --noproxy '*' --max-time 2 "http://$dst:$port/" >/dev/null || :
    rules=$(nft list table inet tg_test)
    nft delete table inet tg_test
    echo "$rules" | grep -q 'tcp counter packets [1-9]' || { echo "No test packet for $dst:$port"; echo "$rules"; exit 1; }
    case "$want" in
        1443|1444) echo "$rules" | grep -q "dport $want counter packets [1-9]" && return 0 ;;
        blocked) [ "$(echo "$rules" | grep -c 'tcp counter packets [1-9]')" = 2 ] &&
            ! echo "$rules" | grep -Eq 'dport 144[34] counter packets [1-9]' && return 0 ;;
        skip) if ! echo "$rules" | grep -q 'dnat counter packets [1-9]'; then return 0; fi ;;
    esac
    echo "Unexpected Telegram route for $src to $dst:$port ($want)" >&2
    echo "$rules" >&2
    exit 1
}
probe 149.154.167.50 443 1443
probe 149.154.167.50 5222 1443
probe 168.119.95.238 80 1444
probe '[2001:67c:4e8::1]' 443 1443
probe 149.154.167.50 443 skip 192.0.2.9
probe 149.154.167.50 80 skip
probe 203.0.113.1 443 skip
probe 203.0.113.1 1443 blocked
probe 203.0.113.1 1444 blocked
probe 203.0.113.1 8443 blocked
ip link del tailscale0
