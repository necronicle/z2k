#!/bin/sh
# tests/test_fastroute_retired.sh — маршрутный кэш (nf_conntrack_fastroute) больше
# не гасится, а заводская единица, снятая версиями до p-87.21, возвращается ровно
# один раз.
#
# С 18.09 по 07.11.2026 S99 ставил fastroute=0 там, где нет драйвера аппаратного
# NAT (портированная KeeneticOS на Cudy), и в панели был тумблер. Это оказалось
# заблуждением. Функции вытаскиваются из S99zapret2.new (extract_fn), каталог
# сисктлов, драйвера и состояния подменяются.
HERE=$(cd "$(dirname "$0")/.." && pwd)
INIT="${Z2K_INIT:-$HERE/files/S99zapret2.new}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/fastroute.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '[PASS] %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '[FAIL] %s (want=%s got=%s)\n' "$1" "$2" "$3"; }

extract_fn() {
    awk -v fn="$1" '
        $0 ~ "^"fn"\\(\\)([ \t]*[{(])?[ \t]*$" { inf=1 }
        inf { print }
        inf && /^[})]/ { exit }
    ' "$2"
}
FNS="$TMP/fns.sh"
{
    extract_fn _z2k_conntrack_locked "$INIT"; echo
    extract_fn _z2k_conntrack_restore "$INIT"; echo
    extract_fn _z2k_conntrack_apply "$INIT"; echo
    extract_fn z2k_fastroute_retire_once "$INIT"; echo
    extract_fn z2k_conntrack_tune_start  "$INIT"; echo
    extract_fn z2k_conntrack_tune_stop   "$INIT"; echo
} > "$FNS"
for f in z2k_fastroute_retire_once z2k_conntrack_tune_start z2k_conntrack_tune_stop; do
    grep -q "^$f()" "$FNS" && ok "extracted $f()" || no "extracted $f()" "a definition" "none"
done

mk_sysctl() {
    rm -rf "$TMP/nf" "$TMP/z2k"; mkdir -p "$TMP/nf" "$TMP/z2k/state"
    rm -f "$STATE"
    echo 0 > "$TMP/nf/nf_conntrack_tcp_be_liberal"
    echo 1 > "$TMP/nf/nf_conntrack_checksum"
    echo 1 > "$TMP/nf/nf_conntrack_fastnat"
    echo 1 > "$TMP/nf/nf_conntrack_fastnat_xfrm"
    echo "$1" > "$TMP/nf/nf_conntrack_fastroute"
}
val() { cat "$TMP/nf/$1"; }
MARK="$TMP/z2k/state/fastroute-retired.done"
STATE="$TMP/conntrack.original"
TEST_SH="${Z2K_TEST_SH:-sh}"

# run <hwnat_present 0|1> <fn> [d2kd_running 0|1]
run() {
    local hwdir="$TMP/hw_nat_absent"
    [ "$1" = "1" ] && { hwdir="$TMP/hw_nat"; mkdir -p "$hwdir"; }
    Z2K_NF_SYSCTL="$TMP/nf" Z2K_HWNAT_DIR="$hwdir" ZAPRET2_DIR="$TMP/z2k" \
        Z2K_CONNTRACK_STATE="$STATE" FNS="$FNS" TUNE_FN="$2" D2KD_RUNNING="${3:-0}" "$TEST_SH" -c '
        pidof() { [ "$1" = d2kd ] && [ "$D2KD_RUNNING" = 1 ] && echo 123; }
        . "$FNS"
        "$TUNE_FN"
    ' >"$TMP/out" 2>&1
}

# 1. Заводское значение: старт его не трогает, fastnat гасится как раньше.
mk_sysctl 1; run 0 z2k_conntrack_tune_start
[ "$(val nf_conntrack_fastroute)" = 1 ] && ok "нет hw_nat: старт больше не гасит fastroute" || no "старт" 1 "$(val nf_conntrack_fastroute)"
[ "$(val nf_conntrack_fastnat)" = 0 ]   && ok "fastnat -> 0 как раньше"                    || no "fastnat" 0 "$(val nf_conntrack_fastnat)"

# 2. Наследство прежней версии: 0 на плате без драйвера возвращается в 1.
mk_sysctl 0; run 0 z2k_conntrack_tune_start
[ "$(val nf_conntrack_fastroute)" = 1 ] && ok "fastroute=0 от прежней версии возвращён в 1" || no "возврат" 1 "$(val nf_conntrack_fastroute)"
grep -q "fastroute=1" "$TMP/out" && ok "возврат записан в журнал старта" || no "журнал" "fastroute=1" "$(cat "$TMP/out")"
[ -f "$MARK" ] && ok "маркер поставлен" || no "маркер" present absent

# 3. Только один раз: ручной 0 после возврата не перетирается.
echo 0 > "$TMP/nf/nf_conntrack_fastroute"
run 0 z2k_conntrack_tune_start
[ "$(val nf_conntrack_fastroute)" = 0 ] && ok "повторный старт не трогает ручной 0" || no "повтор" 0 "$(val nf_conntrack_fastroute)"

# 4. Драйвер аппаратного NAT есть: там мы fastroute не гасили и не возвращаем.
mk_sysctl 0; run 1 z2k_conntrack_tune_start
[ "$(val nf_conntrack_fastroute)" = 0 ] && ok "есть hw_nat: чужой 0 не тронут" || no "hw_nat" 0 "$(val nf_conntrack_fastroute)"

# 5. Стоп кэш не трогает.
mk_sysctl 1; run 0 z2k_conntrack_tune_stop
[ "$(val nf_conntrack_fastroute)" = 1 ] && ok "stop не трогает fastroute" || no "stop" 1 "$(val nf_conntrack_fastroute)"
mk_sysctl 0; run 0 z2k_conntrack_tune_stop
[ "$(val nf_conntrack_fastroute)" = 0 ] && ok "stop не пишет fastroute ни в какую сторону" || no "stop 0" 0 "$(val nf_conntrack_fastroute)"

# 6. Файла сисктла нет (старое ядро): старт не падает и ничего не создаёт.
mk_sysctl 1; rm -f "$TMP/nf/nf_conntrack_fastroute"; run 0 z2k_conntrack_tune_start
[ $? -eq 0 ] && ok "нет файла fastroute: старт возвращает 0" || no "нет файла" 0 "$?"
[ ! -e "$TMP/nf/nf_conntrack_fastroute" ] && ok "нет файла fastroute: не создан" || no "файл создан" "absent" "present"

# 7. Исходные значения нужны даже при повторном start_fw из хука NDM.
conntrack_vals() {
    local key
    for key in tcp_be_liberal checksum fastnat fastnat_xfrm; do
        val "nf_conntrack_$key" 2>/dev/null || printf 'absent\n'
    done | paste -sd ' ' -
}
mk_sysctl 1
printf '2\n' > "$TMP/nf/nf_conntrack_fastnat_xfrm"
printf '0\n' > "$TMP/nf/nf_conntrack_fastnat"
printf '0\n' > "$TMP/nf/nf_conntrack_checksum"
run 0 z2k_conntrack_tune_start
[ "$(conntrack_vals)" = '1 0 0 0' ] && ok "рабочие значения conntrack" || no "рабочие значения" '1 0 0 0' "$(conntrack_vals)"
printf '1\n' > "$TMP/nf/nf_conntrack_fastnat"
run 0 z2k_conntrack_tune_start
[ "$(conntrack_vals)" = '1 0 0 0' ] && ok "повторное применение настроек" || no "повторное применение" '1 0 0 0' "$(conntrack_vals)"
run 0 z2k_conntrack_tune_stop
[ "$(conntrack_vals)" = '0 0 0 2' ] && [ ! -e "$STATE" ] && ok "stop вернул исходный снимок" \
    || no "stop вернул исходный снимок" '0 0 0 2 без снимка' "$(conntrack_vals)"

# Параллельный start_fw из NDM и планировщика используют один снимок.
mk_sysctl 1
run 0 z2k_conntrack_tune_start & first=$!
run 0 z2k_conntrack_tune_start & second=$!
wait "$first"; first_rc=$?
wait "$second"; second_rc=$?
if [ "$first_rc/$second_rc" = 0/0 ] && run 0 z2k_conntrack_tune_stop && [ "$(conntrack_vals)" = '0 1 1 1' ]; then
    ok "параллельные старты сохранили исходные значения"
else
    no "параллельные старты и stop" '0/0: 0 1 1 1' "$first_rc/$second_rc: $(conntrack_vals)"
fi

# У следующего запуска свой снимок. Если d2kd держит fastnat выключенным,
# stop возвращает остальные параметры и отпускает fastnat этому процессу.
printf '1\n' > "$TMP/nf/nf_conntrack_fastnat"
printf '1\n' > "$TMP/nf/nf_conntrack_tcp_be_liberal"
printf '2\n' > "$TMP/nf/nf_conntrack_fastnat_xfrm"
rm -f "$TMP/nf/nf_conntrack_checksum"
run 0 z2k_conntrack_tune_start
run 0 z2k_conntrack_tune_stop 1
[ "$(conntrack_vals)" = '1 absent 0 2' ] && ok "stop при работающем d2kd и отсутствующем checksum" \
    || no "stop при работающем d2kd" '1 absent 0 2' "$(conntrack_vals)"

# Ошибка записи снимка не должна менять ни одно значение.
mk_sysctl 1
if (STATE="$TMP/no-dir/state"; run 0 z2k_conntrack_tune_start); then
    no "не удалось сохранить снимок" "код ошибки" "успех"
elif [ "$(conntrack_vals)" = '0 1 1 1' ]; then
    ok "при ошибке сохранения sysctl не изменились"
else
    no "при ошибке сохранения sysctl не изменились" '0 1 1 1' "$(conntrack_vals)"
fi

# Ошибка восстановления оставляет снимок для следующего stop или удаления.
mk_sysctl 1
run 0 z2k_conntrack_tune_start
rm "$TMP/nf/nf_conntrack_checksum"
mkdir "$TMP/nf/nf_conntrack_checksum"
if run 0 z2k_conntrack_tune_stop; then
    no "один sysctl не удалось восстановить" "код ошибки" "успех"
elif [ -f "$STATE" ]; then
    ok "сбой stop оставил снимок"
else
    no "сбой stop оставил снимок" present absent
fi
rmdir "$TMP/nf/nf_conntrack_checksum"
printf '0\n' > "$TMP/nf/nf_conntrack_checksum"
run 0 z2k_conntrack_tune_stop
[ "$(conntrack_vals)" = '0 1 1 1' ] && [ ! -e "$STATE" ] && ok "повторный stop закончил восстановление" \
    || no "повторный stop" '0 1 1 1 без снимка' "$(conntrack_vals)"

# 8. Ни тумблера, ни ключа, ни маршрута API больше нет.
for f in webpanel/cgi/actions.sh webpanel/cgi/api.sh webpanel/www/js/pages/toggles.js lib/config_official.sh files/S99zapret2.new files/z2k-diag.sh; do
    n=$(grep -c 'Z2K_FASTROUTE_OFF\|toggle_fastroute\|toggle/fastroute\|fastroute_snapshot' "$HERE/$f")
    [ "$n" = 0 ] && ok "$f: следов тумблера нет" || no "$f: следы тумблера" 0 "$n"
done

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
