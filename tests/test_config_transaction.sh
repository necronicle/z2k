#!/bin/sh
# Барьеры перед публикацией и во время валидации. Второй CGI запускается
# отдельной оболочкой, иначе он унаследует локальные переменные первого.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export ZAPRET2_DIR="$tmp/z" STRATEGY_CONFIG_LOCK="$tmp/strategy.lock"
export CONFIG_FILE="$ZAPRET2_DIR/config" INIT_SCRIPT="$tmp/init"
export Z2K_DNS_STATE_DIR="$tmp" Z2K_DISCOVERY_PROC_ROOT="$tmp/proc"
mkdir -p "$ZAPRET2_DIR/lib" "$ZAPRET2_DIR/lists" "$ZAPRET2_DIR/extra_strats"
cp "$ROOT/lib/utils.sh" "$ROOT/lib/config_official.sh" "$ZAPRET2_DIR/lib/"
. "$ZAPRET2_DIR/lib/utils.sh"
. "$ZAPRET2_DIR/lib/config_official.sh"
. "$ROOT/webpanel/cgi/actions.sh"
# Не трогаем сетевые настройки даже на машине с iptables.
iptables() { return 1; }
ipset() { return 1; }
is_running() { return 1; }
printf '#!/bin/sh\necho "$1" >> "$CONFIG_FILE.calls"\n' > "$INIT_SCRIPT"
printf 'ENABLED=1\nDISABLE_IPV6=1\nZ2K_AU_HOUR=02\nZ2K_CATEGORY_RKN=1\n' > "$CONFIG_FILE"
chmod 600 "$CONFIG_FILE"
umask 022

# Активный писатель должен получать config busy, а после освобождения —
# успешно повторить запись. Без замка этот же вызов вернул бы успех и
# новое значение пропало бы при последующем mv или откате.
cat > "$tmp/writer" <<'WRITER'
. "$ZAPRET2_DIR/lib/utils.sh"
usleep() { :; }
set_flag "$1" "$2" "$CONFIG_FILE"
WRITER
writer_busy() {
    if sh "$tmp/writer" "$@" 2>"$tmp/error"; then return 1; fi
    grep -q 'config busy' "$tmp/error"
}
mv() {
    if [ "$1" = -f ] && [ "$2" = "$CONFIG_FILE.new.$$" ] && [ "$3" = "$CONFIG_FILE" ]; then
        writer_busy ENABLED 0 || return 1
        touch "$tmp/before-publish"
    fi
    command mv "$@"
}
create_official_config "$CONFIG_FILE" >"$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
[ -f "$tmp/before-publish" ]
unset -f mv
[ ! -d "$CONFIG_FILE.z2k-flaglock" ]
case "$(ls -ld "$CONFIG_FILE")" in -rw-------*) ;; *) exit 1 ;; esac
# Имитация SIGKILL владельца. Восстановление должно сработать сразу.
mkdir -p "$CONFIG_FILE.z2k-flaglock/99999999"
svc_manual stop
grep -qx 'ENABLED=0' "$CONFIG_FILE"
echo '[PASS] генератор не теряет успешный stop, сохраняет 0600 и отпускает замок'

printf 'exit 0\n' > "$ZAPRET2_DIR/z2k-config-validator.sh"
mkdir "$STRATEGY_CONFIG_LOCK"
cp "$CONFIG_FILE" "$tmp/before"
rm -f "$CONFIG_FILE.calls"
is_running() { return 0; }
if toggle_category RKN 0; then exit 1; fi
if update_nfqws2_opt_in_config "$CONFIG_FILE"; then exit 1; fi
[ ! -e "$CONFIG_FILE.calls" ]
cmp "$CONFIG_FILE" "$tmp/before"
rmdir "$STRATEGY_CONFIG_LOCK"
echo '[PASS] занятая стратегия отменяет категорию до stop и отката'

is_running() { return 1; }
cat > "$ZAPRET2_DIR/z2k-config-validator.sh" <<'VALIDATOR'
if sh "$ZAPRET2_DIR/../writer" Z2K_AU_HOUR 17 2>"$ZAPRET2_DIR/error"; then exit 0; fi
grep -q 'config busy' "$ZAPRET2_DIR/error" && touch "$ZAPRET2_DIR/checked"
exit 2
VALIDATOR
if toggle_category RKN 0; then exit 1; fi
[ -f "$ZAPRET2_DIR/checked" ]
cmp "$CONFIG_FILE" "$tmp/before"
sh "$tmp/writer" Z2K_AU_HOUR 17
grep -qx 'Z2K_AU_HOUR=17' "$CONFIG_FILE"
[ ! -d "$CONFIG_FILE.z2k-flaglock" ]
echo '[PASS] откат категории защищён до окончания валидации'

mkdir -p "$CUSTOM_STRAT_DIR"
echo old > "$CUSTOM_STRAT_DIR/rkn_tcp.txt"
[ "$(strategy_pool_reset rkn_tcp)" = false ]
[ ! -e "$CUSTOM_STRAT_DIR/rkn_tcp.txt" ]
[ ! -d "$STRATEGY_CONFIG_LOCK" ]
grep -qx 'Z2K_AU_HOUR=17' "$CONFIG_FILE"
echo '[PASS] сброс стратегии может пересобрать config под собственным замком'

update_nfqws2_opt_in_config "$CONFIG_FILE" >"$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
case "$(ls -ld "$CONFIG_FILE")" in -rw-------*) ;; *) exit 1 ;; esac
grep -qx 'Z2K_AU_HOUR=17' "$CONFIG_FILE"
grep -q '^NFQWS2_OPT=' "$CONFIG_FILE"
echo '[PASS] частичная пересборка CLI защищена тем же замком и сохраняет 0600'

# Команды SSH при занятом конфиге не должны менять службу.
. "$ROOT/lib/menu.sh"
clear_screen() { :; }
print_header() { :; }
is_zapret2_installed() { return 0; }
pause() { :; }
read_input() { action=$choice; }
mkdir "$STRATEGY_CONFIG_LOCK"
for choice in 1 2 3; do
    if menu_service_control >"$tmp/log" 2>&1; then exit 1; fi
    grep -q 'config busy' "$tmp/log"
    [ ! -e "$CONFIG_FILE.calls" ]
done
rmdir "$STRATEGY_CONFIG_LOCK"
choice=1
menu_service_control >"$tmp/log" 2>&1
grep -qx start "$CONFIG_FILE.calls"
grep -qx ENABLED=1 "$CONFIG_FILE"
echo '[PASS] меню не вызывает init при занятом конфиге, повтор сохраняет флаг'
