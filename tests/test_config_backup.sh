#!/bin/sh
# Резервная копия через SSH. Трогаем только файлы песочницы.
ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd) || exit 1
SB=$(mktemp -d) || exit 1
trap 'rm -rf "$SB"' EXIT
# Артефакты старого формата имитируют копии с обычным umask Entware.
# При создании первой новой копии проверяем и запуск с umask 000.
umask 022

ZAPRET2_DIR="$SB/installed z2k"
CONFIG_DIR="$SB/settings"
LISTS_DIR="$SB/separate lists"
INIT_SCRIPT="$SB/init"
BACKUPS="$CONFIG_DIR/backups"
CUSTOM="$LISTS_DIR/custom-strategies"
STATE_DIR="$ZAPRET2_DIR/extra_strats/cache/autocircular"
export STRATEGY_CONFIG_LOCK="$SB/strategy.lock"
export SB ZAPRET2_DIR CONFIG_DIR LISTS_DIR INIT_SCRIPT

. "$ROOT/lib/utils.sh"
. "$ROOT/lib/config.sh"
. "$ROOT/lib/menu.sh"

failed=0
check() {
    local label="$1"
    shift
    if "$@"; then
        printf '[PASS] %s\n' "$label"
    else
        printf '[FAIL] %s\n' "$label"
        [ ! -f "$SB/output" ] || cat "$SB/output"
        failed=$((failed + 1))
    fi
}

contents_are() { [ "$(cat "$1")" = "$2" ]; }

write_current() {
    mkdir -p "$CUSTOM" "$ZAPRET2_DIR/nfq2"
    printf 'GENERATION=second\n' > "$ZAPRET2_DIR/config"
    printf 'second.example\n' > "$LISTS_DIR/whitelist.txt"
    printf 'new.example\n' > "$LISTS_DIR/extra-domains.txt"
    printf 'second strategy\n' > "$CUSTOM/rkn_tcp.txt"
    printf 'new override\n' > "$CUSTOM/gv_tcp.txt"
    touch "$ZAPRET2_DIR/nfq2/nfqws2"
    chmod +x "$ZAPRET2_DIR/nfq2/nfqws2"
}

mkdir -p "$CUSTOM" "$STATE_DIR" || exit 1
printf 'GENERATION=first\n' > "$ZAPRET2_DIR/config"
printf 'first.example\n' > "$LISTS_DIR/whitelist.txt"
printf 'first strategy\n' > "$CUSTOM/rkn_tcp.txt"
printf 'previous rotation state\n' > "$STATE_DIR/state.tsv"

backup_first() {
    (umask 000; backup_config) > "$SB/output" 2>&1 && first=$(list_config_backups) &&
        [ -f "$BACKUPS/$first" ]
}
check "копия содержит конфиг и стратегии через отдельный путь списков" backup_first
[ -n "$first" ] || exit 1
command sleep 1
write_current
backup_second() {
    backup_config > "$SB/output" 2>&1 &&
        second=$(list_config_backups | sed -n '1p') &&
        [ "$first" != "$second" ] && [ -f "$BACKUPS/$second" ] &&
        [ "$(list_config_backups | sed -n '2p')" = "$first" ]
}
check "две копии доступны, свежая показана первой" backup_second

failed_creation() (
    tar() {
        if [ "$1" = -czf ]; then
            printf partial > "$2"
            return 1
        fi
        command tar "$@"
    }
    ! backup_config > "$SB/output" 2>&1 &&
        [ "$(list_config_backups | wc -l | tr -d ' ')" = 2 ] &&
        ! grep -q 'Резервная копия создана' "$SB/output"
)
check "после ошибки упаковки частичный архив недоступен" failed_creation

compare_first() {
    compare_config_backup "$first" > "$SB/output" 2>&1 &&
        grep -q '^config — Будет заменён' "$SB/output" &&
        grep -q '^lists/custom-strategies/gv_tcp.txt — Будет удалён' "$SB/output" &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=second' &&
        contents_are "$CUSTOM/gv_tcp.txt" 'new override'
}
check "сравнение показывает замены и удаление новой ручной стратегии без записи" compare_first

busy_restore() (
    mkdir "$STRATEGY_CONFIG_LOCK" || return 1
    trap 'rmdir "$STRATEGY_CONFIG_LOCK"' EXIT
    ! set_flag Z2K_AU_HOUR 22 "$ZAPRET2_DIR/config" 2>/dev/null &&
        ! restore_config "$first" > "$SB/output" 2>&1 &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=second' &&
        contents_are "$CUSTOM/gv_tcp.txt" 'new override'
)
check "активное применение стратегии блокирует восстановление до записи" busy_restore

busy_flag() (
    mkdir "$ZAPRET2_DIR/config.z2k-flaglock" || return 1
    trap 'rmdir "$ZAPRET2_DIR/config.z2k-flaglock"' EXIT
    ! restore_config "$first" > "$SB/output" 2>&1 &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=second'
)
check "параллельное переключение не теряется при восстановлении" busy_flag

choose_older_copy() (
    read_input() { local value; read -r value || return 1; eval "$1=\$value"; }
    confirm() { return 0; }
    is_zapret2_running() { return 1; }
    menu_backup_restore > "$SB/output" 2>&1 <<'INPUT'
2
2
B
INPUT
    contents_are "$ZAPRET2_DIR/config" 'GENERATION=first' &&
        contents_are "$LISTS_DIR/whitelist.txt" 'first.example' &&
        contents_are "$CUSTOM/rkn_tcp.txt" 'first strategy' &&
        contents_are "$LISTS_DIR/extra-domains.txt" 'new.example' &&
        [ ! -e "$CUSTOM/gv_tcp.txt" ]
)
# pause работает через терминал в штатном меню. Здесь ввод предсказуемый.
pause() { return 0; }
check "через меню выбирается и применяется более старая копия" choose_older_copy

write_current
legacy=config_backup_legacy.tar.gz
legacy_path="${ZAPRET2_DIR#/}/config"
mkdir -p "$SB/legacy/${legacy_path%/*}" &&
    printf 'GENERATION=legacy\n' > "$SB/legacy/$legacy_path" &&
    tar -czf "$BACKUPS/$legacy" -C "$SB/legacy" "$legacy_path" || exit 1
legacy_restore() {
    restore_config "$legacy" > "$SB/output" 2>&1 &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=legacy' &&
        contents_are "$CUSTOM/gv_tcp.txt" 'new override'
}
check "копия старого формата восстанавливается и сохраняет более новые ручные настройки" legacy_restore

write_current
reject_archive() {
    ! compare_config_backup "$1" > "$SB/output" 2>&1 &&
        ! restore_config "$1" >> "$SB/output" 2>&1 &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=second' &&
        contents_are "$LISTS_DIR/whitelist.txt" 'second.example'
}

mkdir -p "$SB/members" "$SB/outside"
printf 'GENERATION=fixture\n' > "$SB/members/config"
printf '%s\n' z2k-config-backup-v1 > "$SB/members/z2k-config-backup-v1"
printf 'foreign member\n' > "$SB/members/foreign"
tar -czf "$BACKUPS/config_backup_foreign.tar.gz" -C "$SB/members" z2k-config-backup-v1 config foreign ||
    exit 1
check "архив с файлом вне разрешённого набора отклоняется целиком" reject_archive config_backup_foreign.tar.gz

tar -czf "$BACKUPS/config_backup_duplicate.tar.gz" -C "$SB/members" z2k-config-backup-v1 config config ||
    exit 1
check "две записи для одного пути отклоняются" reject_archive config_backup_duplicate.tar.gz

rm "$SB/members/config" &&
    ln -s "$SB/outside/config" "$SB/members/config" &&
    tar -czf "$BACKUPS/config_backup_link.tar.gz" -C "$SB/members" z2k-config-backup-v1 config ||
    exit 1
check "символическая ссылка внутри копии отклоняется" reject_archive config_backup_link.tar.gz
[ ! -e "$SB/outside/config" ] || exit 1

rm "$SB/members/config" &&
    printf "GENERATION='\n" > "$SB/members/config" &&
    tar -czf "$BACKUPS/config_backup_syntax.tar.gz" -C "$SB/members" z2k-config-backup-v1 config ||
    exit 1
check "конфиг с синтаксической ошибкой отклоняется до записи" reject_archive config_backup_syntax.tar.gz

dd if="$BACKUPS/$first" of="$BACKUPS/config_backup_truncated.tar.gz" bs=1 count=50 2>/dev/null ||
    exit 1
check "обрезанный gzip не меняет действующие файлы" reject_archive config_backup_truncated.tar.gz

reject_tar_read_failure() (
    tar() {
        if [ "$1" = -xOzf ] && [ "$3" = lists/whitelist.txt ]; then
            return 1
        fi
        command tar "$@"
    }
    reject_archive "$first"
)
check "ошибка чтения разрешённого файла после просмотра архива блокирует запись" reject_tar_read_failure

ln -s "$BACKUPS/$first" "$BACKUPS/config_backup_symlink.tar.gz" || exit 1
check "ссылка на архив и путь вне каталога копий отклоняются" reject_archive config_backup_symlink.tar.gz
check "путь вместо имени копии отклоняется" reject_archive "$BACKUPS/$first"

cp "$BACKUPS/$first" "$BACKUPS/config_backup_world_writable.tar.gz" &&
    chmod 666 "$BACKUPS/config_backup_world_writable.tar.gz" || exit 1
check "копия, которую может изменить посторонний, отклоняется" reject_archive config_backup_world_writable.tar.gz

reject_live_link() (
    mv "$CUSTOM" "$SB/outside/strategies" &&
        ln -s "$SB/outside/strategies" "$CUSTOM" &&
        reject_archive "$first" &&
        contents_are "$SB/outside/strategies/rkn_tcp.txt" 'second strategy'
)
check "ссылка в действующем пути не перенаправляет восстановление" reject_live_link
rm "$CUSTOM"
mv "$SB/outside/strategies" "$CUSTOM"

rollback_after_write_failure() (
    mv() {
        case "$2:$3" in
            */next:"$LISTS_DIR/whitelist.txt") return 1 ;;
        esac
        command mv "$@"
    }
    ! restore_config "$first" > "$SB/output" 2>&1 &&
        grep -q 'Прежние настройки возвращены' "$SB/output" &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=second' &&
        contents_are "$LISTS_DIR/whitelist.txt" 'second.example' &&
        contents_are "$CUSTOM/rkn_tcp.txt" 'second strategy'
)
check "сбой второй записи откатывает уже заменённый config" rollback_after_write_failure

cat > "$INIT_SCRIPT" <<'INIT'
#!/bin/sh
case "$1" in
    status)
        [ ! -f "$SB/status-unavailable" ] || exit 7
        [ -f "$SB/alive" ]; exit "$?" ;;
    restart) ;;
    *) exit 1 ;;
esac
cat "$ZAPRET2_DIR/config" >> "$SB/restarts" || exit 1
rm -f "$SB/alive"
if grep -qx GENERATION=first "$ZAPRET2_DIR/config"; then
    case "$(cat "$SB/restart-mode")" in fail) exit 7 ;; unhealthy) exit 0 ;; esac
fi
touch "$SB/alive"
INIT
chmod +x "$INIT_SCRIPT"
is_zapret2_running() { [ -f "$SB/alive" ]; }

restart_status_unavailable() {
    local rc=0
    touch "$SB/status-unavailable"
    restore_config "$first" restart > "$SB/output" 2>&1 || rc=$?
    rm "$SB/status-unavailable"
    [ "$rc" -ne 0 ] &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=second' &&
        [ ! -e "$SB/restarts" ]
}
check "ошибка запроса состояния сервиса блокирует восстановление с перезапуском" restart_status_unavailable

rollback_after_restart_failure() {
    printf '%s\n' "$1" > "$SB/restart-mode"
    touch "$SB/alive"
    : > "$SB/restarts"
    ! restore_config "$first" restart > "$SB/output" 2>&1 &&
        grep -q 'Прежние настройки возвращены' "$SB/output" &&
        ! grep -q 'Конфигурация восстановлена' "$SB/output" &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=second' &&
        contents_are "$LISTS_DIR/whitelist.txt" 'second.example' &&
        contents_are "$CUSTOM/gv_tcp.txt" 'new override' &&
        [ "$(cat "$SB/restarts")" = "$(printf 'GENERATION=first\nGENERATION=second')" ] &&
        is_zapret2_running
}
check "ненулевой код restart откатывает копию и запускает старые настройки" rollback_after_restart_failure fail
check "нулевой код без работающего сервиса тоже приводит к откату" rollback_after_restart_failure unhealthy

restore_with_restart() {
    printf 'ok\n' > "$SB/restart-mode"
    : > "$SB/restarts"
    restore_config "$first" restart > "$SB/output" 2>&1 &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=first' &&
        contents_are "$SB/restarts" 'GENERATION=first' &&
        is_zapret2_running
}
check "рабочий перезапуск завершает восстановление" restore_with_restart

restore_missing_directories() {
    rm -rf "$CUSTOM" "$STATE_DIR"
    restore_config "$first" > "$SB/output" 2>&1 &&
        contents_are "$CUSTOM/rkn_tcp.txt" 'first strategy' &&
        contents_are "$STATE_DIR/state.tsv" 'previous rotation state' || return 1
    if [ "$(id -u)" = 0 ]; then
        ls -ldn "$STATE_DIR" "$STATE_DIR/state.tsv" |
            awk -v owner="$(id -u nobody)" '$3 == owner { found++ } END { exit (found != 2) }'
    fi
}
check "восстановление создаёт каталоги стратегий и состояния с правами движка" restore_missing_directories

restore_while_stopped() {
    rm -f "$SB/alive" "$SB/restarts"
    restore_config "$second" restart > "$SB/output" 2>&1 &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=second' &&
        [ ! -e "$SB/restarts" ]
}
check "восстановление не поднимает ранее остановленный сервис" restore_while_stopped

# Проходим тот же путь через CGI. Ни ключи, ни содержимое конфига
# не должны попасть в ответы, даже при сравнении.
panel_copy() (
    mkdir -p "$ZAPRET2_DIR/lib" && cp "$ROOT/lib/config.sh" "$ZAPRET2_DIR/lib/" || return 1
    export HTTP_HOST=192.168.1.1 HTTP_X_Z2K_PANEL=1
    request() {
        printf '%s' "$3" | REQUEST_METHOD="$1" PATH_INFO="$2" CONTENT_LENGTH="${#3}" \
            "${Z2K_TEST_SH:-sh}" "$ROOT/webpanel/cgi/api.sh" > "$SB/response" &&
            ! grep -q 'GENERATION=' "$SB/response"
    }
    request GET /backups '' && grep -qF "$first" "$SB/response" &&
        request POST /backups/create '' && grep -q '"ok":true' "$SB/response" &&
        request POST /backups/compare "name=$first" && grep -q 'Будет заменён' "$SB/response" &&
        request POST /backups/restore "name=$first" && grep -q '^Status: 400' "$SB/response" &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=second' &&
        request POST /backups/restore "name=$first&confirm=restore" && grep -q '"ok":true' "$SB/response" &&
        contents_are "$ZAPRET2_DIR/config" 'GENERATION=first'
)
check "панель создаёт, сравнивает и восстанавливает только с подтверждением" panel_copy
[ "$failed" -eq 0 ]
