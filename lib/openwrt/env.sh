#!/bin/sh
# Общая среда для CLI, веб-панели и фоновых заданий OpenWrt.
export Z2K_PLATFORM=openwrt
export ZAPRET2_DIR=/opt/zapret2
export LIB_DIR=$ZAPRET2_DIR/lib
export Z2K_RKN_FP_MARK=$ZAPRET2_DIR/state/rkn-fp.sha256 Z2K_RKN_FP_COPY=$ZAPRET2_DIR/state/rkn-fp.list
export CONFIG_DIR=$ZAPRET2_DIR/etc INIT_SCRIPT=/etc/init.d/z2k FWTYPE=nftables
export DETECT_DIRS=$ZAPRET2_DIR/bin Z2K_YTIMG_STATE_DIR=$ZAPRET2_DIR/state/ytimg
export Z2K_DETECT_BIN=$ZAPRET2_DIR/bin/z2k-detect Z2K_MEDIA_DETECT=$ZAPRET2_DIR/bin/z2k-detect
export Z2K_AU_LOG_FILE=/tmp/z2k-log/z2k-auto-update.log AU_LOG_FILE=/tmp/z2k-log/z2k-auto-update.log
export WARP_BIN=$ZAPRET2_DIR/bin/z2k-warpd WARP_DEVICE=$ZAPRET2_DIR/state/warp/device.json
export WARP_INIT=$ZAPRET2_DIR/lib/openwrt/warp-init.sh
export PATH="$ZAPRET2_DIR/bin:/usr/sbin:/usr/bin:/sbin:/bin"

ow_queue_ready() {
    local q
    q=$(sed -n 's/^QNUM=\([0-9]*\)$/\1/p' "$ZAPRET2_DIR/config")
    awk -v q="$q" '$1==q {ok=1} END {exit !ok}' /proc/net/netfilter/nfnetlink_queue 2>/dev/null
}

ow_panel_ready() {
    local www=$ZAPRET2_DIR/webpanel url
    [ -s "$www/bind" ] || return 1
    url="http://$(cat "$www/bind"):$(cat "$www/port")/cgi-bin/api/status"
    [ "$(curl --noproxy '*' -s --max-time 2 -o /dev/null -w '%{http_code}' "$url")" = 401 ]
}

ow_refresh_rules() {
    ow_with_service_lock _ow_refresh_rules
}

_ow_refresh_rules() {
    "$INIT_SCRIPT" running engine >/dev/null 2>&1 || return 0
    sh "$ZAPRET2_DIR/lib/openwrt/network.sh" apply
}

# Управление движком и обновление списков берут этот замок перед
# изменением конфига или сетевых правил.
ow_with_service_lock() (
    if [ "${OW_SERVICE_LOCK_HELD:-0}" = 1 ]; then
        "$@"
        exit $?
    fi
    local OW_SERVICE_LOCK_HELD=1
    exec 6>"$ZAPRET2_DIR/.service.lock" || exit 1
    busybox flock 6 || exit 1
    "$@" 6>&-
)

ow_service_run() {
    Z2K_OW_SERVICE_LOCKED=1 "$INIT_SCRIPT" "$@"
}

ow_service_internal() {
    ow_with_service_lock ow_service_apply "$@"
}

ow_set_engine_enabled() (
    local config="$ZAPRET2_DIR/config"
    [ "$(grep '^ENABLED=' "$config" 2>/dev/null)" != "ENABLED=$1" ] || exit 0
    . "$LIB_DIR/utils.sh"
    set_flag ENABLED "$1" "$config"
)

ow_list_update_records() {
    local record pending="$ZAPRET2_DIR/.update-lists-restart-pending"
    for record in "$ZAPRET2_DIR"/.update-lists-changed.*; do
        # Пока файл-кандидат существует, публикация ещё не завершилась.
        if [ -L "$record/source" ] && [ ! -e "$record/source" ] && [ -L "$record/source" ]; then
            printf '%s\n' "$record"
        fi
    done
    for record in "$pending" "$pending".*; do
        if [ -d "$record" ]; then printf '%s\n' "$record"; fi
    done
}

ow_clear_list_updates() {
    local record
    [ -n "$1" ] || return 0
    while IFS= read -r record; do
        rm -f "$record/source" || return 1
        if [ -d "$record" ] && ! rmdir "$record" 2>/dev/null && [ -d "$record" ]; then
            echo "Не удалось подтвердить загрузку списка: $record" >&2
            return 1
        fi
    done <<EOF
$1
EOF
}

ow_service_apply() {
    local action="$1" records pending="$ZAPRET2_DIR/.update-lists-restart-pending"
    shift
    case "$action" in
        start|boot|reload|restart) ;;
        *) ow_service_run "$action" "$@"; return ;;
    esac
    records=$(ow_list_update_records)
    if [ -n "$records" ]; then
        # Запуск (в том числе после rollback) может оборваться до привязки
        # очереди. Попытка применения должна пережить такой сбой.
        if [ ! -d "$pending" ]; then
            mkdir "$pending" || return 1
            records="$records
$pending"
        fi
        # При start с тем же описанием procd может оставить старый процесс.
        if [ "$action" != restart ] && "$INIT_SCRIPT" running engine >/dev/null 2>&1; then
            action=restart
        fi
    fi
    ow_service_run "$action" "$@" || return $?
    ow_clear_list_updates "$records"
}

ow_service_manage() {
    local rt="${INIT_SCRIPT}-rt" rt_rc=0
    case "$1" in
        start|boot|restart|reload) ow_set_engine_enabled 1 || return 1 ;;
        stop)
            ow_set_engine_enabled 0 || return 1
            if [ -x "$rt" ]; then "$rt" stop || rt_rc=$?; fi
            ow_service_run "$@" || return $?
            ow_clear_list_updates "$(ow_list_update_records)" || return $?
            return "$rt_rc" ;;
    esac
    ow_service_apply "$@" || return $?
    # Internal list/strategy restarts use ow_service_internal. Only the
    # explicit service controls need to resume a stopped bridge.
    case "$1" in
        start|boot|restart|reload)
            if [ -x "$rt" ] && [ -x "$ZAPRET2_DIR/bin/z2k-rt-proxy" ] &&
               ! "$rt" running tunnel >/dev/null 2>&1; then
                "$rt" start
            fi ;;
    esac
}
