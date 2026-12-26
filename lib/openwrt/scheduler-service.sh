#!/bin/sh /etc/rc.common
USE_PROCD=1
START=99
STOP=08
start_service() {
    . /opt/zapret2/lib/openwrt/env.sh
    . "$ZAPRET2_DIR/lib/openwrt/dns.sh"
    ow_dns_sync apply || echo 'Не удалось применить записи Z2K в dnsmasq' >&2
    procd_open_instance scheduler
    procd_set_param command /bin/sh /opt/zapret2/z2k-scheduler.sh
    procd_set_param respawn 3600 5 5
    procd_set_param stderr 1
    procd_close_instance
}
