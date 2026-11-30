#!/bin/sh
# tests/test_install_required_files.sh — файл из списка установки обязан
# существовать, а его отсутствие — быть отказом, а не «успехом».
#
# ЧТО СЛОМАЛОСЬ (поле p-88.16, evidence/install-fail.txt):
#
#   1. Список fake-блобов в z2k.sh содержал имена, которых в репозитории НЕТ
#      (tls_clienthello_www_onetrust_com.bin, quic_initial_dbankcloud_ru.bin):
#      404 на каждом зеркале, установка падала на середине. У raw.githubusercontent
#      нет листинга каталога, поэтому список поимённый — и он же может разойтись
#      с деревом при первой правке.
#
#   2. install.sh копировал lib/*.sh циклом `if [ -f $_src ]`, молча пропускал
#      ненайденное и печатал «Установлено: N модулей». N было меньше девяти,
#      установка шла дальше и рапортовала успех, а S99zapret2 умирал на
#      `. /opt/zapret2/lib/wan.sh` — роутер без сервиса.
#
#   3. Панель качается поимённым списком (webpanel/www/js/**). Модуль, не
#      вписанный в список, не приезжает, точка входа падает на первом import, и
#      человек видит пустую страницу. Конкретно — js/core/domain-list-editor.js,
#      который импортируют extra-domains.js и exclude.js.
#
# Здесь три вещи проверяются ОДНИМ правилом: перечень в коде, дерево на диске и
# манифест (UPDATES.json) обязаны говорить одно и то же; а там, где перечень
# расходится с диском, установка обязана упасть с внятным текстом. Там, где
# проверку можно исполнить, она исполняется — грепа мало: важно, что функция
# реально возвращает ненулевой код и называет пропавший файл.
#
# POSIX sh.

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '[PASS] %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '[FAIL] %s (want=%s got=%s)\n' "$1" "$2" "$3"; }

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
. "$HERE/lib/common.sh"

Z2K="$ROOT/z2k.sh"
INST="$ROOT/lib/install.sh"
MANIFEST="$ROOT/UPDATES.json"
FAKEDIR="$ROOT/files/fake"

for f in "$Z2K" "$INST" "$MANIFEST"; do
    [ -s "$f" ] || { printf '[FAIL] нет %s\n' "$f"; exit 1; }
done
[ -d "$FAKEDIR" ] || { printf '[FAIL] нет каталога %s\n' "$FAKEDIR"; exit 1; }

TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT INT TERM

# ---------------------------------------------------------------------------
# 1. FAKE-БЛОБЫ: перечень ↔ дерево
# ---------------------------------------------------------------------------
_blob_list() {
    awk '/^    local files="$/{f=1; next} f && /^"$/{exit} f{print}' "$Z2K" \
        | sed 's/[[:space:]]*$//' | grep -v '^$'
}
BLOBS=$(_blob_list)
_blob_n=$(printf '%s\n' "$BLOBS" | grep -c .)
if [ "$_blob_n" -lt 10 ]; then
    no "список fake-блобов найден" ">=10 имён" "$_blob_n — разбор списка сломался"
else
    ok "список fake-блобов найден ($_blob_n имён)"
fi

_missing="" _disk_n=0
for _b in $BLOBS; do
    [ -s "$FAKEDIR/$_b" ] || _missing="$_missing $_b"
done
for _f in "$FAKEDIR"/*.bin; do
    [ -e "$_f" ] || continue
    _disk_n=$((_disk_n + 1))
done
if [ -z "$_missing" ]; then
    ok "каждый блоб из списка z2k.sh есть в files/fake/ (непустой)"
else
    no "блоб из списка есть в дереве" "все $_blob_n" \
       "нет на диске:$_missing — установка будет ловить 404 на каждом зеркале"
fi
# Обратная сторона: файл, лежащий в дереве и не вписанный в список, не доедет
# до роутера. Для блоба это не «лишние 100 КБ», а no-op стратегии, которая на
# него ссылается.
_unlisted=""
for _f in "$FAKEDIR"/*.bin; do
    [ -e "$_f" ] || continue
    _base=${_f##*/}
    printf '%s\n' "$BLOBS" | grep -qx -- "$_base" || _unlisted="$_unlisted $_base"
done
if [ -z "$_unlisted" ]; then
    ok "каждый блоб в files/fake/ вписан в список загрузки ($_disk_n файлов)"
else
    no "блоб с диска вписан в список" "все $_disk_n" \
       "не вписаны:$_unlisted — стратегия на такой блоб молча no-op"
fi

# Мёртвые имена, из-за которых падало p-88.16: их не должно вернуть ни одно
# будущее «выравнивание» списка.
_dead=""
for _n in tls_clienthello_www_onetrust_com.bin quic_initial_dbankcloud_ru.bin \
          quic_initial_google_com.bin sberbank_ru.bin; do
    printf '%s\n' "$BLOBS" | grep -qx -- "$_n" && _dead="$_dead $_n"
done
if [ -z "$_dead" ]; then
    ok "в списке нет снятых блобов (onetrust, dbankcloud_ru и т.п.)"
else
    no "снятые блобы не вернулись в список" "нет мёртвых имён" "вернулись:$_dead"
fi

# Манифест — то, чем z2k_fetch сверяет содержимое и то, по чему релиз решает,
# что доставлять. Блоба нет в манифесте → он скачивается без проверки хеша, а
# значит битый файл приедет молча.
_nomanifest=""
for _b in $BLOBS; do
    grep -q "\"files/fake/${_b}\"" "$MANIFEST" || _nomanifest="$_nomanifest $_b"
done
if [ -z "$_nomanifest" ]; then
    ok "каждый блоб из списка объявлен в UPDATES.json (сверка хеша возможна)"
else
    no "блоб объявлен в манифесте" "все $_blob_n" "нет в UPDATES.json:$_nomanifest"
fi

# Отказ загрузки обязан отличать «сеть не дала» от «в списке мёртвая запись»:
# человеку это разные действия (повторить против обновить z2k).
if grep -q 'мёртвая запись в списке' "$Z2K"; then
    ok "отказ загрузки блоба объясняет мёртвую запись в списке, а не винит сеть"
else
    no "диагноз отказа блоба" "текст про мёртвую запись" "нет — 404 снова будет выглядеть сетевой ошибкой"
fi

# ---------------------------------------------------------------------------
# 2. МОДУЛИ lib/: перечень z2k.sh ↔ перечень install.sh ↔ диск
# ---------------------------------------------------------------------------
_z2k_mods=$(sed -n 's/^MODULES="\(.*\)"$/\1/p' "$Z2K" | head -1)
_inst_mods=$(sed -n 's/^Z2K_LIB_MODULES="\(.*\)"$/\1/p' "$INST" | head -1)
if [ -n "$_z2k_mods" ] && [ "$_z2k_mods" = "$_inst_mods" ]; then
    ok "список модулей в z2k.sh и lib/install.sh совпадает ($(printf '%s\n' $_z2k_mods | grep -c .) модулей)"
else
    no "списки модулей совпадают" "одинаковые перечни" \
       "z2k=[$_z2k_mods] install=[$_inst_mods] — модуль доедет в кэш и не доедет в /opt"
fi

_nofile=""
for _m in $_inst_mods; do
    [ -s "$ROOT/lib/${_m}.sh" ] || _nofile="$_nofile ${_m}.sh"
done
[ -z "$_nofile" ] && ok "каждый модуль из перечня есть в lib/ и непуст" \
    || no "модуль из перечня есть в репозитории" "все" "нет/пусты:$_nofile"

# Модуль, который сервис грузит точкой (S99zapret2) или которым z2k.sh
# пользуется при запуске, обязан быть в перечне — иначе его не будет на роутере.
_runtime=""
for _m in $(sed -n 's/^[[:space:]]*\. "\$ZAPRET_BASE\/lib\/\([a-z_]*\)\.sh".*/\1/p' \
                 "$ROOT/files/S99zapret2.new" | sort -u); do
    printf '%s\n' $_inst_mods | grep -qx -- "$_m" || _runtime="$_runtime ${_m}.sh"
done
if [ -z "$_runtime" ]; then
    ok "каждый lib/*.sh, который грузит S99zapret2, входит в обязательный перечень"
else
    no "рантайм-зависимость в перечне" "все" "нет в перечне:$_runtime — сервис не стартует"
fi

# Перечень не должен превратиться в «всё, что найдётся»: release_map.sh на
# роутер не доставляется по замыслу (см. его шапку), и его наличие в перечне
# означало бы, что установка падает на нормальной установке.
if printf '%s\n' $_inst_mods | grep -qx release_map; then
    no "release_map.sh не доставляется на роутер" "его нет в перечне" \
       "он в перечне — установка начнёт требовать файл, который по замыслу не едет"
else
    ok "release_map.sh не требуется на роутере (как и задумано)"
fi

# --- загрузчик проверяет ФАКТ на диске ---------------------------------------
if grep -q 'Не загружены (или пусты) модули lib/' "$Z2K"; then
    ok "download_modules проверяет непустоту каждого модуля после загрузки"
else
    no "проверка после загрузки" "явный отказ со списком" \
       "нет — пустой/недокачанный модуль проедет до install.sh"
fi

# --- install.sh: недоезд обязан быть отказом, а не «Установлено: N» ----------
if grep -q 'z2k_deploy_lib_modules "${WORK_DIR}/lib" "${ZAPRET2_DIR}/lib" || return 1' "$INST"; then
    ok "step_build_zapret2 прерывается (return 1 → откат дерева), если модуль не лёг"
else
    no "прерывание на недоезде модулей" "return 1" "нет — полуустановка пройдёт как успех"
fi

# Исполняемая проверка загрузчика: один модуль не скачался и один скачался
# пустым — оба обязаны быть отказом с именем файла.
mkdir -p "$TMP/dl/lib"
(
    LIB_DIR="$TMP/dl/lib"
    MODULES="utils wan"
    print_info() { :; }
    print_success() { :; }
    die() { printf 'DIE:%s\n' "$1" >&2; exit 1; }
    z2k_fetch() {
        case "$2" in
            */utils.sh) printf 'ok\n' > "$2" ;;   # доехал
            */wan.sh)   : > "$2" ;;               # доехал ПУСТЫМ
            *)          return 1 ;;
        esac
        return 0
    }
    eval "$(z2k_extract_fn "$Z2K" download_modules)"
    download_modules
) >"$TMP/dl.out" 2>&1
_dl_rc=$?
if [ "$_dl_rc" -ne 0 ] && grep -q 'wan.sh' "$TMP/dl.out" && grep -qi 'Не загружены' "$TMP/dl.out"; then
    ok "пустой модуль после загрузки — отказ с именем файла, не «все загружены»"
else
    no "пустой модуль = отказ" "rc!=0 и имя wan.sh" "rc=$_dl_rc $(tr '\n' ' ' < "$TMP/dl.out")"
fi

# --- код возврата install доезжает до того, кто его читает --------------------
# Панель и автообновление судят об установке ПО КОДУ `z2k.sh install`. Раньше
# handle_arguments звал run_full_install и не проверял результат: прерванная
# установка печатала «Install завершён» и выходила с нулём. Проверка ниже
# исполняет настоящий handle_arguments с подставным run_full_install.
(
    print_info() { :; }
    print_error() { printf 'ERR:%s\n' "$1" >&2; }
    print_header() { :; }
    check_root() { return 0; }
    sleep() { :; }
    show_main_menu() { :; }
    is_zapret2_installed() { return 1; }
    show_system_info() { :; }
    uninstall_zapret2() { :; }
    show_help() { :; }
    show_update_menu() { :; }
    run_full_install() { return 1; }
    eval "$(z2k_extract_fn "$Z2K" handle_arguments)"
    handle_arguments install
) >"$TMP/rcfail.out" 2>&1 </dev/null
_rc_fail=$?
if [ "$_rc_fail" -ne 0 ]; then
    ok "прерванная установка даёт ненулевой код и в z2k.sh install (rc=$_rc_fail)"
else
    no "код прерванной установки" "rc!=0" "0 — панель и автообновление прочтут это как успех"
fi
(
    print_info() { :; }
    print_error() { printf 'ERR:%s\n' "$1" >&2; }
    print_header() { :; }
    check_root() { return 0; }
    sleep() { :; }
    show_main_menu() { :; }
    is_zapret2_installed() { return 1; }
    show_system_info() { :; }
    uninstall_zapret2() { :; }
    show_help() { :; }
    show_update_menu() { :; }
    run_full_install() { return 0; }
    eval "$(z2k_extract_fn "$Z2K" handle_arguments)"
    handle_arguments install
) >"$TMP/rcok.out" 2>&1 </dev/null
_rc_ok=$?
[ "$_rc_ok" = 0 ] && ok "успешная установка по-прежнему даёт код 0" \
                  || no "код успешной установки" "0" "$_rc_ok — сломался успешный путь"

# Исполняемая проверка деплоя: без lib/wan.sh в источнике — rc!=0 и имя файла;
# с полным набором — все девять на месте.
mkdir -p "$TMP/src/lib" "$TMP/dst/lib"
for _m in $_inst_mods; do
    cp "$ROOT/lib/${_m}.sh" "$TMP/src/lib/${_m}.sh"
done
rm -f "$TMP/src/lib/wan.sh"
(
    print_error() { printf 'ERR:%s\n' "$1" >&2; }
    print_info() { :; }
    # Перечень берём ИЗ ФАЙЛА, а не из переменной набора: иначе песочница
    # проверяла бы саму себя, а не боевой список.
    eval "$(sed -n 's/^\(Z2K_LIB_MODULES=".*"\)$/\1/p' "$INST" | head -1)"
    eval "$(z2k_extract_fn "$INST" z2k_deploy_lib_modules)"
    z2k_deploy_lib_modules "$TMP/src/lib" "$TMP/dst/lib"
) >"$TMP/dep.out" 2>&1
_dep_rc=$?
if [ "$_dep_rc" -ne 0 ] && grep -q 'wan\.sh' "$TMP/dep.out"; then
    ok "деплой без lib/wan.sh — ненулевой код и имя пропавшего модуля"
else
    no "деплой без wan.sh = отказ" "rc!=0 и wan.sh" "rc=$_dep_rc $(tr '\n' ' ' < "$TMP/dep.out")"
fi
cp "$ROOT/lib/wan.sh" "$TMP/src/lib/wan.sh"
rm -rf "$TMP/dst/lib"; mkdir -p "$TMP/dst/lib"
(
    print_error() { printf 'ERR:%s\n' "$1" >&2; }
    print_info() { :; }
    # Перечень берём ИЗ ФАЙЛА, а не из переменной набора: иначе песочница
    # проверяла бы саму себя, а не боевой список.
    eval "$(sed -n 's/^\(Z2K_LIB_MODULES=".*"\)$/\1/p' "$INST" | head -1)"
    eval "$(z2k_extract_fn "$INST" z2k_deploy_lib_modules)"
    z2k_deploy_lib_modules "$TMP/src/lib" "$TMP/dst/lib"
) >"$TMP/dep2.out" 2>&1
_full_n=$(printf '%s\n' $_inst_mods | grep -c .)
_got_n=$(find "$TMP/dst/lib" -name '*.sh' -size +0 | wc -l | tr -d ' ')
if [ "$_got_n" = "$_full_n" ]; then
    ok "полный набор модулей раскладывается в целевой каталог ($_got_n из $_full_n)"
else
    no "полный набор раскладывается" "$_full_n непустых" "$_got_n — $(tr '\n' ' ' < "$TMP/dep2.out")"
fi

# ---------------------------------------------------------------------------
# 3. ПАНЕЛЬ: список загрузки ↔ дерево ↔ манифест
# ---------------------------------------------------------------------------
# Модуль, из-за которого падало p-88.16: его импортируют extra-domains.js и
# exclude.js, а в списке загрузки панели его не было — панель приезжала
# неполной и установщик панели честно отказывался её ставить.
_panel_mod="www/js/core/domain-list-editor.js"
grep -q "[[:space:]]${_panel_mod}[[:space:]]*\\\\*$" "$Z2K" \
    && ok "модуль панели ${_panel_mod} вписан в список загрузки z2k.sh" \
    || no "модуль панели в списке z2k.sh" "$_panel_mod" "не вписан — панель приедет мёртвой"
grep -q "\"webpanel/${_panel_mod}\"" "$MANIFEST" \
    && ok "модуль панели ${_panel_mod} доставляется патчем (install_map/манифест)" \
    || no "модуль панели в манифесте" "$_panel_mod" "нет — патч-обновление его не привезёт"

# Модули, которые его импортируют, обязаны существовать — иначе проверка выше
# охраняла бы файл, на который никто не ссылается.
_importers=""
for _p in "$ROOT"/webpanel/www/js/pages/*.js "$ROOT"/webpanel/www/js/*.js; do
    [ -f "$_p" ] || continue
    grep -q 'from "\.\./core/domain-list-editor\.js"' "$_p" && _importers="$_importers ${_p##*/}"
done
if [ -n "$_importers" ]; then
    ok "импорт domain-list-editor.js находится ($(printf '%s' "$_importers" | sed 's/^ //'))"
else
    no "импортеры domain-list-editor.js" "extra-domains.js, exclude.js" "не найдено — проверка устарела"
fi

# Каждый модуль с диска обязан быть в списке загрузки: у raw нет листинга.
_absent=""
for _m in $(cd "$ROOT/webpanel" && find www/js -name '*.js' | sort); do
    grep -q "[[:space:]]${_m}[[:space:]]*\\\\*$" "$Z2K" || _absent="$_absent $_m"
done
[ -z "$_absent" ] && ok "все модули панели с диска вписаны в список загрузки" \
    || no "все модули панели в списке" "все" "не вписаны:$_absent"

printf '\nPASSED: %d\nFAILED: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
