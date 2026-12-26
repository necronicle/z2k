#!/bin/sh /etc/rc.common
USE_PROCD=1
START=96
STOP=11
Z=/opt/zapret2
start_service() {
    sh "$Z/lib/openwrt/daemon.sh" validate >/dev/null || return 1
    sh "$Z/lib/openwrt/network.sh" apply || return 1
    procd_open_instance engine
    procd_set_param command /bin/sh "$Z/lib/openwrt/daemon.sh" run
    procd_set_param respawn 3600 5 5
    procd_set_param stderr 1
    procd_set_param stdout 1
    procd_close_instance
}
stop_service() {
    sh "$Z/lib/openwrt/network.sh" stop
}
