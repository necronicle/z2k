#!/bin/sh
# Одинаковые профили и Lua с Keenetic, без интерпретации параметров через eval.
Z=/opt/zapret2
cd "$Z" || exit 1
. "$Z/config" || exit 1
# Восстановление временного списка при загрузке со старым конфигом.
case "$NFQWS2_OPT" in
    *"--ipset=/tmp/z2k-gv-ips.txt "*)
        . "$Z/lib/config_official.sh" || exit 1
        Z2K_GVSUB_IPS=/tmp/z2k-gv-ips.txt
        z2k_gvsub_ensure_ipfile ;;
esac
if [ "${1:-run}" = run ]; then
    . "$Z/lib/strategies.sh" || exit 1
    ZAPRET_BASE="$Z" _z2k_migrate_pool_renumber_v7 || exit 1
    ZAPRET_BASE="$Z" _z2k_migrate_pool_renumber_v8 || exit 1
    # Движок после смены uid пишет наблюдаемые имена. Очередь событий
    # DNS ему доступна только на чтение, её наполняет служба от root.
    unset Z2K_META_HOSTS_FILE Z2K_META_DNS_EVENTS_DIR
    hosts=/tmp/z2k-meta-observe
    events=/tmp/z2k-meta-dns-observe
    uid=$(id -u nobody) || exit 1
    gid=$(id -g nobody) || exit 1
    if (umask 077 && mkdir "$hosts") 2>/dev/null; then chown "$uid" "$hosts"; fi
    if [ "$(ls -ldn "$hosts" 2>/dev/null | awk '{print $3 ":" $1}')" = "$uid:drwx------" ]; then
        export Z2K_META_HOSTS_FILE="$hosts/hosts"
    fi
    if (umask 077 && mkdir "$events") 2>/dev/null; then chgrp "$gid" "$events" && chmod 2750 "$events"; fi
    if [ "$(ls -ldn "$events" 2>/dev/null | awk '{print $3 ":" $4 ":" $1}')" = "0:$gid:drwxr-s---" ]; then
        export Z2K_META_DNS_EVENTS_DIR="$events"
    fi
    # Запросы теста пишет root, квитанцию обновляет только рабочий процесс.
    export Z2K_MEDIA_DIR=/tmp/z2k-media
    if (umask 022 && mkdir "$Z2K_MEDIA_DIR") 2>/dev/null; then chmod 755 "$Z2K_MEDIA_DIR"; fi
    [ ! -L "$Z2K_MEDIA_DIR" ] &&
        [ "$(ls -ldn "$Z2K_MEDIA_DIR" | awk '{print $3 ":" $1}')" = "0:drwxr-xr-x" ] || exit 1
    rm -f "$Z2K_MEDIA_DIR/request" "$Z2K_MEDIA_DIR/receipt" || exit 1
    (umask 077 && : > "$Z2K_MEDIA_DIR/receipt") && chown nobody "$Z2K_MEDIA_DIR/receipt" || exit 1
fi
set -- "${1:-run}" "--qnum=$QNUM" "--fwmark=$DESYNC_MARK" --bind-fix4 --bind-fix6 --ipcache-hostname=1
mode=$1
shift
[ "$mode" != validate ] || set -- --dry-run "$@"
for name in zapret-lib zapret-antidpi zapret-auto z2k-alert z2k-quic-silence z2k-tcp16 z2k-preflight z2k-youtube-ws z2k-quic-reject z2k-silence z2k-fooling-ext z2k-nfqws1-compat z2k-range-rand z2k-modern-core z2k-state-persist; do
    [ ! -s "$Z/lua/$name.lua" ] || set -- "$@" "--lua-init=@$Z/lua/$name.lua"
done
while IFS= read -r blob; do
    # Старый шаблон YouTube нужен только в пользовательских стратегиях.
    case "$blob" in
        --blob=tls_clienthello_www_google_com_2:*)
            case "${NFQWS2_OPT:-} " in *=tls_clienthello_www_google_com_2[![:alnum:]_]*) ;; *) continue ;; esac ;;
    esac
    set -- "$@" "$blob"
done < "$Z/etc/nfq-blobs"
[ -n "$NFQWS2_OPT" ] || exit 1
set -f
exec "$Z/nfq2/nfqws2" --user=nobody "$@" $NFQWS2_OPT
