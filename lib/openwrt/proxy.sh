#!/bin/sh
# procd следит за одним клиентом. Перенаправление действует на LAN, для
# Telegram ещё и на tailscale0, только пока все порты клиента открыты.
Z=/opt/zapret2
export ZAPRET2_DIR=$Z
. "$Z/config"
[ "$1" != route ] || set -- rt "$@"
kind=$1
case "$kind" in
    telegram)
        . "$Z/z2k-tg-redirect.sh"
        tbl=z2k_tg
        ports='1443 1444'
        binary=tg-mtproxy-client ;;
    rt)
        . "$Z/lib/openwrt/dns.sh"
        . "$Z/z2k-rt-route.sh" || exit 1
        tbl=z2k_rt
        ports=1445
        binary=z2k-rt-proxy
        sentinel=$(cat "$Z/etc/rt-address")
        case "$sentinel" in ''|*[!0-9.]*) exit 1 ;; esac ;;
    *) exit 2 ;;
esac

ports_ready() {
    local p hex n=0
    for p in $ports; do
        hex=$(printf '%04X' "$p")
        if cat /proc/net/tcp /proc/net/tcp6 2>/dev/null |
            awk -v p=":$hex" '$4=="0A" && $2 ~ (p "$") {yes=1} END {exit !yes}'; then
            n=$((n+1))
        fi
    done
    case "$1" in any) [ "$n" -gt 0 ] ;; all) set -- $ports; [ "$n" = "$#" ] ;; esac
}

rt_records() {
    local dst=/tmp/hosts/z2k-rt tmp domain pending="$RT_RUN/z2k-rt.dns-pending"
    [ "$kind" = rt ] || return 0
    if [ -e "$dst" ] || [ -L "$dst" ]; then
        [ ! -L "$dst" ] && grep -qxF '# managed by z2k-rt' "$dst" || return 1
    fi
    if [ "$1" = live ]; then
        ow_dns_enabled && [ ! -L /tmp/hosts ] && mkdir -p /tmp/hosts || return 1
        tmp=$(mktemp /tmp/hosts/.z2k-rt.XXXXXX) || return 1
        echo '# managed by z2k-rt' > "$tmp"
        while read -r domain; do
            case "$domain" in ''|*[!a-z0-9.-]*) continue ;; esac
            if ow_dns_records | awk -v d="$domain" '$3==d {found=1} END{exit !found}'; then continue; fi
            echo "$sentinel $domain" >> "$tmp"
        done < "$Z/etc/rt-domains"
        if cmp -s "$tmp" "$dst"; then
            rm -f "$tmp"
            [ -f "$pending" ] || return 0
        else
            chmod 644 "$tmp" && mv -f "$tmp" "$dst" || { rm -f "$tmp"; return 1; }
        fi
    else
        [ -e "$dst" ] || [ -f "$pending" ] || return 0
        rm -f "$dst" || return 1
    fi
    # The changed file alone doesn't mean a running dnsmasq reloaded it.
    if ubus call service signal '{"name":"dnsmasq","signal":1}' >/dev/null 2>&1 || ! pidof dnsmasq >/dev/null 2>&1; then
        rm -f "$pending"
    else
        : > "$pending"
        return 1
    fi
}

rt_dns() {
    case "$1" in
        bridge) rt_records live ;;
        fallback) rt_records stop ;;
    esac
}

# iifname работает и при запуске Tailscale после Z2K. Вход от устройства
# tailnet ограничен теми же адресатами Telegram, что и в LAN. Проверяем
# исходное назначение в input, чтобы чужой DNAT не открыл порты туннеля.
tg_redirect() {
    local family=$1 dst=$2 dports=$3 port=$4 src peer redirect
    case "$family" in
        ip) src=100.64.0.0/10 ;;
        ip6) src=fd7a:115c:a1e0::/48 ;;
    esac
    peer="iifname \"tailscale0\" $family saddr $src"
    redirect="$family daddr $dst tcp dport $dports redirect to :$port"
    echo "$prefix $redirect"
    echo "add rule inet $tbl lan $peer $redirect"
    echo "add rule inet $tbl input $peer ct status dnat tcp dport $port ct original $family daddr $dst ct original proto-dst $dports return"
}

rules() (
    local mode=$1 lan prefix cidr listeners pid
    exec 9>"/var/run/$tbl.lock"
    busybox flock 9 || exit 1
    if [ "$mode" = route ]; then
        # The worker may have finished a probe while LAN was down. Never
        # publish the sentinel without a working LAN redirect.
        [ "$kind" = rt ] && nft list chain inet "$tbl" lan 2>/dev/null | grep -q 'redirect to :1445' || exit 1
        shift
        rt_sample "$@"
        exit $?
    fi
    if nft list table inet "$tbl" >/dev/null 2>&1; then
        nft list chain inet "$tbl" owned_by_z2k >/dev/null 2>&1 || exit 1
        if [ "$mode" = stop ]; then nft delete table inet "$tbl" || exit 1; fi
    fi
    if [ "$mode" = stop ]; then
        [ "$kind" = rt ] || exit 0
        rm -f "$RT_RUN/z2k-rt.child" "$RT_RUN/z2k-rt.status"
        rt_release
        exit $?
    fi
    # procd often starts the listener before netifd has brought LAN up.
    # Register the child on readiness. A later reload has no $child of its own.
    if [ "$kind" = rt ]; then
        if [ "$mode" = guard ]; then
            rm -f "$RT_RUN/z2k-rt.child" "$RT_RUN/z2k-rt.status"
        elif [ -n "${child:-}" ]; then
            echo "$child" > "$RT_RUN/z2k-rt.child" || exit 1
        fi
    fi
    lan=$(ubus call network.interface.lan status 2>/dev/null | jsonfilter -e '@.l3_device' 2>/dev/null)
    case "$lan" in *[!a-zA-Z0-9_.:+-]*) exit 1 ;; '') mode=guard ;; esac
    listeners=$(echo "$ports" | sed 's/ /, /g')
    {
        echo "add table inet $tbl"
        echo "delete table inet $tbl"
        echo "add table inet $tbl"
        echo "add chain inet $tbl owned_by_z2k"
        echo "add chain inet $tbl input { type filter hook input priority filter - 5; policy accept; }"
        if [ "$mode" = live ]; then
            echo "add chain inet $tbl lan { type nat hook prerouting priority dstnat - 1; policy accept; }"
            echo "add rule inet $tbl input iifname \"$lan\" ct status dnat tcp dport { $listeners } return"
            prefix="add rule inet $tbl lan iifname \"$lan\""
            if [ "$kind" = rt ]; then
                echo "$prefix ip daddr $sentinel tcp dport 443 redirect to :1445"
            else
                tg_redirect ip "{ $(echo "$Z2K_TG_CIDRS" | sed 's/ /, /g') }" '{ 443, 5222 }' 1443
                while read -r cidr; do
                    tg_redirect ip "$cidr" 80 1444
                done < "$Z/etc/tg-cdn"
                if [ "${DISABLE_IPV6:-1}" = 0 ] && _z2k_tg_listening6; then
                    tg_redirect ip6 "{ $(echo "$Z2K_TG_CIDRS6" | sed 's/ /, /g') }" '{ 443, 5222 }' 1443
                fi
            fi
        fi
        echo "add rule inet $tbl input tcp dport { $listeners } drop"
    } | nft -f - || exit 1
    [ "$kind" = rt ] || exit 0
    if [ "$mode" = live ]; then
        pid=$(cat "$RT_RUN/z2k-rt.child" 2>/dev/null) && kill -0 "$pid" 2>/dev/null || exit 1
        # Keep probing even if DNS cannot be updated on the first try.
        rt_restore || rt_status "$pid" error 0 0
    else
        rm -f "$RT_RUN/z2k-rt.status"
        rt_records stop
    fi
)
cleanup() {
    trap - EXIT INT HUP TERM
    if [ -n "${child:-}" ]; then
        kill "$child" 2>/dev/null || :
        wait "$child" 2>/dev/null || :
    fi
    rules stop
}
case "$2" in
    route) shift; rules "$@"; exit $? ;;
    stop) rules stop; exit $? ;;
    reload) ports_ready all && rules live; exit $? ;;
    serve) ;;
    *) exit 2 ;;
esac
if ports_ready any; then
    echo "$kind — один из портов $ports уже занят" >&2
    exit 1
fi
rules guard || exit 1
trap cleanup EXIT
trap 'exit 0' INT HUP TERM
set -- --timeout=15m
for port in $ports; do set -- "$@" "--listen=:$port"; done
if [ "$kind" = telegram ]; then
    [ -z "${Z2K_RELAY_URL:-}" ] || set -- "$@" "--tunnel-url=$Z2K_RELAY_URL"
    [ -z "${Z2K_RELAY_SECRET:-}" ] || set -- "$@" "--tunnel-secret=$Z2K_RELAY_SECRET"
else
    set -- "$@" "--so-mark=$DESYNC_MARK" "--route-hook=$Z/lib/openwrt/proxy.sh"
fi
GODEBUG=asyncpreemptoff=1 "$Z/bin/$binary" "$@" &
child=$!
n=0
until ports_ready all; do
    kill -0 "$child" 2>/dev/null && [ "$n" -lt 8 ] || exit 1
    n=$((n + 1))
    sleep 1
done
rules live || exit 1
wait "$child"
result=$?
child=
exit "$result"
