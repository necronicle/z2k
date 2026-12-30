#!/bin/sh
# Для публичных отчётов не выводим содержимое конфига, DHCP, журналы,
# содержимое списков, адреса WAN/LAN и параметры командной строки процессов.
Z=/opt/zapret2
. "$Z/lib/openwrt/env.sh"
echo '=== Z2K OpenWrt beta ==='
"$Z/z2k.sh" version
"$Z/z2k.sh" platform
printf 'Linux %s · firewall4\n' "$(uname -r)"
if [ -r "$Z/config" ]; then
    if grep -q -- '--name=GooglevideoWS .*--lua-desync=z2k_ws_retry' "$Z/config"; then
        echo 'Видео YouTube — остался старый профиль. Пересоберите конфиг.'
    elif grep -q -- '--name=GooglevideoWS .*--lua-desync=z2k_ws_window:' "$Z/config"; then
        echo 'Видео YouTube — WS и обычная стратегия · googlevideo.com · TCP/443'
        for family in 4 6; do
            grep -qx "DISABLE_IPV$family=1" "$Z/config" && continue
            if [ -e "/var/run/z2k-ws.$family" ]; then
                echo "IPv$family — очередь ACK настроена, scale=1"
            else
                echo "IPv$family — очередь ACK не настроена, исходный масштаб"
            fi
        done
    elif grep -q -- '--lua-desync=z2k_preflight' "$Z/config"; then
        echo 'Видео YouTube — Preflight перед обычной стратегией · TCP/443'
    else
        echo 'Видео YouTube выключено'
    fi
fi
for svc in z2k z2k-panel z2k-scheduler z2k-telegram z2k-rt z2k-warp; do
    s=/etc/init.d/$svc
    [ -x "$s" ] || continue
    if "$s" enabled; then boot=on; else boot=off; fi
    case "$svc" in
        z2k) inst=engine ;; z2k-panel) inst=http ;; z2k-scheduler) inst=scheduler ;;
        z2k-telegram|z2k-rt) inst=tunnel ;; z2k-warp) inst=warp ;;
    esac
    if "$s" running "$inst" >/dev/null 2>&1; then state=running; else state=stopped; fi
    echo "$svc $state (autostart $boot)"
done
if ow_queue_ready; then
    q=$(sed -n 's/^QNUM=\([0-9]*\)$/\1/p' "$Z/config")
    awk -v q="$q" '$1==q {print "NFQUEUE",q,"queued",$3,"dropped",$6,"userspace dropped",$7}' \
        /proc/net/netfilter/nfnetlink_queue
else
    echo 'NFQUEUE не подключена'
fi
if nft list table inet z2k >/dev/null 2>&1; then
    # nft может вывести «queue flags bypass to 200» вместо «queue num 200 bypass».
    nft list table inet z2k | awk '/[[:space:]]queue[[:space:]]/ {n++; for(i=1;i<NF;i++) if($i=="packets") p+=$(i+1)}
        END {print "nftables inet z2k — правил очереди", n+0, "пакетов", p+0}'
else
    echo 'Нет таблицы inet z2k'
fi
for f in 4 6; do
    count=$(ip -"$f" route show default 2>/dev/null | wc -l)
    echo "IPv$f — маршрутов по умолчанию $count"
    if [ "$count" -eq 0 ] && grep -qx "DISABLE_IPV$f=0" "$Z/config"; then
        echo "IPv$f — нет маршрута по умолчанию. Проверьте WAN и выбор интерфейса."
    fi
done
if [ "$(cat /proc/sys/net/netfilter/nf_conntrack_acct 2>/dev/null)" != 1 ]; then
    echo 'Нет счётчиков conntrack. Проверьте nf_conntrack_acct.'
fi
for option in flow_offloading flow_offloading_hw; do
    if [ "$(uci -q get "firewall.@defaults[0].$option")" = 1 ]; then
        echo "$option включён. Если трафик пропускает очередь, проверьте работу без ускорения в LuCI."
    fi
done
for f in z2k-detect tg-mtproxy-client z2k-verify; do
    [ -x "$Z/bin/$f" ] || echo "Нет $f"
done
if [ -x "$WARP_BIN" ] && [ -s "$WARP_DEVICE" ]; then
    echo 'WARP — профиль настроен'
else
    echo 'WARP — профиль не настроен'
fi
awk '/^MemAvailable:/ {print "RAM свободно", $2, "KiB"}' /proc/meminfo
df -k "$Z" | awk 'NR==2 {print "Хранилище свободно", $(NF-2), "KiB"}'
echo '=== end of diag ==='
