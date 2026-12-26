#!/bin/sh
# Адаптер записей для штатного dnsmasq OpenWrt. Собственный файл в /tmp/hosts
# повторно публикуется после перезагрузки. UCI, /etc/hosts и чужие файлы
# могут участвовать в проверке пересечений, но никогда не редактируются.
ow_dns_enabled() {
    command -v dnsmasq >/dev/null 2>&1 &&
        [ "$(uci -q get 'dhcp.@dnsmasq[0].ignore_hosts_dir' || :)" != 1 ]
}
ow_dns_records() {
    local f
    echo '# OpenWrt'
    for f in /etc/hosts /tmp/hosts/* "$ZAPRET2_DIR/state/dns.hosts"; do
        [ "$f" != /tmp/hosts/z2k ] && [ "$f" != /tmp/hosts/z2k-rt ] && [ -f "$f" ] || continue
        awk '{sub(/#.*/, ""); for (i=2;i<=NF;i++) print "ip host",tolower($i),$1}' "$f"
    done
}
ow_dns_change() (
    local file="$ZAPRET2_DIR/state/dns.hosts" tmp op=$1 name=$2 ip=$3
    case "$name" in ''|*[!A-Za-z0-9_.-]*) exit 1 ;; esac
    case "$ip" in ''|*[!0-9.]*) exit 1 ;; esac
    exec 7>/var/run/z2k-dns.lock
    busybox flock 7 || exit 1
    tmp=$(mktemp "$file.XXXXXX") || exit 1
    trap 'rm -f "$tmp"' EXIT
    if [ -f "$file" ]; then
        awk -v h="$name" -v ip="$ip" '!($1==ip && $2==h)' "$file" > "$tmp" || exit 1
    fi
    if [ "$op" = add ]; then
        printf '%s %s\n' "$ip" "$name" >> "$tmp" || exit 1
    fi
    mv -f "$tmp" "$file"
)
ow_dns_sync() (
    local src="$ZAPRET2_DIR/state/dns.hosts" dst=/tmp/hosts/z2k tmp
    exec 7>/var/run/z2k-dns.lock
    busybox flock 7 || exit 1
    if [ -e "$dst" ] || [ -L "$dst" ]; then
        [ ! -L "$dst" ] && grep -qxF '# managed by z2k' "$dst" || exit 1
    fi
    if [ "${1:-}" = remove ] || [ ! -s "$src" ]; then
        [ -f "$dst" ] || exit 0
        rm -f "$dst" || exit 1
    else
        ow_dns_enabled || exit 1
        [ ! -L /tmp/hosts ] && mkdir -p /tmp/hosts || exit 1
        tmp=$(mktemp /tmp/hosts/.z2k.XXXXXX) || exit 1
        trap 'rm -f "$tmp"' EXIT
        { echo '# managed by z2k'; cat "$src"; } > "$tmp" || exit 1
        chmod 644 "$tmp" && mv -f "$tmp" "$dst" || exit 1
    fi
    # HUP перечитывает hosts без прерывания DHCP или перезапуска процесса.
    ubus call service signal '{"name":"dnsmasq","signal":1}' >/dev/null 2>&1
)
ow_dns_command() {
    case "$1" in
        'show running-config') ow_dns_records ;;
        'more temp:ndnproxymain.conf')
            awk '$1=="nameserver" {print "dns_server =", $2, "."}' /tmp/resolv.conf.d/resolv.conf.auto 2>/dev/null ;;
        'system configuration save') ow_dns_sync apply ;;
        'ip host '*|'no ip host '*)
            local value
            value=${1#*ip host }
            if [ "${1%% *}" = no ]; then
                ow_dns_change del "${value% *}" "${value##* }"
            else
                ow_dns_change add "${value% *}" "${value##* }"
            fi ;;
        *) return 1 ;;
    esac
}
