#!/bin/sh
# Только системная часть WARP. Регистрация, списки, выбор транспорта, DNS
# и политика остаются у общего z2k-warp.sh и подписанного z2k-warpd.
# Текущий общий warpd сам выбирает путь edge-cache.json. Держим его
# рядом с профилем и не используем уже существующий чужой каталог.
ow_warp_bind_cache() {
    local link=/opt/etc/z2k-warp store="$ZAPRET2_DIR/state/warp"
    if [ -e "$link" ] || [ -L "$link" ]; then
        [ "$(readlink "$link" 2>/dev/null)" = "$store" ] || {
            echo "WARP не запущен. Путь $link уже занят." >&2
            return 1
        }
    fi
    mkdir -p "$store" /opt/etc && chmod 700 "$store" || return 1
    [ -L "$link" ] || ln -s "$store" "$link"
}

ow_warp_unbind_cache() {
    if [ "$(readlink /opt/etc/z2k-warp 2>/dev/null)" = "$ZAPRET2_DIR/state/warp" ]; then
        rm -f /opt/etc/z2k-warp
    fi
}

ow_warp_prepare() {
    local bin
    if ! command -v ipset >/dev/null || ! command -v ip6tables-nft >/dev/null ||
       [ ! -e /usr/lib/iptables/libxt_NFQUEUE.so ] || [ ! -c /dev/net/tun ]; then
        . "$ZAPRET2_DIR/lib/openwrt/packages.sh"
        ow_warp_packages || return 1
    fi
    for bin in iptables ip6tables; do
        "$bin" -V 2>/dev/null | grep -q nf_tables || {
            echo "Для WARP требуется $bin с бэкендом nftables." >&2
            return 1
        }
    done
    ipset list -n >/dev/null 2>&1 && [ -c /dev/net/tun ] || {
        echo 'WARP требует поддержки ipset и TUN в ядре OpenWrt.' >&2
        return 1
    }
    ow_warp_bind_cache || return 1
    [ -x "$WARP_BIN" ] || sh "$ZAPRET2_DIR/z2k.sh" warp-engine
}

ow_warp_lan() {
    local lan
    lan=$(ubus call network.interface.lan status 2>/dev/null | jsonfilter -e '@.l3_device' 2>/dev/null)
    case "$lan" in ''|*[!A-Za-z0-9_.:+-]*) return 1 ;; esac
    printf '%s\n' "$lan"
}

# fw4 восстанавливает оба правила при reload. Адрес после masquerade
# нужен warp_sticky_match, чтобы следующие пакеты соединения остались в TUN.
ow_warp_forward() (
    local dir=/usr/share/nftables.d/chain-pre chain file line lan iface match
    local forward srcnat old handle tmp rules='' changed=''
    exec 9>/var/run/z2k-warp-fw.lock
    busybox flock 9 || exit 1
    if [ "$1" = up ]; then
        iface=$(warp_iface)
        case "$iface" in ''|*[!A-Za-z0-9_.:+-]*) exit 1 ;; esac
        lan=$(ow_warp_lan) || exit 1
        match="oifname \"$iface\" meta mark & $WARP_MARK == $WARP_MARK"
        forward="iifname \"$lan\" $match accept comment \"z2k-warp\""
        srcnat="meta nfproto ipv4 $match masquerade comment \"z2k-warp\""
    fi

    for chain in forward srcnat; do
        file=$dir/$chain/90-z2k-warp.nft
        if [ -e "$file" ] || [ -L "$file" ]; then
            if [ -L "$file" ] || [ ! -f "$file" ] || ! grep -qx '# managed by z2k' "$file"; then
                [ "$1" = down ] && continue
                echo "WARP не запущен. Путь $file уже занят." >&2
                exit 1
            fi
        fi
        old=$(nft -a list chain inet fw4 "$chain" 2>/dev/null | awk '/comment "z2k-warp" # handle [0-9]+$/ {print $NF}')
        if [ "$1" = up ]; then
            if [ "$chain" = forward ]; then line=$forward; else line=$srcnat; fi
            if grep -qxF "$line" "$file" 2>/dev/null; then
                # Пропавшее правило или дубликаты исправляем и при целом файле.
                case "$old" in ''|*[!0-9]*) ;; *) continue ;; esac
            else
                mkdir -p "$dir/$chain" || exit 1
                changed="$changed $chain"
            fi
        else
            rm -f "$file" || exit 1
        fi
        for handle in $old; do rules="$rules delete rule inet fw4 $chain handle $handle;"; done
        if [ "$1" = up ]; then rules="$rules insert rule inet fw4 $chain $line;"; fi
    done

    # Одна транзакция. При ошибке сохраняем прежние файлы для fw4 reload.
    [ -z "$rules" ] || printf '%s\n' "$rules" | nft -f - || exit 1
    for chain in $changed; do
        if [ "$chain" = forward ]; then line=$forward; else line=$srcnat; fi
        file=$dir/$chain/90-z2k-warp.nft
        tmp=$(mktemp "$file.XXXXXX") || exit 1
        if ! printf '# managed by z2k\n%s\n' "$line" > "$tmp" || ! mv -f "$tmp" "$file"; then
            rm -f "$tmp"
            exit 1
        fi
    done
)

ow_warp_claim() {
    local family
    [ ! -f /var/run/z2k-warp.routing ] || return 0
    for family in -4 -6; do
        if ip "$family" rule show | grep -Eq "lookup $WARP_TABLE( |$)" ||
           [ -n "$(ip "$family" route show table "$WARP_TABLE" 2>/dev/null)" ]; then
            echo "Таблица маршрутизации $WARP_TABLE уже занята." >&2
            return 1
        fi
    done
    if [ ! -f /var/run/z2k-warp.resources ]; then
        if ipset list -n 2>/dev/null | grep -Eq '^z2k_warp(6|_.*)?$' ||
           iptables -w -t mangle -S Z2K_WARP >/dev/null 2>&1 ||
           ip6tables -w -t mangle -S Z2K_WARP >/dev/null 2>&1; then
            echo 'Имена таблиц WARP уже заняты.' >&2
            return 1
        fi
        : >/var/run/z2k-warp.resources || return 1
    fi
    : >/var/run/z2k-warp.routing
}

# Список подключённых клиентов из DHCP и таблицы соседей, в формате панели.
ow_warp_neighbors() {
    local lan leases=/tmp/dhcp.leases selected="$WARP_LISTS_DIR/devices.txt"
    lan=$(ow_warp_lan) || return 0
    [ -f "$selected" ] || selected=/dev/null
    [ -r "$leases" ] || leases=/dev/null
    ip -4 neigh show dev "$lan" 2>/dev/null | awk -v leases="$leases" -v sel="$selected" '
        BEGIN {
            while ((getline s < sel)>0) {gsub(/-/,":",s); on[tolower(s)]=1}
            while ((getline < leases)>0) {
                mac=tolower($2); ip[mac]=$3
                if ($4!="*") label[mac]=$4
            }
        }
        /lladdr/ && !/FAILED/ {for(i=1;i<NF;i++) if($i=="lladdr") {mac=tolower($(i+1));ip[mac]=$1;active[mac]=1}}
        END {for(m in ip) if(length(m)==17 && m ~ /^[a-f0-9:]+$/ && ip[m] ~ /^[0-9.]+$/)
            printf "%s\037%s\037%s\037lan\037%d\037%d\n",m,ip[m],(label[m]?label[m]:m),active[m]+0,(m in on || ip[m] in on)}
    '
}

# Некоторые ядра OpenWrt поддерживают hash:ip, но не hash:mac.
# Разрешаем только адреса из актуальной таблицы соседей выбранного LAN.
ow_warp_devices6() {
    local lan selected
    lan=$(ow_warp_lan) || return 0
    selected=$(warp_devices_macs | tr '\n' ' ')
    [ -n "$selected" ] || return 0
    ip -6 neigh show dev "$lan" 2>/dev/null | awk -v macs=" $selected " '
        /lladdr/ && !/FAILED|INCOMPLETE/ {
            for (i=1;i<NF;i++)
                if ($i=="lladdr" && index(macs," " tolower($(i+1)) " ")) print $1
        }'
}
