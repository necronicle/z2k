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
case "$1" in
    status|running) [ ! -f "$SB/stopped" ] ;;
    enabled) [ ! -f "$SB/boot-disabled" ] ;;
    restart)
        echo restart >> "$SB/restarted"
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
ow_queue_ready() { [ ! -f "$SB/queue-unbound" ]; }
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
