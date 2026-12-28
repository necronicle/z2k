#!/bin/sh /etc/rc.common
USE_PROCD=1
START=98
STOP=09
proxy_kind() {
    # В /etc/rc.d к имени службы добавляется приоритет запуска или остановки.
    local name="${initscript##*/}"
    case "${name#[SK][0-9][0-9]}" in
        z2k-rt) echo rt ;;
        z2k-telegram) echo telegram ;;
        *) return 1 ;;
    esac
}
start_service() {
    local root=/opt/zapret2 kind
    kind=$(proxy_kind) || return 1
    case "$kind" in
        telegram)
            grep -q '^TG_PROXY_USER_DISABLED=1$' "$root/config" && return 0
            [ -x "$root/bin/tg-mtproxy-client" ] || return 1 ;;
        rt)
            [ -x "$root/bin/z2k-rt-proxy" ] && grep -qx ENABLED=1 "$root/config" &&
                /etc/init.d/z2k running engine >/dev/null 2>&1 || return 0 ;;
    esac
    procd_open_instance tunnel
    procd_set_param command /bin/sh "$root/lib/openwrt/proxy.sh" "$kind" serve
    procd_set_param respawn 3600 5 5
    procd_set_param stderr 1
    procd_close_instance
}
reload_service() {
    sh /opt/zapret2/lib/openwrt/proxy.sh "$(proxy_kind)" reload
}
service_stopped() {
    sh /opt/zapret2/lib/openwrt/proxy.sh "$(proxy_kind)" stop
}
