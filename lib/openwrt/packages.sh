#!/bin/sh
# Пакеты основной установки и отдельно устанавливаемого WARP.
ow_opkg_add() {
    local feed
    if ! opkg update; then
        # При неполных индексах opkg иногда устанавливает lighttpd без
        # зависимостей. Чужой недоступный feed этому не препятствует.
        for feed in openwrt_core openwrt_base openwrt_packages openwrt_kmods; do
            [ -s "/var/opkg-lists/$feed" ] || {
                echo "Недоступен индекс opkg $feed. Повторите установку после восстановления сети." >&2
                return 1
            }
        done
    fi
    opkg install "$@"
}

# Файл в /proc создаёт nfnetlink_queue. Для самого правила нужен ещё
# nft_queue. У встроенных модулей modprobe может вернуть ошибку, поэтому
# проверяем правило в транзакции без применения и без привязки к трафику.
ow_check_queue() {
    local table="z2k_probe_$$"
    [ -e /proc/net/netfilter/nfnetlink_queue ] || modprobe nfnetlink_queue 2>/dev/null || :
    modprobe nft_queue 2>/dev/null || :
    [ -e /proc/net/netfilter/nfnetlink_queue ] &&
        nft -c "create table inet $table; add chain inet $table test; add rule inet $table test queue num 0 bypass"
}

ow_dependencies() {
    if ow_check_queue 2>/dev/null; then
        ow_install_packages
    else
        ow_install_packages kmod-nft-queue
        ow_check_queue || die "Очередь nftables недоступна. Проверьте пакет kmod-nft-queue и версию ядра OpenWrt."
    fi
}

ow_install_packages() {
    local pkgs="${1:-}" dep new_http=0
    for dep in curl pgrep; do
        command -v "$dep" >/dev/null && continue
        case "$dep" in pgrep) pkgs="$pkgs procps-ng-pgrep" ;; *) pkgs="$pkgs $dep" ;; esac
    done
    if ! command -v lighttpd >/dev/null; then
        pkgs="$pkgs lighttpd"
        [ -e /etc/init.d/lighttpd ] || new_http=1
    fi
    # В новых версиях mod_setenv встроен. Пакет совместимости может
    # не содержать .so, поэтому проверяем его через менеджер пакетов.
    if [ ! -f /usr/lib/lighttpd/mod_setenv.so ]; then
        case "$OW_PM" in
            apk) apk info -e lighttpd-mod-setenv >/dev/null 2>&1 ;;
            opkg) opkg status lighttpd-mod-setenv | grep -q '^Status: .* installed$' ;;
        esac || pkgs="$pkgs lighttpd-mod-setenv"
    fi
    for dep in cgi auth authn_file; do
        [ -f "/usr/lib/lighttpd/mod_$dep.so" ] || pkgs="$pkgs lighttpd-mod-$dep"
    done
    if [ "$OW_PM" = opkg ]; then
        # Восстановить и прерванную ранее установку пакетов 24.10.
        [ -e /usr/lib/libpcre2-8.so.0 ] || pkgs="$pkgs libpcre2"
        [ -e /usr/lib/libz.so.1 ] || pkgs="$pkgs zlib"
    fi
    command -v fw4 >/dev/null || die "Требуется OpenWrt с firewall4"
    if [ -n "$pkgs" ]; then
        echo "Зависимости OpenWrt: ${pkgs# }"
        local rc=0
        case "$OW_PM" in
            apk) apk -U add $pkgs ;;
            opkg) ow_opkg_add $pkgs ;;
        esac || rc=$?
        # Дополнительный экземпляр от postinst не должен занять порт LuCI.
        # Уже установленный системный lighttpd не меняем.
        if [ "$new_http" = 1 ] && [ -x /etc/init.d/lighttpd ]; then
            /etc/init.d/lighttpd stop || true
            /etc/init.d/lighttpd disable || true
        fi
        [ "$rc" = 0 ] || die "Не удалось установить зависимости. Проверьте репозитории и версию ядра."
    fi
    for dep in ubus uci nft lighttpd curl pgrep; do
        command -v "$dep" >/dev/null || die "Не найдена команда $dep"
    done
    lighttpd -v >/dev/null || die "Не запускается lighttpd. Проверьте пакеты OpenWrt."
    curl -V >/dev/null || die "Не запускается curl. Проверьте пакеты OpenWrt."
}

ow_warp_packages() {
    set -- ip-full iptables-nft ip6tables-nft ipset kmod-tun kmod-ipt-ipset \
        iptables-mod-nfqueue iptables-mod-nflog iptables-mod-ipopt \
        iptables-mod-extra iptables-mod-conntrack-extra
    if command -v apk >/dev/null; then
        apk -U add "$@" || return 1
    else
        ow_opkg_add "$@" || return 1
    fi
}
