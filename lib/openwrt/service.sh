#!/bin/sh /etc/rc.common
USE_PROCD=1
START=96
STOP=11
Z=/opt/zapret2
# rc.common выполняет команду после подключения этого файла. Берём
# замок до procd и держим его до проверки очереди и подтверждения списков.
if [ "${Z2K_OW_SERVICE_LOCKED:-0}" != 1 ]; then
    case "$action" in
        start|boot|stop|restart|reload|shutdown|trace)
            . "$Z/lib/openwrt/env.sh"
            ow_with_service_lock ow_service_manage "$action" "$@"
            exit $? ;;
    esac
fi
start_service() {
    # rc.common вызывает procd_close_service даже после return 1. Выйти
    # из init-скрипта до отправки пустого описания службы в procd.
    sh "$Z/lib/openwrt/daemon.sh" validate >/dev/null || exit 1
    if ! sh "$Z/lib/openwrt/network.sh" apply; then
        echo "Не удалось применить правила Z2K. При ошибке на слове queue проверьте пакет kmod-nft-queue." >&2
        exit 1
    fi
    procd_open_instance engine
    procd_set_param command /bin/sh "$Z/lib/openwrt/daemon.sh" run
    procd_set_param respawn 3600 5 5
    procd_set_param stderr 1
    procd_set_param stdout 1
    procd_close_instance
}
service_started() {
    # rc.common возвращает результат этого вызова и для restart.
    . "$Z/lib/openwrt/env.sh"
    local remaining=10
    until procd_running z2k engine && ow_queue_ready; do
        if [ "$remaining" = 0 ]; then
            echo "Движок Z2K не запустился или не подключился к NFQUEUE. Проверьте logread -e z2k." >&2
            return 1
        fi
        sleep 1
        remaining=$((remaining - 1))
    done
    return 0
}
stop_service() {
    sh "$Z/lib/openwrt/network.sh" stop
}
