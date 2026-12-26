#!/bin/sh /etc/rc.common
USE_PROCD=1
START=98
STOP=09
start_service() {
    local root=/opt/zapret2
    . "$root/lib/openwrt/env.sh"
    grep -q '^GAME_WARP_ENABLED=1$' "$root/config" || return 0
    [ -x "$WARP_BIN" ] && [ -s "$WARP_DEVICE" ] || return 0
    # Берём номер таблицы из общего контроллера и проверяем до запуска
    # движка, в том числе при загрузке роутера без вызова warp_enable.
    (Z2K_WARP_SOURCE_ONLY=1; . "$root/z2k-warp.sh"; ow_warp_bind_cache && ow_warp_claim) || return 1
    procd_open_instance warp
    procd_set_param command /bin/sh "$root/lib/openwrt/warp-run.sh"
    procd_set_param respawn 3600 10 5
    procd_set_param stderr 1
    procd_close_instance
}

service_stopped() {
    [ -f /var/run/z2k-warp.routing ] || return 0
    # При замене дерева сохраняем GAME_WARP_ENABLED и ключ устройства.
    # Ночная проверка восстановит маршруты после готовности нового TUN.
    (
        Z2K_WARP_SOURCE_ONLY=1
        . /opt/zapret2/z2k-warp.sh
        warp_pbr_down
        warp_dns_capture_down
        warp_policy6_clear
        warp_dns_sets_destroy
        rm -f /var/run/z2k-warp.routing "$WARP_STATUS"
    )
}
