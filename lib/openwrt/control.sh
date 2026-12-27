#!/bin/sh
# Локальное управление, включая аварийное удаление без сети.
set -e
Z=/opt/zapret2
L=$Z/lib/openwrt
S=/etc/init.d/z2k
LUCI_CONTROLLER=/usr/share/ucode/luci/controller/z2k.uc
LUCI_MENU=/usr/share/luci/menu.d/luci-app-z2k.json
export ZAPRET2_DIR=$Z
links() {
    echo "/usr/bin/z2k $Z/z2k.sh"
    echo "$S $Z/init.d/z2k"
    echo "/etc/init.d/z2k-panel $Z/init.d/z2k-panel"
    echo "/etc/init.d/z2k-rt $Z/init.d/z2k-rt"
    echo "/etc/init.d/z2k-telegram $Z/init.d/z2k-telegram"
    echo "/etc/init.d/z2k-warp $Z/init.d/z2k-warp"
    echo "/etc/init.d/z2k-scheduler $Z/init.d/z2k-scheduler"
    echo "/etc/hotplug.d/iface/97-z2k $L/hotplug.sh"
}
check_link() {
    if [ -e "$1" ] || [ -L "$1" ]; then
        [ "$(readlink "$1")" = "$2" ] || { echo "Чужой файл: $1" >&2; return 1; }
    fi
}
check_paths() {
    links | while read -r path target; do check_link "$path" "$target" || exit 1; done
}
# LuCI необязательна. Обработчик читает адрес при каждом переходе, поскольку
# hotplug может сменить его после запуска панели.
luci_attach() (
    [ -f /usr/share/ucode/luci/dispatcher.uc ] && [ -d "${LUCI_MENU%/*}" ] &&
        [ -d "${LUCI_CONTROLLER%/*}" ] || exit 0
    for path in "$LUCI_CONTROLLER" "$LUCI_MENU"; do
        check_link "$path" "$L/${path##*/}" || exit 1
    done
    umask 022
    cat > "$L/z2k.uc" <<'UCODE' || exit 1
const fs = require('fs');
return {
    panel: function() {
        const dir = '/opt/zapret2/webpanel/';
        const addr = trim(fs.readfile(dir + 'bind') ?? '');
        const port = trim(fs.readfile(dir + 'port') ?? '');
        const ip = iptoarr(addr);
        http.header('Cache-Control', 'no-store');
        if (length(ip) == 4 && ip[0] != 127 &&
            match(port, /^[0-9]+$/) && +port >= 1024 && +port <= 65535)
            return http.redirect('http://' + addr + ':' + port + '/');

        http.status(503, 'Service Unavailable');
        http.header('Content-Type', 'text/plain; charset=UTF-8');
        http.write('Панель Z2K недоступна в локальной сети. Проверьте адрес LAN и выполните z2k panel по SSH.');
    }
};
UCODE
    cat > "$L/luci-app-z2k.json" <<'MENU' || exit 1
{
    "admin/services/z2k": {
        "title": "Z2K",
        "order": 90,
        "action": { "type": "function", "module": "luci.controller.z2k", "function": "panel" },
        "depends": { "acl": [ "luci-base" ] }
    }
}
MENU
    # Пункт меню публикуем только после обработчика.
    for path in "$LUCI_CONTROLLER" "$LUCI_MENU"; do
        [ -L "$path" ] || ln -s "$L/${path##*/}" "$path" || exit 1
    done
)
luci_detach() {
    local path
    for path in "$LUCI_MENU" "$LUCI_CONTROLLER"; do
        if [ "$(readlink "$path" 2>/dev/null)" = "$L/${path##*/}" ]; then rm -f "$path"; fi
    done
}
configure() {
    . "$L/env.sh"
    . "$Z/lib/utils.sh"
    . "$Z/lib/strategies.sh"
    . "$Z/lib/config_official.sh"
    mkdir -p "$Z/ipset" "$Z/extra_strats/cache/autocircular"
    touch "$Z/lists/whitelist.txt" "$Z/lists/extra-domains.txt" "$Z/lists/autohostlist-domains.txt" "$Z/ipset/zapret-hosts-user-exclude.txt"
    chmod 755 "$Z/ipset" "$Z/extra_strats/cache"
    # Lua под nobody читает только опубликованные файлы tcp16. Профиль
    # WARP и остальные закрытые файлы остаются доступны одному root.
    chmod 711 "$Z/state"
    if [ -d "$Z/state/warp" ]; then chmod 700 "$Z/state/warp"; fi
    chmod 644 "$Z/lists/"*.txt "$Z/ipset/zapret-hosts-user-exclude.txt"
    chown nobody "$Z/extra_strats/cache/autocircular" "$Z/lists/autohostlist-domains.txt"
    generate_strategies_conf "$Z/strats_new2.txt" "$STRATEGIES_CONF" || return 1
    generate_quic_strategies_conf "$Z/quic_strats.ini" "$QUIC_STRATEGIES_CONF" || return 1
    create_default_strategy_files || return 1
    create_official_config "$Z/config" || return 1
    chmod 600 "$Z/config"
    if [ ! -s "$Z/webpanel/port" ]; then echo 1987 > "$Z/webpanel/port"; fi
    if [ ! -s "$Z/webpanel/password" ]; then
        umask 077
        tr -d '-' </proc/sys/kernel/random/uuid > "$Z/webpanel/password"
    fi
    [ -s "$Z/webpanel/password" ] || return 1
    printf 'z2k:%s\n' "$(cat "$Z/webpanel/password")" > "$Z/webpanel/httpd.conf"
    chmod 600 "$Z/webpanel/password" "$Z/webpanel/httpd.conf"
    sh "$L/daemon.sh" validate || return 1
    sh "$L/network.sh" check
}
detach() {
    luci_detach
    for svc in "$S-scheduler" "$S-warp" "$S-rt" "$S-telegram" "$S-panel" "$S"; do
        [ -L "$svc" ] || continue
        "$svc" stop || true
        "$svc" disable || true
    done
    links | while read -r path target; do
        if [ "$(readlink "$path" 2>/dev/null)" = "$target" ]; then rm -f "$path"; fi
    done
}
attach() {
    . "$L/env.sh"
    check_paths
    links | while read -r path target; do
        mkdir -p "${path%/*}"
        [ -L "$path" ] || ln -s "$target" "$path"
    done
    if [ "${OW_AUTOSTART:-1}" = 1 ]; then "$S" enable; fi
    "$S-panel" enable
    "$S-panel" start
    if [ "${OW_START_ENGINE:-1}" = 1 ]; then "$S" start; fi
    local n=0
    while [ "$n" -lt 10 ]; do
        if { [ "${OW_START_ENGINE:-1}" = 0 ] ||
             { "$S" running engine && ow_queue_ready && nft list table inet z2k >/dev/null 2>&1; }; } &&
           "$S-panel" running http && ow_panel_ready; then
            "$S-telegram" enable
            "$S-telegram" start
            if [ -x "$Z/bin/z2k-rt-proxy" ]; then "$S-rt" enable; "$S-rt" start; fi
            "$S-warp" enable
            "$S-warp" start
            "$S-scheduler" enable
            "$S-scheduler" start
            if ! luci_attach; then
                luci_detach
                echo "Не удалось добавить Z2K в LuCI. Адрес панели доступен по команде z2k panel." >&2
            fi
            panel
            return 0
        fi
        n=$((n+1))
        sleep 1
    done
    echo "Службы не запустились. Проверьте logread -e z2k." >&2
    return 1
}
panel_password() (
    set +x
    umask 077
    # В BusyBox ash ключ -s отключает эхо терминала.
    printf 'Новый пароль панели Z2K: '
    # shellcheck disable=SC3045
    IFS= read -rs first || { echo 'Смена пароля отменена.' >&2; exit 1; }
    echo
    case "$first" in
        '') echo 'Пустой пароль не допускается.' >&2; exit 1 ;;
        *[[:cntrl:]]*) echo 'Уберите управляющие символы из пароля.' >&2; exit 1 ;;
    esac
    printf 'Повторите новый пароль: '
    # shellcheck disable=SC3045
    IFS= read -rs second || { echo 'Смена пароля отменена.' >&2; exit 1; }
    echo
    [ "$first" = "$second" ] || { echo 'Пароли не совпадают. Пароль не изменён.' >&2; exit 1; }

    # Обновление переносит password, а lighttpd читает httpd.conf при входе.
    # Блокируем замену установки только на время записи, включая вызов из меню.
    exec 8>/var/lock/z2k-install.lock
    busybox flock -n 8 || { echo 'Установка занята. Повторите позже.' >&2; exit 1; }
    cd "$Z/webpanel"
    for file in password httpd.conf; do
        [ -f "$file" ] && [ ! -L "$file" ] || { echo "Проверьте файл $file." >&2; exit 1; }
    done
    work=$(mktemp -d .passwd.XXXXXX)
    trap 'rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "$first" > "$work/password"
    printf 'z2k:%s\n' "$first" > "$work/httpd.conf"
    cp password "$work/previous"
    # Не прерывать запись между двумя переименованиями при закрытии SSH.
    trap '' HUP INT TERM
    mv "$work/password" password
    if ! mv "$work/httpd.conf" httpd.conf; then
        mv "$work/previous" password
        echo 'Не удалось изменить пароль панели.' >&2
        exit 1
    fi
    echo 'Пароль панели изменён. Войдите заново с именем z2k.'
)
panel() {
    echo "http://$(cat "$Z/webpanel/bind"):$(cat "$Z/webpanel/port")/ — пользователь z2k, пароль в $Z/webpanel/password"
}
# Только явные команды пользователя. Внутренний stop при restart не
# должен отменять повтор, если запуск или привязка NFQUEUE не удались.
manual_service() {
    local enabled=1 pending="$Z/.update-lists-restart-pending"
    [ "$1" != stop ] || enabled=0
    set_flag ENABLED "$enabled" "$Z/config" || return 1
    "$S" "$1" || return $?
    # service_started уже дождался и процесса, и очереди. После успешного
    # запуска текущие списки загружены, после stop повтор больше не нужен.
    [ ! -d "$pending" ] || rmdir "$pending"
}
case "${1:-menu}" in
    preflight)
        check_paths
        for table in z2k z2k_tg z2k_rt; do
            if nft list table inet "$table" >/dev/null 2>&1 && ! nft list chain inet "$table" owned_by_z2k >/dev/null 2>&1; then
                echo "Чужая таблица inet $table. Установка отменена." >&2
                exit 1
            fi
        done ;;
    configure) configure ;;
    attach) attach ;;
    detach) check_paths && detach ;;
    status|s|info) sh "$L/diag.sh"; panel ;;
    snapshot|rollback) exec sh "$L/snapshot.sh" "$1" ;;
    validate)
        . "$L/env.sh"
        sh "$Z/z2k-config-validator.sh" "$Z/config" || [ "$?" = 1 ]
        sh "$L/daemon.sh" validate
        sh "$L/network.sh" check ;;
    diag|d|diagnostics|healthcheck) exec sh "$L/diag.sh" ;;
    start|stop|restart)
        . "$L/env.sh"
        . "$Z/lib/utils.sh"
        ow_with_service_lock manual_service "$1" ;;
    reload|enable|disable) exec "$S" "$1" ;;
    panel) panel ;;
    passwd) panel_password ;;
    warp) shift; exec sh "$Z/z2k-warp.sh" "${1:-status}" ;;
    media) . "$L/env.sh"; exec sh "$Z/z2k-media-test.sh" manual "${2:-}" ;;
    uninstall|remove)
        if [ "${Z2K_UNINSTALL_CONFIRMED:-0}" != 1 ]; then
            printf 'Удалить Z2K вместе с настройками? [y/N] '
            read -r answer
            case "$answer" in y|Y|да) ;; *) exit 0 ;; esac
        fi
        check_paths
        detach
        if [ -f /var/run/z2k-warp.resources ]; then
            sh "$Z/z2k-warp.sh" remove >/dev/null 2>&1 || echo 'Проверьте очистку правил WARP' >&2
        fi
        . "$L/warp.sh"
        ow_warp_unbind_cache
        . "$L/dns.sh"
        ow_dns_sync remove || echo 'Проверьте записи Z2K в /tmp/hosts' >&2
        rm -rf "$Z"
        echo 'Z2K удалён. Системные пакеты сохранены.'
        ;;
    menu|m)
        echo 'Z2K · OpenWrt beta'
        echo '1 — состояние, 2 — запуск, 3 — остановка, 4 — панель, 5 — обновление, 6 — удаление'
        echo '7 — сменить пароль панели'
        read -r action
        case "$action" in
            1) exec "$0" status ;; 2) exec sh "$0" start ;; 3) exec sh "$0" stop ;;
            4) panel ;; 5) exec "$Z/z2k.sh" update ;; 6) exec "$Z/z2k.sh" uninstall ;;
            7) panel_password ;;
            *) exit 0 ;;
        esac ;;
    *) echo "Неизвестная команда. См. z2k help" >&2; exit 1 ;;
esac
