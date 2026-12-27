ARG ROOTFS=openwrt/rootfs:x86-64-25.12.7
FROM ${ROOTFS}
# При сборке нет NET_ADMIN. Ядро и очередь проверит установщик в запущенном
# контейнере с --network none, здесь загружаем только пользовательские пакеты.
COPY packages.sh /tmp/openwrt-packages.sh
RUN set -e; . /tmp/openwrt-packages.sh; \
    die() { echo "$*" >&2; exit 1; }; \
    if command -v apk >/dev/null; then OW_PM=apk; else OW_PM=opkg; fi; \
    mkdir -p /var/lock; \
    for attempt in 1 2 3; do (ow_install_packages) && break; [ "$attempt" -lt 3 ] || exit 1; sleep 2; done
RUN set -e; . /tmp/openwrt-packages.sh; \
    for attempt in 1 2 3; do (ow_warp_packages) && break; [ "$attempt" -lt 3 ] || exit 1; sleep 2; done; \
    rm /tmp/openwrt-packages.sh
ENTRYPOINT ["/bin/sh"]
