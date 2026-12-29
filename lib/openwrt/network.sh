#!/bin/sh
# Одна транзакция только в нашей таблице. fw4 и чужие правила не трогаем.
set -e
Z=/opt/zapret2
exec 9>/var/run/z2k-net.lock
busybox flock 9
if nft list table inet z2k >/dev/null 2>&1 && ! nft list chain inet z2k owned_by_z2k >/dev/null 2>&1; then
    echo "Таблица inet z2k используется другой программой." >&2
    exit 1
fi
if [ "$1" = stop ]; then
    rm -f /var/run/z2k-ws.4 /var/run/z2k-ws.6
    if nft list table inet z2k >/dev/null 2>&1; then nft delete table inet z2k; fi
    exit 0
fi
. "$Z/config"
# При flow offload следующие ACK пройдут мимо netfilter. Не меняем
# глобальную настройку пользователя и оставляем исходный масштаб TCP.
ws=0
preflight=0
case "$NFQWS2_OPT" in
    *--lua-desync=z2k_preflight:*)
        if [ "${NFQWS2_TCP_PKT_IN:-0}" -gt 0 ] && [ "${NFQWS2_TCP_PKT_OUT:-0}" -gt 0 ]; then
            preflight=1
        fi ;;
    *"--name=GooglevideoWS "*)
        if [ "${NFQWS2_TCP_PKT_IN:-0}" -gt 0 ] && [ "${NFQWS2_TCP_PKT_OUT:-0}" -gt 0 ] &&
           [ "$(uci -q get 'firewall.@defaults[0].flow_offloading' 2>/dev/null)" != 1 ] &&
           [ "$(uci -q get 'firewall.@defaults[0].flow_offloading_hw' 2>/dev/null)" != 1 ]; then
            ws=1
        fi ;;
esac
interfaces() {
    # Явный выбор пользователя имеет приоритет. В остальных случаях — текущие
    # маршруты по умолчанию, в том числе несколько uplink и PPPoE.
    if [ -n "${WAN_IFACE:-}" ] && [ "$WAN_IFACE" != auto ]; then
        printf '%s\n' "$WAN_IFACE" | tr ' ,' '\n'
    else
        ip "-$1" route show default | awk '{for(i=1;i<NF;i++) if($i=="dev") print $(i+1)}'
    fi | awk '/^[A-Za-z0-9_.:+-]+$/ && !seen[$0]++ {printf "%s\"%s\"", sep,$0;sep=", "}'
}
rules() {
    local family="$1" ifaces proto ports out in reply
    ifaces=$(interfaces "$family")
    [ -n "$ifaces" ] || return 0
    echo "add element inet z2k wan$family { $ifaces }"
    for proto in tcp udp; do
        if [ "$proto" = tcp ]; then
            ports=$NFQWS2_PORTS_TCP; out=$NFQWS2_TCP_PKT_OUT; in=$NFQWS2_TCP_PKT_IN
        else
            ports=$NFQWS2_PORTS_UDP; out=$NFQWS2_UDP_PKT_OUT; in=$NFQWS2_UDP_PKT_IN
        fi
        [ -n "$ports" ] || continue
        case "$ports" in *[!0-9,-]*) return 1 ;; esac
        for n in "$out" "$in" "$QNUM"; do case "$n" in ''|*[!0-9]*) return 1 ;; esac; done
        [ "$out" = 0 ] || echo "add rule inet z2k outgoing meta nfproto ipv$family oifname @wan$family ct direction original $proto dport { $ports } ct original packets 1-$out counter queue num $QNUM bypass"
        if [ "$proto" = tcp ] && [ "$preflight" = 1 ]; then
            # До DNAT адрес назначения ответа отличается от адреса клиента
            # в SYN. Передаём движку первые ответы TCP/443 только после DNAT.
            reply="meta nfproto ipv$family iifname @wan$family ct direction reply tcp sport 443"
            echo "add rule inet z2k incoming $reply return"
            echo "add rule inet z2k preflight_reply $reply ct reply packets 1-$in counter queue num $QNUM bypass"
        fi
        if [ "$proto" = tcp ] && [ "$ws" = 1 ] && [ "$out" -gt 0 ]; then
            # Только SYN с окном 1 после NFQUEUE. Другие биты ct mark сохраняются.
            echo "add rule inet z2k ws_mark meta nfproto ipv$family oifname @wan$family ct direction original meta mark & $DESYNC_MARK == 0 tcp dport 443 tcp flags & (syn|ack|rst|fin) == syn tcp window 1 ct mark set ct mark | 0x02000000"
            echo "add rule inet z2k outgoing meta nfproto ipv$family oifname @wan$family ct direction original tcp dport 443 ct mark & 0x02000000 != 0 ct original packets > $out counter queue num $QNUM bypass"
            # В mangle ответ ещё адресован WAN-адресу. Для того же потока
            # движку нужен адрес клиента из SYN. Отдаём ответ один раз после DNAT.
            reply="meta nfproto ipv$family iifname @wan$family ct direction reply tcp sport 443 ct mark & 0x02000000 != 0"
            echo "add rule inet z2k incoming $reply return"
            echo "add rule inet z2k ws_reply $reply ct reply packets 1-$in counter queue num $QNUM bypass"
        fi
        [ "$in" = 0 ] || echo "add rule inet z2k incoming meta nfproto ipv$family iifname @wan$family ct direction reply $proto sport { $ports } ct reply packets 1-$in counter queue num $QNUM bypass"
    done
}
file=$(mktemp /tmp/z2k-fw.XXXXXX)
trap 'rm -f "$file"' EXIT
{
    echo 'add table inet z2k'
    echo 'delete table inet z2k'
    echo 'add table inet z2k'
    echo 'add chain inet z2k owned_by_z2k'
    echo 'add set inet z2k wan4 { type ifname; }'
    echo 'add set inet z2k wan6 { type ifname; }'
    echo 'add chain inet z2k outgoing { type filter hook postrouting priority mangle; policy accept; }'
    [ "$ws" = 0 ] || echo 'add chain inet z2k ws_mark { type filter hook postrouting priority -145; policy accept; }'
    echo 'add chain inet z2k incoming { type filter hook prerouting priority mangle; policy accept; }'
    reply_chain=
    if [ "$ws" = 1 ]; then reply_chain=ws_reply; fi
    if [ "$preflight" = 1 ]; then reply_chain=preflight_reply; fi
    if [ -n "$reply_chain" ]; then
        echo "add chain inet z2k $reply_chain { type filter hook prerouting priority -99; policy accept; }"
    fi
    # auto-merge нужен для пересекающихся пользовательских подсетей.
    for family in 4 6; do
        echo "add set inet z2k exclude$family { type ipv${family}_addr; flags interval; auto-merge; }"
    done
    awk '{ sub(/#.*/, ""); a=$1 }
        a ~ /^[0-9.]+(\/[0-9]+)?$/ && a ~ /\./ {print "add element inet z2k exclude4 { " a " }"; next}
        a ~ /^[0-9a-fA-F:]+(\/[0-9]+)?$/ && a ~ /:/ {print "add element inet z2k exclude6 { " a " }"}
    ' "$Z/ipset/zapret-hosts-user-exclude.txt"
    for chain in outgoing incoming; do
        case "$chain" in outgoing) dir=daddr ;; incoming) dir=saddr ;; esac
        echo "add rule inet z2k $chain ip $dir @exclude4 return"
        echo "add rule inet z2k $chain ip6 $dir @exclude6 return"
        echo "add rule inet z2k $chain meta mark & $DESYNC_MARK != 0 return"
        echo "add rule inet z2k $chain udp sport 4500 return"
        echo "add rule inet z2k $chain udp dport 4500 return"
    done
    if [ -n "$reply_chain" ]; then
        echo "add rule inet z2k $reply_chain ip saddr @exclude4 return"
        echo "add rule inet z2k $reply_chain ip6 saddr @exclude6 return"
        echo "add rule inet z2k $reply_chain meta mark & $DESYNC_MARK != 0 return"
    fi
    [ "${DISABLE_IPV4:-0}" = 1 ] || rules 4
    [ "${DISABLE_IPV6:-0}" = 1 ] || rules 6
} > "$file"
case "$1" in
    apply)
        nft -f "$file"
        [ "$preflight" = 1 ] || rm -f /tmp/z2k-gv-ips.txt
        for family in 4 6; do
            if grep -q "z2k ws_mark meta nfproto ipv$family " "$file"; then
                : > "/var/run/z2k-ws.$family"
            else
                rm -f "/var/run/z2k-ws.$family"
            fi
        done ;;
    check) nft -c -f "$file" ;;
    *) exit 2 ;;
esac
