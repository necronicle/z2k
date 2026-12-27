#!/bin/sh
# Барьеры для ручных действий и selfheal. Настройка проходит через настоящий
# set_flag, демон и состояния ядра заменены локальными файлами.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SB=$(mktemp -d) || exit 1
trap 'rm -rf "$SB"' EXIT
export SB
mkdir -p "$SB/z2k/lib" "$SB/bin"
cp "$ROOT/lib/utils.sh" "$SB/z2k/lib/"
sed 's/^warp_op_unlock()/original_op_unlock()/' "$ROOT/files/z2k-warp.sh" > "$SB/warp.sh"

cat > "$SB/bin/daemon" <<'STUB'
#!/bin/sh
case "$1" in
    start)
        echo start >> "$SB/events"
        touch "$SB/running"
        if [ -s "$WARP_DOMAINS" ] && [ -s "$WARP_DOMAINS_EXCL" ]; then
            printf '{"active":true,"rules":1}\n' > "$WARP_DOMAIN_STATUS"
            grep -qx example.org "$WARP_DOMAINS" && touch "$SB/domain-loaded"
        else
            printf '{"active":false,"error":"open %s: no such file or directory"}\n' "$WARP_DOMAINS" > "$WARP_DOMAIN_STATUS"
        fi
        ;;
    stop)
        echo stop >> "$SB/events"
        [ ! -e "$SB/stop-fail" ] || exit 1
        rm -f "$SB/running"
        ;;
    status) [ -e "$SB/running" ] ;;
esac
STUB
chmod +x "$SB/bin/daemon"

cat > "$SB/run" <<'HARNESS'
#!/bin/sh
export ZAPRET2_DIR="$SB/z2k" CONFIG_FILE="$SB/z2k/config" WARP_OP_DIR="$SB/tmp"
export WARP_BIN="$SB/bin/daemon" WARP_INIT="$SB/bin/daemon" WARP_DEVICE="$SB/device.json"
export WARP_DOMAINS="$SB/tmp/domains.v1" WARP_DOMAINS_EXCL="$SB/tmp/domains-excl.v1"
export WARP_STATUS="$SB/tmp/status.json" WARP_DOMAIN_STATUS="$SB/tmp/domain-status.json"
export WARP_LOG="$SB/warp.log" WARP_REG_STAMP="$SB/register.stamp"
export WARP_OP_LOCK_WAIT=5 STRATEGY_CONFIG_LOCK="$SB/config.lock"
export Z2K_WARP_SOURCE_ONLY=1
. "$SB/warp.sh"
action=$1

pause_at() {
    [ "$action" = "$1" ] && [ -e "$SB/hold-$2" ] && [ ! -e "$SB/paused-$2" ] || return 0
    touch "$SB/paused-$2"
    n=0
    while [ -e "$SB/hold-$2" ] && [ "$n" -lt 15 ]; do
        command sleep 1
        n=$((n + 1))
    done
}
warp_op_unlock() {
    original_op_unlock
    pause_at restart after-stop
}
sleep() {
    [ ! -d "${WARP_DOMAINS}.reload-lock" ] || pause_at selfheal reload
    command sleep "$@"
}
mv() {
    if [ -f "$SB/write-fail" ] && [ "${3:-}" = "$CONFIG_FILE" ]; then return 1; fi
    command mv "$@"
}
ipset() { return 0; }
warp_ipset_apply() {
    echo restore >> "$SB/events"
    [ ! -e "$SB/restore-fail" ] || return 1
    printf 'v1\nexample.org\n' > "$WARP_DOMAINS"
    printf 'v1\n' > "$WARP_DOMAINS_EXCL"
}
warp_unpin_legacy() { :; }
warp_dns_capture_up() {
    pause_at selfheal dns
    echo dns-up >> "$SB/events"
    touch "$SB/dns4" "$SB/dns6"
}
warp_dns_capture_down() {
    echo dns-down >> "$SB/events"
    rm -f "$SB/dns4" "$SB/dns6"
}
warp_pbr_up() {
    pause_at selfheal pbr
    echo pbr-up >> "$SB/events"
    touch "$SB/routing"
}
warp_pbr_down() {
    echo pbr-down >> "$SB/events"
    rm -f "$SB/routing"
}
warp_forward_ensure() { :; }
warp_policy6_clear() { :; }
warp_dns_sets_destroy() { :; }
warp_register() {
    pause_at selfheal registration
    printf '{"iface":"z2ktun0"}\n' > "$WARP_DEVICE"
}
case "$action" in
    enable) warp_enable "${2:-}" ;;
    restart) pause_at restart before-lock; warp_restart ;;
    disable) touch "$SB/disable-entered"; warp_disable ;;
    selfheal) warp_selfheal ;;
esac
HARNESS

failures=0
eq() {
    if [ "$2" = "$3" ]; then
        printf '[PASS] %s\n' "$1"
    else
        printf '[FAIL] %s, expected [%s], got [%s]\n' "$1" "$2" "$3"
        failures=$((failures + 1))
    fi
}
run() { sh "$SB/run" "$@"; }
rc_of() {
    local rc=0
    run "$@" > "$SB/output" 2>&1 || rc=$?
    printf '%s\n' "$rc"
}
has() { if [ -e "$SB/$1" ]; then echo yes; else echo no; fi; }
flag() { sed -n 's/^GAME_WARP_ENABLED=//p' "$SB/z2k/config"; }
count() { grep -cx "$1" "$SB/events"; }
await_file() {
    local i=0
    while [ ! -e "$SB/$1" ] && [ "$i" -lt 10 ]; do
        sleep 1
        i=$((i + 1))
    done
    eq "барьер $1" yes "$(has "$1")"
}
reset() {
    rm -rf "$SB/tmp" "$SB/config.lock"
    rm -f "$SB/"hold-* "$SB/"paused-* "$SB/"*-fail "$SB/running" "$SB/disable-entered" \
        "$SB/dns4" "$SB/dns6" "$SB/routing" "$SB/register.stamp" "$SB/domain-loaded"
    mkdir -p "$SB/tmp"
    printf 'GAME_WARP_ENABLED=1\n' > "$SB/z2k/config"
    printf '{"iface":"z2ktun0"}\n' > "$SB/device.json"
    printf '{"ready":true}\n' > "$SB/tmp/status.json"
    printf 'v1\nexample.org\n' > "$SB/tmp/domains.v1"
    printf 'v1\n' > "$SB/tmp/domains-excl.v1"
    : > "$SB/events"
    touch "$SB/running" "$SB/dns4" "$SB/dns6" "$SB/routing"
}
off_after_ticks() {
    local context="$1"
    eq "$context: первый тик" 0 "$(rc_of selfheal)"
    eq "$context: второй тик" 0 "$(rc_of selfheal)"
    eq "$context: флаг 0" 0 "$(flag)"
    for resource in running dns4 dns6 routing; do
        eq "$context: $resource очищен" no "$(has "$resource")"
    done
    eq "$context: замок отпущен" no "$(has tmp/op.lock)"
}

# Два реальных CGI уже приняли команды, но старое задание начинает
# работу после нового. Проверяем запуск контроллера, а не только ответ JSON.
transport_job() {
    local body="client=order&seq=$1&value=$2"
    printf '%s' "$body" | env ZAPRET2_DIR="$SB/z2k" CONFIG_FILE="$SB/z2k/config" \
        STRATEGY_CONFIG_LOCK="$SB/config.lock" WARP_TRANSPORT_ORDERS="$SB/orders" \
        WARP_SCRIPT="$SB/run" REQUEST_METHOD=POST PATH_INFO=/warp/transport \
        HTTP_HOST=192.168.1.1 HTTP_X_Z2K_PANEL=1 CONTENT_LENGTH="${#body}" \
        sh "$ROOT/webpanel/cgi/api.sh" | sed -n 's/.*"job":"\([0-9]*\)".*/\1/p'
}
job_result() {
    local id="$1" i=0
    [ -n "$id" ] || { echo missing; return; }
    while [ ! -s "/tmp/z2k-job-$id.exit" ] && [ "$i" -lt 10 ]; do
        i=$((i + 1))
        sleep 1
    done
    cat "/tmp/z2k-job-$id.exit"
    rm -f "/tmp/z2k-job-$id.log" "/tmp/z2k-job-$id.exit" "/tmp/z2k-job-$id.pid"
}
reset
touch "$SB/hold-before-lock"
older=$(transport_job 1 wg)
await_file paused-before-lock
newer=$(transport_job 2 h2)
eq 'CGI: новый транспорт применён' 0 "$(job_result "$newer")"
rm -f "$SB/hold-before-lock"
eq 'CGI: отложенное задание уступает новому' 3 "$(job_result "$older")"
eq 'CGI: движок остановлен только один раз' 1 "$(count stop)"
eq 'CGI: движок запущен только один раз' 1 "$(count start)"
eq 'CGI: в config остался MASQUE' Z2K_WARP_TRANSPORT=h2 "$(grep '^Z2K_WARP_TRANSPORT=' "$SB/z2k/config")"

# TCP16 и панель используют один STRATEGY_CONFIG_LOCK.
for holder in strategy tcp16 write; do
    reset
    case "$holder" in
        write) touch "$SB/write-fail" ;;
        *) mkdir "$SB/config.lock"; printf '%s\n' "$$" > "$SB/config.lock/pid" ;;
    esac
    eq "$holder: disable возвращает ошибку записи" 1 "$(rc_of disable)"
    [ "$holder" = write ] || eq "$holder: объяснение config busy" 1 "$(grep -c 'config busy' "$SB/output")"
    eq "$holder: флаг остался включён" 1 "$(flag)"
    eq "$holder: демон продолжает работать" yes "$(has running)"
    eq "$holder: ни stop, ни down" 0 "$(wc -l < "$SB/events" | tr -d ' ')"
    eq "$holder: повтор очистки не требуется" no "$(has tmp/disable-pending)"
done

reset
touch "$SB/stop-fail"
eq 'неудачный stop виден' 1 "$(rc_of disable)"
eq 'намерение выключить сохранено' 0 "$(flag)"
eq 'очистка ждёт повтор' yes "$(has tmp/disable-pending)"
rm -f "$SB/stop-fail"
off_after_ticks 'повтор очистки'
eq 'повтор очистки: демон ни разу не запускался' 0 "$(count start)"
eq 'очистка завершена' no "$(has tmp/disable-pending)"

reset
touch "$SB/hold-after-stop"
run restart > "$SB/restart.log" 2>&1 & pending=$!
await_file paused-after-stop
eq 'disable завершился между фазами restart' 0 "$(rc_of disable)"
rm -f "$SB/hold-after-stop"
rc=0; wait "$pending" || rc=$?
eq 'restart отменён, rc 3' 3 "$rc"
off_after_ticks 'restart/disable'
eq 'старый restart не запустил демон' 0 "$(count start)"

for stage in dns registration reload pbr; do
    reset
    case "$stage" in
        registration) rm "$SB/device.json" "$SB/running" ;;
        reload)
            mkdir -p "$SB/tmp/domains.v1.reload-lock/$$"
            touch "$SB/tmp/domains.v1.reload-pending"
            ;;
    esac
    touch "$SB/hold-$stage"
    run selfheal > "$SB/selfheal.log" 2>&1 & healer=$!
    await_file "paused-$stage"
    run disable > "$SB/disable.log" 2>&1 & disabler=$!
    await_file disable-entered
    case "$stage" in
        registration|reload)
            rc=0; wait "$disabler" || rc=$?
            eq "$stage: disable прошёл, пока selfheal ждёт" 0 "$rc"
            [ "$stage" != reload ] || rmdir "$SB/tmp/domains.v1.reload-lock/$$"
            ;;
        dns|pbr)
            # Новая версия держит замок до завершения изменения. В старой
            # фиксируем порядок, при котором disable заканчивается первым.
            if [ ! -d "$SB/tmp/op.lock" ]; then wait "$disabler"; fi
            ;;
    esac
    rm -f "$SB/hold-$stage"
    wait "$healer"
    case "$stage" in dns|pbr) wait "$disabler" ;; esac
    off_after_ticks "selfheal/$stage"
    eq "$stage: устаревший selfheal не запустил демон" 0 "$(count start)"
done

reset
rm -f "$SB/running" "$SB/tmp/domains.v1" "$SB/tmp/domains-excl.v1"
touch "$SB/restore-fail"
eq 'холодный старт: автоматическое включение замечает отказ загрузки' 1 "$(rc_of enable --if-idle)"
eq 'холодный старт: флаг остался включён' 1 "$(flag)"
eq 'холодный старт: selfheal замечает повтор отказа' 1 "$(rc_of selfheal)"
eq 'холодный старт: демон ждёт файлы доменов' 0 "$(count start)"
rm -f "$SB/restore-fail"
eq 'холодный старт: следующий тик восстанавливает WARP' 0 "$(rc_of selfheal)"
eq 'холодный старт: наблюдатель получил список при запуске' yes "$(has domain-loaded)"
eq 'холодный старт: повтор больше не нужен' no "$(has tmp/domains.v1.reload-pending)"
eq 'холодный старт: запущен один процесс' 1 "$(count start)"

reset
rm "$SB/tmp/domains.v1"
printf '{"active":false,"error":"open %s: no such file or directory"}\n' "$SB/tmp/domains.v1" > "$SB/tmp/domain-status.json"
touch "$SB/restore-fail"
eq 'S51 опередил подготовку: временная ошибка видна' 1 "$(rc_of selfheal)"
eq 'S51 опередил подготовку: туннель продолжает работать' yes "$(has running)"
eq 'S51 опередил подготовку: рабочий IP-маршрут остаётся' yes "$(has routing)"
eq 'S51 опередил подготовку: остановок при ошибке нет' 0 "$(count stop)"
rm -f "$SB/restore-fail"
eq 'S51 опередил подготовку: повтор поднял наблюдатель' 0 "$(rc_of selfheal)"
eq 'S51 опередил подготовку: наблюдатель получил список' yes "$(has domain-loaded)"
eq 'S51 опередил подготовку: ещё один тик' 0 "$(rc_of selfheal)"
eq 'S51 опередил подготовку: ровно один рестарт' 1 "$(count stop)"

[ "$failures" = 0 ]
