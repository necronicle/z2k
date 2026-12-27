#!/bin/sh
# Вызывать из lifecycle.sh после установки. Настоящий curl отправляет ETag
# локальному lighttpd, geosite публикует файл, procd управляет живым nfqws2.
set -eu
z=/opt/zapret2
[ -x /tmp/nft-reject ] && [ -f /fixture/z2k.sh ] || exit 2
. "$z/lib/openwrt/env.sh"
init=/etc/init.d/z2k
pending=$z/.update-lists-restart-pending
list=$z/extra_strats/TCP/RKN/List.txt
www=$(mktemp -d)
export Z2K_GEOSITE_RELEASE_BASE=http://127.0.0.1:18233
cp "$z/extra_strats/TCP/YT/List.txt" "$www/youtube.txt"
cp "$z/extra_strats/TCP/RKN/Discord.txt" "$www/discord.txt"
cat > "$www/server.conf" <<CONF
server.document-root = "$www"
server.bind = "127.0.0.1"
server.port = 18233
server.upload-dirs = ( "/tmp" )
server.stat-cache-engine = "disable"
static-file.etags = "enable"
etag.use-inode = "enable"
etag.use-size = "enable"
CONF
lighttpd -D -f "$www/server.conf" &
server=$!
trap 'kill "$server" 2>/dev/null || :; rm -rf "$www"' EXIT
fail() { echo "list reload: $*" >&2; exit 1; }
pid() {
    "$init" running engine && ow_queue_ready || return 1
    local p
    p=$(pidof nfqws2) || return 1
    case "$p" in ''|*[!0-9]*) return 1 ;; esac
    echo "$p"
}
stopped() {
    if "$init" running engine || ow_queue_ready || pidof nfqws2 >/dev/null; then
        fail "expected stopped engine after $1"
    fi
}
# Проверяем и код HTTP через ветку обработки 304, и отчёт geosite.
# Игровые списки и адреса Cloudflare не участвуют в этих сценариях.
update() (
    set +u
    Z2K_UL_SOURCE_ONLY=1
    . "$z/z2k-update-lists.sh"
    local report
    report=$(sh "$z/z2k-geosite.sh" fetch --report 2>"$www/log") || { cat "$www/log"; exit 2; }
    case "$1" in
        200)
            [ "$report" = changed=1 ] && grep -q 'ru-blocked.txt: HTTP 200' "$www/log" &&
                grep -qxF "$2.example" "$list" || { cat "$www/log"; exit 2; }
            ;;
        304)
            [ "$report" = changed=0 ] && grep -qF 'ru-blocked.txt: unchanged (ETag match)' "$www/log" ||
                { cat "$www/log"; exit 2; }
            ;;
    esac
    [ "${3:-}" != publish-only ] || exit 0
    restart_for_updated_lists "${report#changed=}"
)
failure() {
    local rc=0
    echo "==> list HTTP 200 and failed restart ($1)"
    pid >/dev/null || fail "no engine before $1"
    printf '%s.example\n' "$1" >> "$www/ru-blocked.txt"
    mv /usr/sbin/nft /usr/sbin/nft.real
    mv /tmp/nft-reject /usr/sbin/nft
    update 200 "$1" || rc=$?
    mv /usr/sbin/nft /tmp/nft-reject
    mv /usr/sbin/nft.real /usr/sbin/nft
    [ "$rc" = 1 ] && [ -d "$pending" ] || fail "reload failure not recorded ($rc)"
    stopped "$1"
}
stable() {
    local before after
    before=$(pid) || fail "not running before 304 ($1)"
    update 304
    after=$(pid) || fail "not running after 304 ($1)"
    echo "==> $1, HTTP 304, PID $before -> $after"
    [ "$before" = "$after" ] || fail "unexpected restart after $1"
    [ ! -d "$pending" ] || fail "stale pending after $1"
}
# Вместо поставляемого многомегабайтного списка используем растущий набор
# тестовых доменов. Проверка усадки продолжает работать на всех обновлениях.
mv "$list" "$www/shipped"
echo initial.example > "$www/ru-blocked.txt"
tries=0
until curl-real -fsS --max-time 1 "$Z2K_GEOSITE_RELEASE_BASE/youtube.txt" >/dev/null 2>&1; do
    tries=$((tries+1)); [ "$tries" -lt 5 ] || fail 'local HTTP server unavailable'
    sleep 1
done
failure cli
z2k start
stable 'z2k start'
failure native
"$init" start
"$init" stop
update 304
stopped 'init start / stop / 304'
grep -qx ENABLED=0 "$z/config"
"$init" start
stable 'init start'
failure manual
"$init" restart
stable 'init restart'
# Ручной start поверх работающего procd должен загрузить новую публикацию.
before=$(pid)
echo overlap.example >> "$www/ru-blocked.txt"
update 200 overlap publish-only
"$init" start
[ "$(pid)" != "$before" ] || fail 'running start missed a published list'
stable 'start over running engine'
# При сбое прямого restart после публикации следующий 304 должен догрузить список.
echo direct.example >> "$www/ru-blocked.txt"
update 200 direct publish-only
mv /usr/sbin/nft /usr/sbin/nft.real
mv /tmp/nft-reject /usr/sbin/nft
if "$init" restart; then fail 'native restart ignored nft failure'; fi
mv /usr/sbin/nft /tmp/nft-reject
mv /usr/sbin/nft.real /usr/sbin/nft
stopped 'failed direct restart'
update 304
stable 'direct restart after publication'
# Явная остановка отменяет повтор, отключение автозапуска не останавливает процесс.
"$init" disable
failure no-autostart
update 304
stable 'retry with autostart off'
if "$init" enabled; then fail 'restart changed autostart'; fi
"$init" enable
# Новый список после успешного запуска должен дойти до движка.
before=$(pid)
echo later.example >> "$www/ru-blocked.txt"
update 200 later
[ "$(pid)" != "$before" ] || fail 'new list was acknowledged without restart'
stable 'new publication'
z2k snapshot
z2k stop
echo y | z2k rollback
grep -qx ENABLED=0 "$z/config"
update 304
stopped 'rollback while stopped'
z2k start
echo snapshot.example >> "$www/ru-blocked.txt"
update 200 snapshot publish-only
echo y | z2k rollback
stable 'rollback loads newly published lists'
# Старый init мог оставить ENABLED=0. Сбой запуска на rollback и затем
# на возврате прежнего конфига не должен потерять ещё не загруженный список.
sed -i 's/^ENABLED=1$/ENABLED=0/' "$z/config"
echo undo.example >> "$www/ru-blocked.txt"
update 200 undo publish-only
mv /usr/sbin/nft /usr/sbin/nft.real
mv /tmp/nft-reject /usr/sbin/nft
if echo y | z2k rollback >/tmp/list-rollback.log 2>&1; then fail 'rollback ignored nft failure'; fi
mv /usr/sbin/nft /tmp/nft-reject
mv /usr/sbin/nft.real /usr/sbin/nft
stopped 'failed rollback and undo'
grep -qx ENABLED=1 "$z/config"
[ -d "$pending" ] || fail 'failed rollback lost the retry'
update 304
stable 'retry after failed rollback and undo'
for mode in rollback boot; do
    z2k stop
    if [ "$mode" = rollback ]; then
        z2k snapshot
        z2k start
        printf 'y\n' | z2k rollback
    else
        "$init" boot
    fi
    grep -qx ENABLED=1 "$z/config" || fail "wrong ENABLED after $mode"
    failure "$mode"
    update 304
    stable "retry after $mode"
done
# Роутер, который загрузили до обновления init, может ещё работать с нулём.
sed -i 's/^ENABLED=1$/ENABLED=0/' "$z/config"
failure legacy
update 304
stable 'retry with stale ENABLED=0'
