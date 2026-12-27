#!/bin/sh
# Сбрасываем пул штатным обработчиком и удерживаем его до пересборки config.
# Инициализация procd подменена, чтобы проверка не меняла сервисы хоста.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
z=$tmp/opt/zapret2
l=$z/lib/openwrt
pool_dir=$z/lists/custom-strategies
pool=$pool_dir/rkn_tcp.txt
saved=$z/state/snapshot
snapshot=$tmp/snapshot.sh
export ZAPRET2_DIR="$z" CONFIG_FILE="$z/config" INIT_SCRIPT="$tmp/init"
export SNAPSHOT_TEST_DIR="$tmp" STRATEGY_CONFIG_LOCK="$tmp/legacy.lock"
mkdir -p "$l" "$pool_dir" "$z/state"
cp "$root/lib/utils.sh" "$root/lib/config_official.sh" "$z/lib/"
sed "s|^Z=/opt/zapret2$|Z=$z|" "$root/lib/openwrt/snapshot.sh" > "$snapshot"
printf 'p-test\n' > "$z/.z2k-installed-tag"

fail() {
    printf '[FAIL] %s\n' "$1" >&2
    for log in "$tmp"/*.log; do [ ! -f "$log" ] || cat "$log" >&2; done
    exit 1
}

wait_for_file() {
    local deadline
    deadline=$(( $(date +%s) + 8 ))
    until [ -f "$1" ]; do
        [ ! -f "${2:-}" ] || return 1
        [ "$(date +%s)" -lt "$deadline" ] || return 1
        sleep 1
    done
}

cat >> "$z/lib/utils.sh" <<'WAIT'
usleep() {
    if [ "${SNAPSHOT_TEST_CAPTURE:-0}" = 1 ]; then
        : > "$SNAPSHOT_TEST_DIR/capture-waited"
    fi
    sleep 1
}
cp() {
    if [ "${SNAPSHOT_TEST_CRASH:-0}" = 1 ]; then
        : > "$SNAPSHOT_TEST_DIR/capture-copying"
        sleep 5
    fi
    command cp "$@"
}
WAIT

sed -e "s|/opt/zapret2|$z|g" -e "s|/etc/init.d/z2k|$INIT_SCRIPT|g" \
    "$root/lib/openwrt/env.sh" > "$l/env.sh"
if ! (exec 6>"$tmp/flock-probe" && busybox flock -n 6) >/dev/null 2>&1; then
    cat >> "$l/env.sh" <<'ENV'
ow_with_service_lock() {
    "$@"
}
ENV
fi
printf '%s\n' 'ow_queue_ready() { [ -f "$SNAPSHOT_TEST_DIR/engine" ]; }' >> "$l/env.sh"
cat > "$INIT_SCRIPT" <<'INIT'
#!/bin/sh
case "$*" in
    'running engine') [ -f "$SNAPSHOT_TEST_DIR/engine" ]; exit $? ;;
esac
[ "${Z2K_OW_SERVICE_LOCKED:-0}" = 1 ] || exit 1
case "$1" in
    start) touch "$SNAPSHOT_TEST_DIR/engine" ;;
    stop) rm -f "$SNAPSHOT_TEST_DIR/engine" ;;
    *) exit 1 ;;
esac
printf '%s\n' "$1" >> "$SNAPSHOT_TEST_DIR/service.calls"
INIT
chmod +x "$INIT_SCRIPT"
printf '! grep -qx PROFILE=invalid "$CONFIG_FILE"\n' > "$l/daemon.sh"
printf 'exit 0\n' > "$l/network.sh"

reset_with_snapshot() {
    local reset_outcome="$1" reset_pid capture_pid
    rm -f "$tmp/reset-paused" "$tmp/reset-go" "$tmp/capture-waited" "$tmp/capture-done"
    printf 'PROFILE=custom\nENABLED=1\n' > "$CONFIG_FILE"
    printf 'my strategy\n' > "$pool"
    (
        # Эти две функции подменяют службу и пересборку; удаление пула,
        # блокировка и компенсация при ошибке остаются штатными.
        . "$z/lib/utils.sh"
        . "$root/webpanel/cgi/actions.sh"
        is_running() { return 1; }
        regenerate_config() {
            [ ! -e "$pool" ] || return 1
            touch "$tmp/reset-paused"
            wait_for_file "$tmp/reset-go" || return 1
            [ "$reset_outcome" = success ] || return 1
            printf 'PROFILE=builtin\nENABLED=1\n' > "$CONFIG_FILE"
        }
        strategy_pool_reset rkn_tcp
    ) > "$tmp/reset.log" 2>&1 &
    reset_pid=$!
    wait_for_file "$tmp/reset-paused" || fail 'сброс не дошёл до пересборки'

    (
        SNAPSHOT_TEST_CAPTURE=1 sh "$snapshot" snapshot || exit $?
        touch "$tmp/capture-done"
    ) > "$tmp/capture.log" 2>&1 &
    capture_pid=$!
    if ! wait_for_file "$tmp/capture-waited" "$tmp/capture-done" || [ -f "$tmp/capture-done" ]; then
        touch "$tmp/reset-go"
        wait "$reset_pid" || :
        wait "$capture_pid" || :
        fail 'снимок обошёл блокировку между удалением пула и публикацией config'
    fi
    touch "$tmp/reset-go"
    if wait "$reset_pid"; then
        [ "$reset_outcome" = success ] || fail 'сброс должен был откатиться'
    else
        [ "$reset_outcome" = failure ] || fail 'сброс должен был завершиться'
    fi
    wait "$capture_pid" || fail 'снимок не удалось записать после сброса'
    cmp -s "$CONFIG_FILE" "$saved/config" || fail 'сохранён config из другой версии пула'
    if [ "$reset_outcome" = success ]; then
        [ ! -e "$saved/lists/custom-strategies/rkn_tcp.txt" ] || fail 'в снимке остался сброшенный пул'
    else
        cmp -s "$pool" "$saved/lists/custom-strategies/rkn_tcp.txt" || fail 'в снимке потеряна восстановленная стратегия'
    fi
    [ -z "$(find "$saved" -name '.strategy.*')" ] || fail 'в снимок попали рабочие файлы сброса'
}

# Остаток записи от прерванного CGI остаётся даже после освобождения замка.
mkdir "$pool_dir/.strategy.stale"
printf 'temporary\n' > "$pool_dir/.strategy.stale/original"
printf 'legacy quic\n' > "$pool_dir/yt_quic.txt"
reset_with_snapshot success
reset_with_snapshot failure
cmp -s "$pool_dir/yt_quic.txt" "$saved/lists/custom-strategies/yt_quic.txt" || fail 'исторический файл QUIC потерян'
echo '[PASS] snapshot ждёт сброс и сохраняет согласованную пару в обоих исходах'

# Исторический снимок с рабочим каталогом из старой реализации.
mkdir "$saved/lists/custom-strategies/.strategy.legacy"
printf 'temporary\n' > "$saved/lists/custom-strategies/.strategy.legacy/original"
printf 'PROFILE=changed\nENABLED=0\nTG_PROXY_USER_DISABLED=1\n' > "$CONFIG_FILE"
printf 'extra pool\n' > "$pool_dir/quic.txt"
printf 'n\n' | sh "$snapshot" rollback > "$tmp/cancel.log" 2>&1
grep -qx PROFILE=changed "$CONFIG_FILE" || fail 'отказ пользователя изменил настройки'
printf 'y\n' | sh "$snapshot" rollback > "$tmp/rollback.log" 2>&1 || fail 'исторический снимок не применился'
grep -qx PROFILE=custom "$CONFIG_FILE" || fail 'настройки не восстановились'
grep -qx ENABLED=0 "$CONFIG_FILE" || fail 'откат изменил намерение запуска'
grep -qx TG_PROXY_USER_DISABLED=1 "$CONFIG_FILE" || fail 'откат изменил настройки Telegram'
[ ! -e "$pool_dir/quic.txt" ] || fail 'при откате остался пул из текущих настроек'
[ ! -e "$pool_dir/.strategy.legacy" ] || fail 'при откате скопирован рабочий каталог старого снимка'
[ -f "$pool_dir/.strategy.stale/original" ] || fail 'откат удалил оставленную CGI резервную копию'
[ ! -e "$tmp/service.calls" ] || fail 'откат запустил остановленную службу'

published=$z/.update-lists-changed.published
unpublished=$z/.update-lists-changed.in-flight
mkdir "$published" "$unpublished"
touch "$tmp/next-list" "$tmp/engine"
ln -s "$tmp/replaced-list" "$published/source"
ln -s "$tmp/next-list" "$unpublished/source"
printf 'PROFILE=changed\nENABLED=1\n' > "$CONFIG_FILE"
printf 'y\n' | sh "$snapshot" rollback > "$tmp/active.log" 2>&1 || fail 'откат работающей службы не прошёл'
grep -qx ENABLED=1 "$CONFIG_FILE" || fail 'откат отключил намерение запуска'
[ -f "$tmp/engine" ] || fail 'откат не запустил службу'
[ ! -e "$published" ] || fail 'откат не подтвердил загруженные списки'
[ -L "$unpublished/source" ] || fail 'откат подтвердил ещё не опубликованные списки'

printf 'PROFILE=invalid\nENABLED=0\n' > "$saved/config"
printf 'PROFILE=current\nENABLED=1\n' > "$CONFIG_FILE"
printf 'current strategy\n' > "$pool"
cp "$CONFIG_FILE" "$tmp/current-config"
touch "$tmp/engine"
mkdir "$published"
ln -s "$tmp/replaced-list" "$published/source"
if printf 'y\n' | sh "$snapshot" rollback > "$tmp/invalid.log" 2>&1; then
    fail 'откат принял невалидный config'
fi
cmp -s "$CONFIG_FILE" "$tmp/current-config" || fail 'ошибка валидации изменила config'
grep -qx 'current strategy' "$pool" || fail 'ошибка валидации изменила пул'
[ -f "$tmp/engine" ] || fail 'ошибка валидации оставила службу выключенной'
[ ! -e "$published" ] || fail 'восстановленная служба не подтвердила загруженные списки'
[ -L "$unpublished/source" ] || fail 'восстановленная служба подтвердила ещё не опубликованные списки'
sh "$snapshot" snapshot > "$tmp/retry.log" 2>&1 || fail 'ошибка валидации оставила блокировку'
echo '[PASS] rollback сохраняет ENABLED, фильтрует рабочие файлы и подтверждает только загруженные списки'

SNAPSHOT_TEST_CRASH=1 sh "$snapshot" snapshot > "$tmp/crash.log" 2>&1 &
capture_pid=$!
wait_for_file "$tmp/capture-copying" || fail 'снимок не дошёл до копирования'
kill -KILL "$capture_pid"
if wait "$capture_pid" 2>/dev/null; then fail 'снимок должен был прерваться'; fi
cmp -s "$CONFIG_FILE" "$saved/config" || fail 'прерванный снимок повредил предыдущий'
sh "$snapshot" snapshot > "$tmp/after-crash.log" 2>&1 || fail 'SIGKILL оставил блокировку'
echo '[PASS] после SIGKILL предыдущий снимок доступен и можно записать новый'
