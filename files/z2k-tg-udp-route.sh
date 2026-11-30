#!/bin/sh
# z2k-tg-udp-route.sh — селективная маршрутизация UDP к подсетям Telegram
# в TUN-интерфейс туннеля (z2ktg0, который создаёт клиент с --telegram-udp).
#
# Зачем: голос Telegram идёт отдельным UDP на высокие порты (596/599/1400/32002)
# к подсетям DC. Из nfqws2 он либо не виден вовсе (профиль по udp/443), либо
# бесполезен там, где линия просто дропает такие пакеты. Туннель — единственный
# путь. Правило матчит ТОЛЬКО адрес назначения из ipset z2k_tg_dc, поэтому
# остальной UDP (STUN, NTP, QUIC, игры, Discord) идёт как обычно.
#
# Использование:
#   z2k-tg-udp-route.sh once     — один проход (для NDM-хука и init)
#   z2k-tg-udp-route.sh daemon   — цикл каждые 2 с: доставляет слетевшие правила
#   z2k-tg-udp-route.sh stop     — снять правила/маршрут (маркер не трогает)
#
# Идемпотентно: ни одна ветка ничего не удаляет, кроме явного stop.

export PATH=/opt/sbin:/opt/bin:/sbin:/usr/sbin:/bin:/usr/bin

IF="${Z2K_TG_UDP_IF:-z2ktg0}"
SET4="${Z2K_TG_SET:-z2k_tg_dc}"
SET6="${Z2K_TG_SET6:-z2k_tg_dc6}"
MARK="${Z2K_TG_UDP_MARK:-0x8000000}"
TBL="${Z2K_TG_UDP_TABLE:-988}"
PREF="${Z2K_TG_UDP_PREF:-89}"
PIDF=/var/run/z2k-tg-udp-route.pid

up() {
    # Нет TUN — нет UDP-сессии в туннеле: ничего не трогаем.
    ip link show "$IF" >/dev/null 2>&1 || return 0

    ip -4 route replace default dev "$IF" table "$TBL" 2>/dev/null
    ip -4 rule show 2>/dev/null | grep -q "fwmark $MARK.*lookup $TBL" || \
        ip -4 rule add pref "$PREF" fwmark "$MARK/$MARK" table "$TBL" 2>/dev/null
    ip -6 route replace default dev "$IF" table "$TBL" 2>/dev/null
    ip -6 rule show 2>/dev/null | grep -q "fwmark $MARK.*lookup $TBL" || \
        ip -6 rule add pref "$PREF" fwmark "$MARK/$MARK" table "$TBL" 2>/dev/null

    iptables -t mangle -N Z2K_TG_UDP 2>/dev/null
    iptables -t mangle -C Z2K_TG_UDP -j MARK --set-xmark "$MARK/$MARK" 2>/dev/null || \
        iptables -t mangle -A Z2K_TG_UDP -j MARK --set-xmark "$MARK/$MARK" 2>/dev/null
    iptables -t mangle -C Z2K_TG_UDP -j ACCEPT 2>/dev/null || \
        iptables -t mangle -A Z2K_TG_UDP -j ACCEPT 2>/dev/null

    iptables -t mangle -C PREROUTING -i "br+" -p udp -m set --match-set "$SET4" dst -j Z2K_TG_UDP 2>/dev/null || \
        iptables -t mangle -I PREROUTING 1 -i "br+" -p udp -m set --match-set "$SET4" dst -j Z2K_TG_UDP 2>/dev/null
    iptables -t mangle -C PREROUTING -i "$IF" -j ACCEPT 2>/dev/null || \
        iptables -t mangle -I PREROUTING 1 -i "$IF" -j ACCEPT 2>/dev/null

    iptables -C FORWARD -o "$IF" -p udp -m set --match-set "$SET4" dst -j ACCEPT 2>/dev/null || \
        iptables -I FORWARD 1 -o "$IF" -p udp -m set --match-set "$SET4" dst -j ACCEPT 2>/dev/null
    iptables -C FORWARD -i "$IF" -p udp -m set --match-set "$SET4" src -m conntrack --ctstate ESTABLISHED -j ACCEPT 2>/dev/null || \
        iptables -I FORWARD 1 -i "$IF" -p udp -m set --match-set "$SET4" src -m conntrack --ctstate ESTABLISHED -j ACCEPT 2>/dev/null

    iptables -t nat -C POSTROUTING -o "$IF" -j ACCEPT 2>/dev/null || \
        iptables -t nat -I POSTROUTING 1 -o "$IF" -j ACCEPT 2>/dev/null
}

down() {
    while iptables -t mangle -C PREROUTING -i "br+" -p udp -m set --match-set "$SET4" dst -j Z2K_TG_UDP 2>/dev/null; do
        iptables -t mangle -D PREROUTING -i "br+" -p udp -m set --match-set "$SET4" dst -j Z2K_TG_UDP 2>/dev/null || break
    done
    while iptables -t mangle -C PREROUTING -i "$IF" -j ACCEPT 2>/dev/null; do
        iptables -t mangle -D PREROUTING -i "$IF" -j ACCEPT 2>/dev/null || break
    done
    while iptables -C FORWARD -o "$IF" -p udp -m set --match-set "$SET4" dst -j ACCEPT 2>/dev/null; do
        iptables -D FORWARD -o "$IF" -p udp -m set --match-set "$SET4" dst -j ACCEPT 2>/dev/null || break
    done
    while iptables -C FORWARD -i "$IF" -p udp -m set --match-set "$SET4" src -m conntrack --ctstate ESTABLISHED -j ACCEPT 2>/dev/null; do
        iptables -D FORWARD -i "$IF" -p udp -m set --match-set "$SET4" src -m conntrack --ctstate ESTABLISHED -j ACCEPT 2>/dev/null || break
    done
    while iptables -t nat -C POSTROUTING -o "$IF" -j ACCEPT 2>/dev/null; do
        iptables -t nat -D POSTROUTING -o "$IF" -j ACCEPT 2>/dev/null || break
    done
    iptables -t mangle -F Z2K_TG_UDP 2>/dev/null
    iptables -t mangle -X Z2K_TG_UDP 2>/dev/null
    ip -4 rule del pref "$PREF" fwmark "$MARK/$MARK" table "$TBL" 2>/dev/null
    ip -4 route flush table "$TBL" 2>/dev/null
    ip -6 rule del pref "$PREF" fwmark "$MARK/$MARK" table "$TBL" 2>/dev/null
    ip -6 route flush table "$TBL" 2>/dev/null
}

case "${1:-once}" in
    once)   up ;;
    stop)   down ;;
    daemon)
        if [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null; then
            exit 0
        fi
        echo $$ > "$PIDF"
        trap 'rm -f "$PIDF"' EXIT
        while :; do
            up
            sleep 2
        done
        ;;
    *)
        echo "usage: $0 once|daemon|stop" >&2
        exit 2
        ;;
esac
