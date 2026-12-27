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

# Ручное управление, рестарт списков и восстановление правил
# захватывают этот замок перед сетевым замком в network.sh.
ow_with_service_lock() (
    exec 6>"$ZAPRET2_DIR/.service.lock" || exit 1
    busybox flock 6 || exit 1
    "$@" 6>&-
)
