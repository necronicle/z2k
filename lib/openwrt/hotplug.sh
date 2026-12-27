#!/bin/sh
# hotplug-call подключает обработчики через точку. Не выходить из чужого shell.
case "$ACTION" in
    ifup|ifdown|ifupdate)
        if [ "$INTERFACE" = lan ] && /etc/init.d/z2k-panel enabled; then
            /etc/init.d/z2k-panel reload
        fi
        if [ "$INTERFACE" = lan ] && /etc/init.d/z2k-telegram running tunnel; then
            /etc/init.d/z2k-telegram reload
        fi
        if [ "$INTERFACE" = lan ] && /etc/init.d/z2k-rt running tunnel; then
            /etc/init.d/z2k-rt reload
        fi
        (
            . /opt/zapret2/lib/openwrt/env.sh
            ow_refresh_rules
        )
        ;;
esac
