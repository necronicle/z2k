#!/bin/sh
# Пропажа игрового списка у апстрима не должна выглядеть как поломка у нас.
#
# ЧТО БЫЛО В ПОЛЕ (диагностика 31.08.2026, r-81.6). Апстрим ru-gaming-blocklist
# перечисляет в индексе три игры, файлов под которые нет. Мягкое сообщение для
# этого случая существовало, но включалось только по признакам «все зеркала
# ответили 404» либо «авторитетный слой ответил 404». У человека слой 0 был
# выключен на прогон, прямой raw не ответил — ни одного признака не набралось,
# и каждую ночь в журнал уходило три строки «FAIL: all mirrors failed». Дальше
# они всплывали в диагностике под «errors across all logs», и человек шёл в
# поддержку с поломкой, которой нет.
#
# Правило: состав игровых списков задаёт ЧУЖОЙ живой репозиторий. Исчезновение
# игры — новость, а не отказ. Итог прогона держит сводная строка.
#
# Тест исполняемый: гоняет НАСТОЯЩИЙ update_list и настоящий update_warp_game_list.
TESTS_PASSED=0
TESTS_FAILED=0
assert_eq() {
    if [ "$2" = "$3" ]; then
        TESTS_PASSED=$((TESTS_PASSED + 1)); printf "[PASS] %s\n" "$1"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1)); printf "[FAIL] %s: expected [%s] got [%s]\n" "$1" "$2" "$3"
    fi
}

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT

Z2K_UL_SOURCE_ONLY=1
export Z2K_UL_SOURCE_ONLY
# shellcheck disable=SC1091
. "$SCRIPT_DIR/files/z2k-update-lists.sh"

ZAPRET2_DIR="$SB/opt/zapret2"
LOG_FILE="$SB/update-lists.log"
mkdir -p "$ZAPRET2_DIR/lists/warp/games"

INDEX="$SB/sources.json"
# Воспроизводим ровно ту обстановку, в которой рождался ложный FAIL:
# ни «все ответили 404», ни «авторитетный 404» — зеркало моргнуло, слой 0 выключен.
z2k_fetch() {
    Z2K_FETCH_ALL_404=0
    Z2K_FETCH_AUTH_404=0
    case "$1" in
        *sources.json) cp -f "$INDEX" "$2" ;;
        */games/Steam.txt) cp -f "$SB/steam-upstream" "$2" 2>/dev/null ;;
        https://www.cloudflare.com/ips-v4) cp -f "$SB/cf-upstream" "$2" ;;
        *) return 1 ;;
    esac
}

printf '{\n "output": {"games_dir": "games"},\n "game_map": {\n  "GearsOfWar": ["hint"],\n  "Steam": ["hint"]\n },\n "domain_game_hints": {}\n}\n' > "$INDEX"

# --- 1. Настоящий прогон обновления игровых списков ---------------------------
: > "$LOG_FILE"
update_warp_game_list >/dev/null 2>&1
assert_eq "пропавшие игры не прерывают обновление" "0" "$?"
assert_eq "исчезнувшая игра не пишется как FAIL" "0" \
    "$(grep -c 'FAIL: download warp-game' "$LOG_FILE")"
assert_eq "вместо этого — понятная строка" "2" \
    "$(grep -c 'у апстрима нет или недоступен, пропускаю' "$LOG_FILE")"

# --- 2. Обычные списки глушить НЕЛЬЗЯ ----------------------------------------
# Тот же отказ на списке РКН обязан остаться ошибкой: там пропажа означает, что
# у людей протухнет обход, и молчать об этом нельзя.
: > "$LOG_FILE"
update_list "rkn-list" "https://example.invalid/list.txt" "$SB/rkn.txt" >/dev/null 2>&1
assert_eq "отказ на списке РКН остаётся ошибкой" "1" \
    "$(grep -c 'FAIL: download rkn-list' "$LOG_FILE")"

# --- 3. Флаг не должен протекать за пределы игрового цикла -------------------
# Он объявлен local внутри update_warp_game_list; ash делает local видимым
# вызываемым функциям, но не соседним вызовам в том же прогоне.
: > "$LOG_FILE"
update_warp_game_list >/dev/null 2>&1
update_list "rkn-list" "https://example.invalid/list.txt" "$SB/rkn.txt" >/dev/null 2>&1
assert_eq "после игрового цикла ошибки снова печатаются" "1" \
    "$(grep -c 'FAIL: download rkn-list' "$LOG_FILE")"

# Прогон планировщика с управляемыми результатами geosite и службы.
for n in 1 2 3 4 5 6 7 8 9 10; do printf '1.1.%s.0/24\n' "$n"; done > "$SB/cf-upstream"
cp "$SB/cf-upstream" "$ZAPRET2_DIR/lists/cf-cidrs-v4.txt"
cat > "$ZAPRET2_DIR/z2k-geosite.sh" <<'EOF'
#!/bin/sh
[ "$1" = fetch ] && [ "$2" = --report ] || exit 1
echo "[geosite] rkn: applied, сообщение в журнале" >&2
printf 'changed=%s\n' "$GEO_CHANGED"
exit "$GEO_RC"
EOF
INIT_SCRIPT="$SB/S99zapret2"
export SB GEO_CHANGED GEO_RC
cat > "$INIT_SCRIPT" <<'EOF'
#!/bin/sh
action="$1"
shift
if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
    . "$SB/opt/zapret2/lib/openwrt/service.sh"
fi
case "$action" in
    status|running) [ ! -f "$SB/stopped" ] ;;
    enabled) [ ! -f "$SB/boot-disabled" ] ;;
    start|boot) rm -f "$SB/stopped" ;;
    stop) touch "$SB/stopped" ;;
    restart)
        if [ -n "${Z2K_RESTART_IF_RUNNING:-}" ]; then
            grep -qx ENABLED=0 "$SB/opt/zapret2/config" 2>/dev/null && exit 3
            [ "$Z2K_RESTART_IF_RUNNING" != 1 ] || [ ! -f "$SB/stopped" ] || exit 3
            mkdir "$Z2K_LISTS_RESTART_PENDING" || exit 1
        fi
        echo restart >> "$SB/restarted"
        if [ -f "$SB/publish-during-restart" ]; then
            rm "$SB/publish-during-restart"
            ZAPRET2_DIR="$SB/opt/zapret2" sh "$SB/opt/zapret2/z2k-geosite.sh" fetch --report || exit 1
        fi
        if [ -f "$SB/silent-failure" ]; then
            touch "$SB/stopped"
            exit 0
        fi
        if [ -f "$SB/fail-restart" ]; then
            touch "$SB/stopped"
            exit 1
        fi
        [ ! -f "$SB/hold-queue-on-restart" ] || touch "$SB/queue-unbound"
        rm -f "$SB/stopped"
        ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$INIT_SCRIPT"

# Оба обработчика должны видеть одни и те же файлы, а init и NFQUEUE
# остаются под управлением теста. Пути боевой установки не затрагиваем.
mkdir -p "$ZAPRET2_DIR/lib/openwrt" "$ZAPRET2_DIR/state" "$SB/bin"
ln -s "$SCRIPT_DIR/lib/utils.sh" "$ZAPRET2_DIR/lib/utils.sh"
sed -e 's|^Z=/opt/zapret2$|Z="${SB:?}/opt/zapret2"|' \
    -e 's|^S=/etc/init.d/z2k$|S="${SB:?}/S99zapret2"|' \
    "$SCRIPT_DIR/lib/openwrt/control.sh" > "$ZAPRET2_DIR/lib/openwrt/control.sh"
sed -e 's|^Z=/opt/zapret2$|Z="${SB:?}/opt/zapret2"|' \
    "$SCRIPT_DIR/lib/openwrt/service.sh" > "$ZAPRET2_DIR/lib/openwrt/service.sh"
sed -e 's|ZAPRET2_DIR=/opt/zapret2|ZAPRET2_DIR="${SB:?}/opt/zapret2"|' \
    -e 's|INIT_SCRIPT=/etc/init.d/z2k |INIT_SCRIPT="${SB:?}/S99zapret2" |' \
    -e 's|^export PATH=.*|export PATH="${SB:?}/bin:$PATH"|' \
    "$SCRIPT_DIR/lib/openwrt/env.sh" > "$ZAPRET2_DIR/lib/openwrt/env.sh"
cat >> "$ZAPRET2_DIR/lib/openwrt/env.sh" <<'EOF'
ow_queue_ready() { [ ! -f "$SB/queue-unbound" ]; }
EOF

# В CI под dash и при локальном прогоне BusyBox может быть без flock.
# Python в таком случае берёт тот же файловый замок на унаследованном FD.
if ! busybox flock --help >/dev/null 2>&1; then
    cat > "$SB/bin/busybox" <<'EOF'
#!/bin/sh
[ "$#" = 2 ] && [ "$1" = flock ] || exit 1
if command -v flock >/dev/null 2>&1; then
    exec flock "$2"
fi
exec python3 -c 'import fcntl, sys; fcntl.flock(int(sys.argv[1]), fcntl.LOCK_EX)' "$2"
EOF
    chmod +x "$SB/bin/busybox"
fi
test_platform=${Z2K_PLATFORM:-}
# shellcheck disable=SC1091
. "$ZAPRET2_DIR/lib/openwrt/env.sh"
Z2K_PLATFORM=$test_platform
ow_cli() { Z2K_PLATFORM=openwrt "${Z2K_TEST_SH:-sh}" "$ZAPRET2_DIR/lib/openwrt/control.sh" "$@"; }
ow_init() { Z2K_PLATFORM=openwrt "$INIT_SCRIPT" "$@"; }

GEO_CHANGED=0 GEO_RC=0
: > "$SB/restarted"
restarts() { grep -c '^restart$' "$SB/restarted"; }
printf '[2026-10-25 02:15:00] [geosite] rkn: applied, 50000 domains\n' > "$LOG_FILE"
main >/dev/null 2>&1
assert_eq "прогон без изменений успешен" "0" "$?"
assert_eq "старые и новые строки 'applied' в логе не вызывают рестарт при 304" "0" "$(restarts)"

GEO_CHANGED=1 GEO_RC=2
main >/dev/null 2>&1
assert_eq "частичный сбой geosite виден по коду ночного прогона" "1" "$?"
assert_eq "успешные изменения при частичном сбое загружаются" "1" "$(restarts)"

GEO_CHANGED=1 GEO_RC=0
touch "$SB/fail-restart"
main >/dev/null 2>&1
assert_eq "сбой рестарта виден по коду ночного прогона" "1" "$?"
assert_eq "первый рестарт выполнен" "2" "$(restarts)"
rm "$SB/fail-restart"
GEO_CHANGED=0
main >/dev/null 2>&1
assert_eq "повторный прогон успешно поднимает службу" "0" "$?"
assert_eq "рестарт повторяется даже при 304 и остановленной службе" "3" "$(restarts)"
main >/dev/null 2>&1
assert_eq "успешный рестарт не повторяется на следующем 304" "3" "$(restarts)"

GEO_CHANGED=1
printf 'ENABLED=0\n' > "$ZAPRET2_DIR/config"
main >/dev/null 2>&1
assert_eq "обновление списков при выключенной службе успешно" "0" "$?"
assert_eq "служба с ENABLED=0 не перезапускается" "3" "$(restarts)"
mkdir "$ZAPRET2_DIR/.update-lists-restart-pending"
touch "$SB/stopped"
Z2K_PLATFORM=openwrt restart_for_updated_lists 0 >/dev/null 2>&1
assert_eq "OpenWrt: pending не отменяет явный stop при включённом автозапуске" "3" "$(restarts)"
assert_eq "OpenWrt: явный stop снимает отложенный рестарт" no "$([ -d "$ZAPRET2_DIR/.update-lists-restart-pending" ] && echo yes || echo no)"
rm "$ZAPRET2_DIR/config"
touch "$SB/stopped" "$SB/boot-disabled"
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "служба, выключенная в OpenWrt, не перезапускается" "3" "$(restarts)"
rm "$SB/stopped" "$SB/boot-disabled"

GEO_CHANGED=0
printf '2.2.2.0/24\n' >> "$SB/cf-upstream"
main >/dev/null 2>&1
assert_eq "замена одного списка Cloudflare вызывает рестарт" "4" "$(restarts)"
assert_eq "новый список Cloudflare опубликован" "2.2.2.0/24" \
    "$(tail -n 1 "$ZAPRET2_DIR/lists/cf-cidrs-v4.txt")"

CF_LIST="$ZAPRET2_DIR/lists/cf-cidrs-v4.txt"
printf '3.3.3.0/24\n' >> "$SB/cf-upstream"
(
    mv() {
        for arg in "$@"; do [ "$arg" = "$CF_LIST" ] && return 1; done
        command mv "$@"
    }
    main
) >/dev/null 2>&1
assert_eq "сбой публикации Cloudflare виден по коду ночного прогона" "1" "$?"
assert_eq "сбой публикации Cloudflare не заменяет список" "2.2.2.0/24" "$(tail -n 1 "$CF_LIST")"
assert_eq "сбой публикации Cloudflare не вызывает рестарт" "4" "$(restarts)"

for platform in keenetic openwrt; do
    touch "$SB/silent-failure"
    ( sleep() { :; }; Z2K_PLATFORM=$platform restart_for_updated_lists 1 ) >/dev/null 2>&1
    assert_eq "$platform: успешная команда без службы считается ошибкой" 1 "$?"
    rm "$SB/silent-failure"
    Z2K_PLATFORM=$platform restart_for_updated_lists 0 >/dev/null 2>&1
    assert_eq "$platform: повтор при 304 поднимает службу" yes "$([ ! -f "$SB/stopped" ] && echo yes)"
done

# procd уже видит процесс, а NFQUEUE после рестарта ещё не привязана.
PENDING="$ZAPRET2_DIR/.update-lists-restart-pending"
cp "$CF_LIST" "$SB/cf-upstream"
GEO_CHANGED=1
touch "$SB/hold-queue-on-restart"
( sleep() { :; }; Z2K_PLATFORM=openwrt main ) >/dev/null 2>&1
assert_eq "OpenWrt: таймаут NFQUEUE виден по коду ночного прогона" 1 "$?"
assert_eq "OpenWrt: при таймауте NFQUEUE процесс уже виден procd" yes \
    "$("$INIT_SCRIPT" running engine && echo yes)"
assert_eq "OpenWrt: таймаут NFQUEUE сохраняет маркер повтора" yes "$([ -d "$PENDING" ] && echo yes)"

GEO_CHANGED=0
before_retry=$(restarts)
(
    sleep() {
        [ ! -d "$PENDING" ] || touch "$SB/waited-with-pending"
        rm -f "$SB/queue-unbound"
    }
    Z2K_PLATFORM=openwrt main
) >/dev/null 2>&1
assert_eq "OpenWrt: повтор при 304 успешен после привязки NFQUEUE" 0 "$?"
assert_eq "OpenWrt: при 304 выполнен повторный рестарт" "$((before_retry + 1))" "$(restarts)"
assert_eq "OpenWrt: маркер повтора сохранён во время ожидания NFQUEUE" yes \
    "$([ -f "$SB/waited-with-pending" ] && echo yes)"
assert_eq "OpenWrt: готовая NFQUEUE позволяет снять маркер повтора" yes "$([ ! -d "$PENDING" ] && echo yes)"
rm "$SB/hold-queue-on-restart"

printf 'ENABLED=1\n' > "$ZAPRET2_DIR/config"
GEO_CHANGED=1
touch "$SB/fail-restart"
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "OpenWrt CLI: после сбоя рестарта запланирован повтор" yes "$([ -d "$PENDING" ] && echo yes)"
if ow_cli restart >/dev/null 2>&1; then rc=0; else rc=$?; fi
assert_eq "OpenWrt CLI: ошибка ручного restart видна пользователю" 1 "$rc"
assert_eq "OpenWrt CLI: неудачный restart сохраняет повтор" yes "$([ -d "$PENDING" ] && echo yes)"
rm "$SB/fail-restart"
ow_cli start
assert_eq "OpenWrt CLI: ручной запуск после сбоя рестарта успешен" 0 "$?"
assert_eq "OpenWrt CLI: успешный запуск снимает отложенный рестарт" yes "$([ ! -d "$PENDING" ] && echo yes)"
# Оставляем маркер от неудачного рестарта при уже запущенном процессе.
# Проверка stop должна ловить регрессию даже при исправном start.
mkdir -p "$PENDING"
ow_cli stop
assert_eq "OpenWrt CLI: ручная остановка успешна" 0 "$?"
assert_eq "OpenWrt CLI: ручная остановка записывает ENABLED=0" ENABLED=0 "$(cat "$ZAPRET2_DIR/config")"
assert_eq "OpenWrt CLI: ручная остановка отменяет отложенный рестарт" yes "$([ ! -d "$PENDING" ] && echo yes)"
before_retry=$(restarts)
GEO_CHANGED=0
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "OpenWrt CLI: после ручной остановки прогон без изменений успешен" 0 "$?"
assert_eq "OpenWrt CLI: прогон без изменений не перезапускает службу после ручной остановки" "$before_retry" "$(restarts)"
assert_eq "OpenWrt CLI: служба после прогона остаётся остановленной" yes "$([ -f "$SB/stopped" ] && echo yes)"

# Панель оставляет ENABLED=0 после остановки. CLI должен согласовать
# намерение пользователя с работающим движком, чтобы новые списки загрузились.
ow_cli start
mkdir -p "$PENDING"
(
    Z2K_PLATFORM=openwrt
    . "$SCRIPT_DIR/webpanel/cgi/actions.sh"
    svc_manual stop
)
assert_eq "OpenWrt: остановка из панели успешна" 0 "$?"
assert_eq "OpenWrt: панель снимает маркер сразу" yes "$([ ! -d "$PENDING" ] && echo yes)"
assert_eq "OpenWrt: панель оставляет ENABLED=0" ENABLED=0 "$(cat "$ZAPRET2_DIR/config")"
ow_cli start
assert_eq "OpenWrt CLI: ручной запуск после остановки из панели успешен" 0 "$?"
assert_eq "OpenWrt CLI: после ручного запуска движок работает" yes "$("$INIT_SCRIPT" running engine && echo yes)"
assert_eq "OpenWrt CLI: ручной запуск обновляет состояние в конфиге" ENABLED=1 "$(cat "$ZAPRET2_DIR/config")"
before_retry=$(restarts)
GEO_CHANGED=1
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "OpenWrt CLI: обновление списков после ручного запуска успешно" 0 "$?"
assert_eq "OpenWrt CLI: новые списки применяются после ручного запуска" "$((before_retry + 1))" "$(restarts)"

# До исправления CLI уже мог оставить ENABLED=0 при работающем движке.
printf 'ENABLED=0\n' > "$ZAPRET2_DIR/config"
before_retry=$(restarts)
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "OpenWrt: новый список применён при работающем движке с устаревшим ENABLED=0" "$((before_retry + 1))" "$(restarts)"

"$INIT_SCRIPT" stop
mkdir -p "$PENDING"
before_retry=$(restarts)
ow_cli restart
assert_eq "OpenWrt CLI: явный restart после остановки успешен" 0 "$?"
assert_eq "OpenWrt CLI: явный restart запускает движок ровно один раз" "$((before_retry + 1))" "$(restarts)"
assert_eq "OpenWrt CLI: после явного restart движок работает" yes "$("$INIT_SCRIPT" running engine && echo yes)"
assert_eq "OpenWrt CLI: явный restart обновляет состояние в конфиге" ENABLED=1 "$(cat "$ZAPRET2_DIR/config")"
assert_eq "OpenWrt CLI: успешный явный restart снимает отложенный рестарт" yes "$([ ! -d "$PENDING" ] && echo yes)"

mkdir -p "$PENDING"
printf '3\n' | ow_cli menu >/dev/null
assert_eq "OpenWrt: остановка из меню отменяет повтор" yes "$([ ! -d "$PENDING" ] && [ -f "$SB/stopped" ] && echo yes)"
printf '2\n' | ow_cli menu >/dev/null
assert_eq "OpenWrt: запуск из меню восстанавливает ENABLED" ENABLED=1 "$(cat "$ZAPRET2_DIR/config")"

before_retry=$(restarts)
printf 'fresh.example\n' > "$SB/candidate"
publish_updated_list "$SB/candidate" "$ZAPRET2_DIR/lists/updated.txt"
ow_init start
assert_eq "OpenWrt init: start обновляет списки у уже запущенного процесса" "$((before_retry + 1))" "$(restarts)"
Z2K_PLATFORM=openwrt restart_for_updated_lists 0
assert_eq "OpenWrt init: после start ответ 304 не перезапускает движок ещё раз" "$((before_retry + 1))" "$(restarts)"

touch "$SB/fail-restart"
Z2K_PLATFORM=openwrt restart_for_updated_lists 1
rm "$SB/fail-restart"
ow_init start
assert_eq "OpenWrt init: ручной запуск снимает повтор после сбоя" yes "$([ ! -d "$PENDING" ] && echo yes)"
mkdir "$PENDING"
ow_init stop
assert_eq "OpenWrt init: ручная остановка снимает повтор" yes "$([ ! -d "$PENDING" ] && echo yes)"
assert_eq "OpenWrt init: ручная остановка сохраняет ENABLED=0" ENABLED=0 "$(cat "$ZAPRET2_DIR/config")"
before_retry=$(restarts)
Z2K_PLATFORM=openwrt restart_for_updated_lists 0
assert_eq "OpenWrt init: после stop ответ 304 оставляет движок выключенным" "$before_retry" "$(restarts)"
ow_init boot
assert_eq "OpenWrt: boot после ручной остановки меняет ENABLED на 1" ENABLED=1 "$(cat "$ZAPRET2_DIR/config")"
touch "$SB/fail-restart"
Z2K_PLATFORM=openwrt restart_for_updated_lists 1
rm "$SB/fail-restart"
Z2K_PLATFORM=openwrt restart_for_updated_lists 0
assert_eq "OpenWrt: после boot ответ 304 восстанавливает движок после сбоя рестарта" yes "$(ow_init running engine && echo yes)"

# The real geosite writer can publish before it emits --report. The same ETag
# and an existing .asset prevent the next run from publishing the list again.
export GEO_RKN="$ZAPRET2_DIR/extra_strats/TCP/RKN/List.txt"
export REAL_MV
REAL_MV=$(command -v mv)
sed -e 's|^TMP_DIR=.*|TMP_DIR="$SB/geosite.$$"|' \
    -e 's|/opt/etc/\.z2k-instagram-purge-2026-05-28.done|$SB/purge.done|' \
    "$SCRIPT_DIR/files/z2k-geosite.sh" > "$ZAPRET2_DIR/z2k-geosite.sh"
geo_extra="$ZAPRET2_DIR/extra_strats"
mkdir -p "$geo_extra/TCP/RKN" "$geo_extra/TCP/YT" "$geo_extra/UDP/YT" "$geo_extra/TCP/YT_GV"
printf 'previous.example\n' > "$GEO_RKN"
printf 'ru-blocked.txt\n' > "$GEO_RKN.asset"
printf 'googlevideo.com\n' > "$geo_extra/TCP/YT_GV/List.txt"
for list in TCP/YT/List.txt UDP/YT/List.txt; do
    printf 'youtube.com\naccounts.youtube.com\noauth2.googleapis.com\n' > "$geo_extra/$list"
    printf 'youtube.txt\n' > "$geo_extra/$list.asset"
done
for list in TCP/RKN/Discord.txt TCP_Discord.txt; do
    printf 'discord.com\n' > "$geo_extra/$list"
    printf 'discord.txt\n' > "$geo_extra/$list.asset"
done
cat > "$SB/bin/curl" <<'EOF'
#!/bin/sh
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift ;;
        --etag-compare) compare=$2; shift ;;
        --etag-save) save=$2; shift ;;
        https://*) url=$1 ;;
    esac
    shift
done
version=$(cat "$SB/geo-version")
if [ "${url##*/}" = ru-blocked.txt ] && [ "$(cat "$compare" 2>/dev/null)" != "$version" ]; then
    printf '%s.example\n' "$version" > "$out"
    printf '%s\n' "$version" > "$save"
    printf '200 0.01'
else
    printf '304 0.01'
fi
EOF
cat > "$SB/bin/mv" <<'EOF'
#!/bin/sh
for dest do :; done
if [ "$dest" = "$GEO_RKN" ] && [ -f "$SB/pause-before-mv" ]; then
    touch "$SB/waiting-for-mv"
    read -r release < "$SB/resume-mv"
fi
"$REAL_MV" "$@" || exit 1
if [ "$dest" = "$GEO_RKN" ] && [ -f "$SB/abort-geosite" ]; then
    rm "$SB/abort-geosite"
    kill -KILL "$PPID"
fi
EOF
chmod +x "$SB/bin/curl" "$SB/bin/mv"
cp "$CF_LIST" "$SB/cf-upstream"

interrupt_after_geosite() (
    z2k_fetch() {
        [ "$1" != https://www.cloudflare.com/ips-v4 ] || exit 143
        return 1
    }
    Z2K_PLATFORM=openwrt main
)

before_retry=$(restarts)
echo before-report > "$SB/geo-version"
touch "$SB/abort-geosite"
interrupt_after_geosite >/dev/null 2>&1
assert_eq "обрыв до отчёта: код остановленного обновлятора" 143 "$?"
assert_eq "обрыв до отчёта: настоящий geosite успел опубликовать список" before-report.example "$(cat "$GEO_RKN")"
assert_eq "обрыв до отчёта: текущий прогон не дошёл до рестарта" "$before_retry" "$(restarts)"
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "после обрыва до отчёта ответ 304 применяет список" "$((before_retry + 1))" "$(restarts)"
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "применённый список не вызывает новый рестарт при 304" "$((before_retry + 1))" "$(restarts)"

before_retry=$(restarts)
echo after-report > "$SB/geo-version"
interrupt_after_geosite >/dev/null 2>&1
assert_eq "обрыв после отчёта: опубликована новая версия" after-report.example "$(cat "$GEO_RKN")"
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "после обрыва за отчётом ответ 304 применяет список" "$((before_retry + 1))" "$(restarts)"

before_retry=$(restarts)
echo cli-stop > "$SB/geo-version"
interrupt_after_geosite >/dev/null 2>&1
ow_cli stop
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "CLI stop до обработки 304 оставляет службу остановленной" "$before_retry" "$(restarts)"
assert_eq "после 304 движок отсутствует" yes "$([ -f "$SB/stopped" ] && echo yes)"
ow_cli start

before_retry=$(restarts)
printf '3.3.3.0/24\n' >> "$SB/cf-upstream"
(
    update_warp_game_list() { exit 143; }
    Z2K_PLATFORM=openwrt main
) >/dev/null 2>&1
assert_eq "обрыв перед рестартом: список Cloudflare опубликован" 3.3.3.0/24 "$(tail -n 1 "$CF_LIST")"
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "неизменившийся список Cloudflare применяется после обрыва" "$((before_retry + 1))" "$(restarts)"

before_retry=$(restarts)
echo during-restart > "$SB/geo-version"
touch "$SB/publish-during-restart"
Z2K_PLATFORM=openwrt restart_for_updated_lists 1 >/dev/null 2>&1
assert_eq "новая версия опубликована во время старого рестарта" during-restart.example "$(cat "$GEO_RKN")"
Z2K_PLATFORM=openwrt main >/dev/null 2>&1
assert_eq "старый рестарт не снимает новую публикацию" "$((before_retry + 2))" "$(restarts)"

before_retry=$(restarts)
echo delayed-mv > "$SB/geo-version"
mkfifo "$SB/resume-mv"
touch "$SB/pause-before-mv"
(
    export ZAPRET2_DIR
    exec sh "$ZAPRET2_DIR/z2k-geosite.sh" fetch --report
) >"$SB/delayed-report" 2>&1 &
geosite_pid=$!
for n in 1 2 3 4 5; do
    [ ! -f "$SB/waiting-for-mv" ] || break
    sleep 1
done
if [ -f "$SB/waiting-for-mv" ]; then
    Z2K_PLATFORM=openwrt restart_for_updated_lists 1 >/dev/null 2>&1
    printf 'continue\n' > "$SB/resume-mv"
    wait "$geosite_pid"
    Z2K_PLATFORM=openwrt main >/dev/null 2>&1
    assert_eq "запись до mv не подтверждается предыдущим рестартом" "$((before_retry + 2))" "$(restarts)"
else
    kill "$geosite_pid" 2>/dev/null || :
    assert_eq "geosite дошёл до барьера перед mv" yes no
fi
rm -f "$SB/pause-before-mv"

# Тот же результат фильтрации не требует записи даже при изменениях сырого списка.
GAME="$ZAPRET2_DIR/lists/warp/games/Steam.txt"
cp "$SCRIPT_DIR/files/z2k-warp-list-filter.awk" "$ZAPRET2_DIR/z2k-warp-list-filter.awk"
printf '1.1.1.1\n10.0.0.1\n' > "$SB/steam-upstream"
update_warp_game_list >/dev/null 2>&1
assert_eq "валидный список WARP применяется, отсутствующая игра пропущена" "0" "$?"
ln "$GAME" "$SB/old-steam"
printf '1.1.1.1\n10.0.0.2\n' > "$SB/steam-upstream"
update_warp_game_list >/dev/null 2>&1
assert_eq "совпавший после фильтрации список остаётся тем же файлом" \
    "$(ls -i "$SB/old-steam" | awk '{print $1}')" "$(ls -i "$GAME" | awk '{print $1}')"
printf '8.8.8.8\n10.0.0.2\n' > "$SB/steam-upstream"
(
    mv() {
        for arg in "$@"; do [ "$arg" = "$GAME" ] && return 1; done
        command mv "$@"
    }
    update_warp_game_list
) >/dev/null 2>&1
assert_eq "провал публикации списка WARP даёт ненулевой код" "1" "$?"
assert_eq "провал публикации оставляет предыдущий список WARP" "1.1.1.1" "$(cat "$GAME")"
update_warp_game_list >/dev/null 2>&1
assert_eq "повтор публикует список WARP при неизменном сыром кеше" "8.8.8.8" "$(cat "$GAME")"

printf 'GAME_WARP_ENABLED=1\n' > "$ZAPRET2_DIR/config"
printf '#!/bin/sh\nexit 1\n' > "$ZAPRET2_DIR/z2k-warp.sh"
update_warp_game_list >/dev/null 2>&1
assert_eq "сбой применения ipset WARP даёт ненулевой код" "1" "$?"

printf "\nPASSED: %s\nFAILED: %s\n" "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" = 0 ]
