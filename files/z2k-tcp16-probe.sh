#!/bin/sh
# z2k-tcp16-probe.sh — выяснить, есть ли на ЭТОЙ линии блокировка по объёму
# соединения («16-20 КБ»), и записать ответ флагом.
#
# Зачем флаг. Механизм подстановки белого имени осмыслен только там, где этот
# блок есть. У кого его нет, любая наша попытка «определить блок по поведению
# потока» — чистый источник ложных срабатываний: горизонт видимости движка
# меряется в пакетах, и здоровая крупная загрузка выглядит как обрыв. Поэтому
# сперва мерим линию на КУРИРУЕМЫХ мишенях, и только потом включаем механизм.
#
# Проба: десять HEAD-запросов по одному keep-alive соединению, со второго — с
# мусорным заголовком на 4000 байт; обрыв после 12 КБ накопленного объёма и
# есть вердикт.
#
# Здесь же подбирается ИМЯ НА КАЖДУЮ СЕТЬ. Одного имени на всех не бывает:
# замер 30.08.2026 на линии владельца — hcaptcha.com бьёт двадцать AS, но НЕ
# Hetzner; Hetzner, DigitalOcean и OVH берёт 300.ya.ru; Melbicom —
# ad.adriver.ru; семь AS не берёт ничто из списка.
#
# Подбор идёт ПРЯМОЙ пробой к мишени, а не через наш обход: перебор не трогает
# трафик человека и не подставляет ему случайные имена, пока ищет.
#
# Ответ живёт в state/tcp16.flag (1 — блок есть), список сетей с блоком — в
# state/tcp16_asn.txt, карта «сеть → имя» — в state/tcp16_sni.txt. Отсутствие
# флага означает «не мерили», и механизм в этом случае выключен.
PATH=/opt/bin:/opt/sbin:/usr/bin:/bin:/usr/sbin:/sbin
export PATH

ZAPRET2_DIR="${ZAPRET2_DIR:-/opt/zapret2}"
# ГДЕ ИСКАТЬ БИНАРНИК. Штатное место установки — /opt/sbin/z2k-detect: туда
# его кладёт установщик, оттуда его обновляет шаг refresh-binaries. Прежде
# здесь стоял только путь внутри каталога обхода, и у КАЖДОГО пользователя
# проба падала первой строкой «нет /opt/zapret2/z2k-detect» — механизм не
# работал вообще (жалоба с диагностикой 31.08.2026). У меня на стенде она
# проходила лишь потому, что копия бинарника лежала там руками.
#
# Каталог обхода оставлен вторым: там бинарник может оказаться на стендах и у
# тех, кто ставил его вручную.
_tcp16_init=/opt/etc/init.d/S99zapret2
if [ -f "$ZAPRET2_DIR/.z2k-openwrt" ]; then
    . "$ZAPRET2_DIR/lib/openwrt/env.sh"
    _tcp16_init=$INIT_SCRIPT
fi
DETECT_DIRS="${DETECT_DIRS:-/opt/sbin $ZAPRET2_DIR}"
if [ -z "${DETECT:-}" ]; then
    for _d in $DETECT_DIRS; do
        if [ -x "$_d/z2k-detect" ]; then DETECT="$_d/z2k-detect"; break; fi
    done
    DETECT="${DETECT:-${DETECT_DIRS%% *}/z2k-detect}"
fi
TARGETS="${TARGETS:-$ZAPRET2_DIR/lists/tcp16_targets.txt}"
FLAG="$ZAPRET2_DIR/state/tcp16.flag"
# Список AS, где блок найден: по нему рантайм решает, кому ставить имя, а кому
# не надо. Без него имя уходит всему пулу подряд.
ASNOUT="$ZAPRET2_DIR/state/tcp16_asn.txt"
SNIOUT="$ZAPRET2_DIR/state/tcp16_sni.txt"
CAND="${CAND:-$ZAPRET2_DIR/lists/sni_wl_candidates.txt}"
LOG="${LOG:-/tmp/z2k-tcp16-probe.log}"

# ПАРАМЕТРЫ ПРОГОНА — ЗДЕСЬ, И ТОЛЬКО ЗДЕСЬ.
#
# Этот скрипт — единственный штатный вход: и планировщик ночью, и первый старт
# после установки зовут именно его, без аргументов. Ручной запуск z2k-detect с
# другими флагами ничего не доказывает — он проверяет не тот прогон, который
# получают люди.
#
# Числа — из замеров на боевом роутере 31.08.2026:
#   PARALLEL 50 — общий потолок одновременных проб. При 4 проба линии по 110
#                 мишеням шла 2 м 44 с, при 50 — 15 секунд.
#   BATCH 5     — столько имён проверяется разом внутри одной сети. По одному
#                 сеть, где не подходит ничто, стоит 188 проб подряд.
# Остальное (10 запросов по 4000 байт, порог 12 КБ, таймауты, ожидание RTT×3)
# зашито в internal/tcp16 рядом с обоснованием и замером.
PARALLEL="${PARALLEL:-50}"
BATCH="${BATCH:-5}"

# Предпосылки. Обновление кладёт файлы по одному, и планировщик способен
# подняться раньше, чем приедут списки: тогда проба обязана честно сказать
# «данных нет» и НЕ трогать флаг — иначе запишет «блока нет» на пустом месте и
# выключит механизм до следующей ночи. Диагностика пользователя 31.08.2026
# показывала ровно это: «0 из 0 кандидатов», «карта сетей: 0 записей».
# БИНАРНИКА НЕТ ВОВСЕ ИЛИ ОН СТАРЫЙ — ДОСТАТЬ САМИМ, А НЕ ЖДАТЬ РЕЛИЗА.
#
# Раньше эти два случая обрабатывались по-разному, и это стоило людям
# работающего механизма. Самолечение стояло НИЖЕ проверки `-x`, то есть
# срабатывало только когда бинарник есть, но не умеет tcp16. У кого его не было
# совсем — а таких оказалось большинство: сборки z2k-detect годами не попадали в
# карту сумм, и установка их не клала — проба выходила первой же строкой и до
# самолечения не доходила никогда. В диагностике это выглядело как «нет
# /opt/zapret2/z2k-detect» и мгновенный выход (жалобы 31.08.2026).
#
# Случай ровно один: нужного бинарника нет. Достаём его тем же штатным шагом.
# СНАЧАЛА ПОДОЖДАТЬ, ПОТОМ КАЧАТЬ.
#
# На свежей установке планировщик поднимается РАНЬШЕ, чем установщик успевает
# положить движок: замер на чистом роутере 31.08.2026 — планировщик стартовал в
# 22:21:15, проба упала в 22:21:16, бинарник лёг в 22:21:54. Тридцать восемь
# секунд. Проба честно сообщала «бинарника нет», уходила и ждала ночи, а человек
# видел выключенный механизм сразу после установки.
#
# Поэтому если бинарника нет — ждём его появления до двух минут, прежде чем
# лезть в сеть. Установка кладёт его за секунды, а лишний поход за семью
# мегабайтами при живом установщике не нужен никому.
if ! [ -x "$DETECT" ]; then
    _wait=0
    while [ "$_wait" -lt "${Z2K_TCP16_WAIT_BIN:-120}" ]; do
        sleep 5
        _wait=$((_wait + 5))
        for _d in $DETECT_DIRS; do
            [ -x "$_d/z2k-detect" ] && { DETECT="$_d/z2k-detect"; break; }
        done
        [ -x "$DETECT" ] && { echo "бинарник появился через ${_wait} с — установка его дописала"; break; }
    done
fi

if ! [ -x "$DETECT" ] || ! "$DETECT" tcp16 -h >/dev/null 2>&1; then
    if [ -x "$DETECT" ]; then
        echo "бинарник не умеет tcp16 — обновляю его"
    else
        echo "бинарника пробы нет ($DETECT) — достаю его"
    fi
    if [ -r "$ZAPRET2_DIR/lib/auto_update.sh" ]; then
        # shellcheck source=/dev/null
        . "$ZAPRET2_DIR/lib/utils.sh" >/dev/null 2>&1
        # shellcheck source=/dev/null
        . "$ZAPRET2_DIR/lib/auto_update.sh" >/dev/null 2>&1
        # Тянем бинарник САМИ, а не шагом refresh-binaries.
        #
        # Тот шаг ОБНОВЛЯЕТ, но принципиально не СТАВИТ отсутствующее, и это
        # правильно: иначе он тащил бы семимегабайтный движок WARP на роутеры,
        # где WARP никто не включал. Значит для нашего случая — «бинарника нет
        # вовсе» — он не годится по замыслу, и звать его было бесполезно
        # (проверено на роутере: шаг отработал молча и ничего не положил).
        if command -v au_fetch_manifest >/dev/null 2>&1 \
           && command -v au_download_repo_file >/dev/null 2>&1 \
           && command -v au_bin_goarch >/dev/null 2>&1; then
            au_fetch_manifest >/dev/null 2>&1 || true
            _pd_arch=$(au_bin_goarch 2>/dev/null)
            _pd_man="${Z2K_AU_TMP_DIR:-/tmp/z2k_au}/UPDATES.json"
            if [ -n "$_pd_arch" ] && [ -s "$_pd_man" ]; then
                _pd_src="z2k-detect/builds/z2k-detect-linux-$_pd_arch"
                _pd_sha=$(au_manifest_file_sha "$_pd_man" "$_pd_src" 2>/dev/null)
                _pd_tmp="/tmp/z2k-detect.$$"
                # Ставим в ПЕРВЫЙ каталог списка поиска, а не в зашитый путь:
                # иначе добыча и поиск могут разойтись, и проверить это нечем.
                _pd_dir=${DETECT_DIRS%% *}
                # БЕЗ СУММЫ НЕ СТАВИМ. au_download_repo_file сверяет байты,
                # только когда сумма передана: с пустой он берёт что дали, а
                # среди источников есть чужие зеркала. Речь про исполняемый
                # файл, который потом запускается от root, — лучше отложить
                # пробу, чем поставить непроверенное.
                if [ -z "$_pd_sha" ]; then
                    echo "в манифесте нет суммы для $_pd_src — не ставлю непроверенный бинарник" >&2
                elif au_download_repo_file "$_pd_src" "$_pd_tmp" "$_pd_sha" 2>/dev/null; then
                    mkdir -p "$_pd_dir" 2>/dev/null
                    # Кладём во временный файл рядом и переименовываем: замена
                    # работающего бинарника на месте роняет его текущий запуск.
                    if mv -f "$_pd_tmp" "$_pd_dir/z2k-detect.new" 2>/dev/null \
                       && chmod 755 "$_pd_dir/z2k-detect.new" 2>/dev/null \
                       && mv -f "$_pd_dir/z2k-detect.new" "$_pd_dir/z2k-detect" 2>/dev/null; then
                        echo "бинарник получен: $_pd_src -> $_pd_dir/z2k-detect"
                    fi
                fi
                rm -f "$_pd_tmp" "$_pd_dir/z2k-detect.new" 2>/dev/null
            fi
        fi
    fi
    # Ищем заново: шаг обновления кладёт бинарник в штатное место, а до него
    # переменная могла указывать на другой каталог из списка поиска.
    DETECT=""
    for _d in $DETECT_DIRS; do
        if [ -x "$_d/z2k-detect" ]; then DETECT="$_d/z2k-detect"; break; fi
    done
    DETECT="${DETECT:-${DETECT_DIRS%% *}/z2k-detect}"
    if ! [ -x "$DETECT" ] || ! "$DETECT" tcp16 -h >/dev/null 2>&1; then
        echo "достать бинарник не удалось — проба отложена" >&2
        exit 2
    fi
    echo "бинарник готов: $DETECT"
fi
# КОНЕЦ БЛОКА ДОБЫЧИ БИНАРНИКА — граница объявлена явно, а не угадывается.
# Проверка в tests/test_probe_gets_missing_binary.sh вырезала этот блок «до
# первого fi в начале строки», и когда выше добавился цикл ожидания со своим
# fi, вырезка стала обрываться раньше самой добычи: код был цел, а набор
# краснел на пустом месте.

[ -s "$TARGETS" ] || { echo "нет списка мишеней: $TARGETS — отложено" >&2; exit 2; }
[ -s "$CAND" ] || { echo "нет списка имён: $CAND — отложено" >&2; exit 2; }
mkdir -p "$(dirname "$FLAG")" 2>/dev/null

# ОДИН ПРОГОН ЗА РАЗ.
#
# Планировщик (после установки, ночью в 03:30) и кнопка панели не знают друг о
# друге, а у двух одновременных прогонов общие временные файлы, журнал и
# пересборка конфига с перезапуском службы (ревью 25.10.2026). Замок — каталог
# с номером процесса: mkdir атомарен и есть в BusyBox. Владелец умер (SIGKILL,
# перезагрузка без чистки tmpfs не бывает) — замок снимается.
LOCKDIR="${Z2K_TCP16_LOCK:-/tmp/z2k-tcp16-probe.lock}"
# Пока один процесс между mkdir и записью pid, другой не должен
# принять его за погибшего. Этот короткий замок защищает только регистрацию.
_t16_register() {
    local owner
    if [ -d "$LOCKDIR" ]; then
        owner=$(cat "$LOCKDIR/pid" 2>/dev/null)
        if _z2k_lock_owner_alive "$owner"; then
            echo "проба уже идёт (процесс $owner) — второй прогон не запускаю" >&2
            return 1
        fi
        rm -rf "$LOCKDIR" || return 1
    fi
    mkdir "$LOCKDIR" && printf '%s\n' "$$" > "$LOCKDIR/pid"
}

_t16_claim() (
    if [ -r "$ZAPRET2_DIR/lib/utils.sh" ]; then
        . "$ZAPRET2_DIR/lib/utils.sh" >/dev/null 2>&1
    fi
    if command -v z2k_with_config_lock >/dev/null 2>&1; then
        z2k_with_config_lock "$LOCKDIR" _t16_register
    else
        # При частичном обновлении не удаляем чужой каталог без проверки.
        mkdir "$LOCKDIR" 2>/dev/null && echo "$$" > "$LOCKDIR/pid"
    fi
)
_t16_claim || { echo "замок пробы занят — отложено" >&2; exit 2; }

_t16_config_cleanup() {
    if [ -n "${_t16_config_child:-}" ]; then
        kill "$_t16_config_child" 2>/dev/null || :
        _t16_config_child=
    fi
    if [ -n "${_t16_config_candidate:-}" ]; then
        rm -f "$_t16_config_candidate" "$_t16_config_candidate.new.$$" "$_t16_config_candidate.toggles.$$"
        _t16_config_candidate=
    fi
    if command -v z2k_config_lock_release >/dev/null 2>&1; then z2k_config_lock_release; fi
}

# Оборванный прогон обязан оборвать и замер. Раньше родительский скрипт
# умирал от SIGTERM, а z2k-detect доживал сиротой и дописывал карту во
# временный файл, которую уже некому было подставить (25.10.2026). Теперь
# номер текущего замера лежит в замке, и обработчик сигнала гасит его: сам
# z2k-detect на SIGTERM выходит, ничего не записав.
_t16_cleanup() {
    _cp=$(cat "$LOCKDIR/child" 2>/dev/null)
    # Замер запущен первым звеном конвейера, а потому wait родителя
    # его не дождётся. После TERM не открываем замок следующей пробе,
    # пока прежняя завершает запись. Ограничиваем ожидание на случай
    # зависшего процесса, повторный сигнал по старому PID не отправляем.
    if [ -n "$_cp" ] && kill "$_cp" 2>/dev/null; then
        _left=4
        while [ "$_left" -gt 0 ] && kill -0 "$_cp" 2>/dev/null; do
            sleep 1
            _left=$((_left - 1))
        done
    fi
    [ -z "${_rcf:-}" ] || rm -f "$_rcf"
    rm -f "$SNIOUT.new" "$_cand_all" "$_cand_quick" "$_cand_tail" "$_miss" 2>/dev/null
    _t16_config_cleanup
    rm -rf "$LOCKDIR" 2>/dev/null
}
trap _t16_cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP

# Media requires flock. Older installations without it only run TCP16.
if command -v flock >/dev/null 2>&1; then
    exec 7>>"$ZAPRET2_DIR/.z2k-measure.lock"
    if ! flock -n 7; then
        echo "В очереди · ждём завершения тестирования стратегий"
        touch "$LOCKDIR/waiting-media"
        until flock -n 7; do sleep 1; done
        rm -f "$LOCKDIR/waiting-media"
    fi
fi

# Отметка «прогон начат». Вместе с отметкой «прогон завершён» ($FLAG.ts) она
# говорит планировщику, что прошлый прогон оборвался и его пора повторить:
# раньше повтор шёл, только пока не было флага, а флаг ставится в середине
# прогона — оборванный после этого прогон ждал ночи (25.10.2026).
date +%s > "$FLAG.started" 2>/dev/null

# GODEBUG=asyncpreemptoff=1 — обязательно, а не на всякий случай.
#
# На MIPS вытеснение горутин по SIGURG роняет Go-бинарники: демон z2k-detect
# запускается с этим флагом с самого начала, а проба его не ставила — на
# роутерах mips она падала бы там, где демон живёт. Пользователь с mips как раз
# и прислал диагностику, где механизм молчит.
DETECT_ENV="GODEBUG=asyncpreemptoff=1"

# Вывод пробы идёт и в журнал, и на экран: кнопка в панели показывает живой
# лог задачи, а раньше три минуты висела пустая рамка — всё уходило только в
# $LOG, и человеку казалось, что ничего не делается (Марк, 11.09.2026). Код
# возврата через файл: в конвейере с tee $? — это код tee. Нет файла кода —
# замер не дошёл до конца, это «не мерили» (255), а не «блок есть».
_rcf="$LOG.rc.$$"
run_logged() {   # run_logged <как писать в LOG: > или >> > <команда...>
    local _mode="$1"; shift
    rm -f "$_rcf"
    # Конвейер — в фоне, а мы ждём его встроенным wait: обработчик сигнала
    # оболочка выполняет только ПОСЛЕ завершения команды переднего плана, а
    # wait прерывается сигналом сразу. Иначе SIGTERM доходил бы до обработчика
    # лишь тогда, когда замер уже кончился сам.
    if [ "$_mode" = ">>" ]; then
        { "$@" 2>&1 & echo "$!" > "$LOCKDIR/child"; wait "$!"; echo "$?" > "$_rcf"; } | tee -a "$LOG" &
    else
        { "$@" 2>&1 & echo "$!" > "$LOCKDIR/child"; wait "$!"; echo "$?" > "$_rcf"; } | tee "$LOG" &
    fi
    wait "$!"
    rm -f "$LOCKDIR/child"
    local _r; _r=$(cat "$_rcf" 2>/dev/null || echo 255); rm -f "$_rcf"
    return "$_r"
}

_t16_count() { awk '!/^#/ && NF { n++ } END { print n + 0 }' "$1" 2>/dev/null || echo 0; }

# Версия карт для рантайма: z2k-tcp16.lua перечитывает списки сетей и имён,
# когда меняется этот файл, — без перезапуска службы. Раньше рантайм читал их
# один раз на весь процесс, и ночное обновление имени не действовало до
# случайного перезапуска (ревью 25.10.2026).
VERFILE="$ZAPRET2_DIR/state/tcp16.ver"
bump_ver() { date +%s > "$VERFILE.tmp" 2>/dev/null && mv -f "$VERFILE.tmp" "$VERFILE"; }

# ПРИВЕСТИ КОНФИГ В СООТВЕТСТВИЕ С ИЗМЕРЕННЫМ.
#
# Механизм попадает в конфиг только при флаге 1, а флаг появляется ЗДЕСЬ —
# уже после того, как обновление пересобрало конфиг. Без этого шага человек
# получал новую версию с выключенным механизмом и ждал бы следующей
# пересборки неизвестно сколько: r-81.1 у тех, кому он установился, именно так
# и молчал.
#
# Конфиг собираем во ВРЕМЕННЫЙ файл тем же генератором и сравниваем с
# работающим по наличию механизма. Прежняя проверка «флаг 1, а механизма в
# конфиге нет» не знала остальных условий генератора (выключатель
# Z2K_SNI_STALL, выключенная категория РКН, пул без circular): там она
# пересобирала конфиг и перезапускала службу на каждом прогоне навсегда. Теперь
# решает сам генератор: не включил — значит так и надо, перезапуска нет.
# Проверка валидатором идёт ДО подмены: негодный конфиг не становится боевым
# (прежде генератор подменял файл, а проверка шла после).
reconcile_config() {
    local CONFIG_FILE="${CONFIG:-$ZAPRET2_DIR/config}" rc=0 published=0 owner
    if ! [ -r "$ZAPRET2_DIR/lib/utils.sh" ] || ! [ -r "$ZAPRET2_DIR/lib/config_official.sh" ]; then
        echo "генератор конфига недоступен — пересборку пропустил" >&2
        return 0
    fi
    # shellcheck source=/dev/null
    . "$ZAPRET2_DIR/lib/utils.sh" >/dev/null 2>&1
    # shellcheck source=/dev/null
    . "$ZAPRET2_DIR/lib/config_official.sh" >/dev/null 2>&1
    [ -s "$CONFIG_FILE" ] || { echo "нет конфига $CONFIG_FILE — пересборку пропустил" >&2; return 0; }
    z2k_config_lock_acquire "$CONFIG_FILE" || return 1
    owner=${_z2k_config_lock_owner##*/}
    _t16_rebuild_config || rc=$?
    _t16_config_cleanup
    # Сначала публикуем и отпускаем config. Затем проверяем, осталась ли
    # служба запущена, уже в одной транзакции с самим перезапуском.
    if [ "$published" = 1 ] && (
        exec 7>&-
        if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
            ow_with_service_lock _t16_restart_if_running "$owner"
        else
            _t16_restart_if_running "$owner"
        fi
    ) >/dev/null 2>&1; then
        echo "сервис перезапущен"
    fi
    return "$rc"
}

_t16_validate_config() {
    local rc=0
    sh "$ZAPRET2_DIR/z2k-config-validator.sh" "$1" 7>&- >/dev/null 2>&1 &
    _t16_config_child=$!
    wait "$_t16_config_child" || rc=$?
    _t16_config_child=
    return "$rc"
}

_t16_rebuild_config() {
    local candidate have=0 new=0 rc=0
    _t16_config_candidate=$(mktemp "$CONFIG_FILE.tcp16.XXXXXX") || return 1
    candidate="$_t16_config_candidate"
    # Соседний файл сохраняет контекст миграции: state, tag и старый lib.
    if ! cp -p "$CONFIG_FILE" "$candidate" || ! (
        exec 7>&-
        create_official_config "$candidate"
    ) >/dev/null 2>&1; then
        echo "генератор конфига не отработал — работающий не трогаю" >&2
        return 1
    fi
    # Старый селектор и новый отправитель считаются разными механизмами.
    grep -q -- "--lua-desync=z2k_sni_pick" "$CONFIG_FILE" && have=1
    grep -q -- "--lua-desync=z2k_sni_fake" "$CONFIG_FILE" && have=2
    grep -q -- "--lua-desync=z2k_sni_fake" "$candidate" && new=2
    if [ "$have" = "$new" ]; then
        echo "механизм в конфиге: $have — пересборка не нужна"
        return 0
    fi
    if [ -r "$ZAPRET2_DIR/z2k-config-validator.sh" ]; then
        _t16_validate_config "$candidate" || rc=$?
        if [ "$rc" -ge 2 ]; then
            echo "новый конфиг не прошёл проверку — работающий не трогаю" >&2
            return 3
        fi
    fi
    mv -f "$candidate" "$CONFIG_FILE" || return 1
    published=1
    echo "механизм в конфиге: было $have, стало $new — конфиг пересобран"
}

_t16_restart_if_running() {
    _z2k_lock_owner_alive "$1" || return 1
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
        "$INIT_SCRIPT" running engine && ow_service_apply restart
    elif [ -x "$_tcp16_init" ]; then
        Z2K_RESTART_IF_RUNNING=1 "$_tcp16_init" restart
    else
        return 1
    fi
}

echo "проба линии: $(_t16_count "$TARGETS") мишеней в $PARALLEL потоков, качаю с каждой по 20 КБ"
run_logged ">" env $DETECT_ENV "$DETECT" tcp16 -targets "$TARGETS" -parallel "$PARALLEL" -asn-out "$ASNOUT"
rc=$?

case "$rc" in
    1)  printf '1\n' > "$FLAG.new" && mv -f "$FLAG.new" "$FLAG"; bump_ver ;;   # блок есть
    0)  printf '0\n' > "$FLAG.new" && mv -f "$FLAG.new" "$FLAG"; bump_ver ;;   # блока нет
    3)  # мишени не ответили вовсе — не мерили; прежний ответ и список сетей не
        # трогаем, чтобы обрыв связи не выключил людям рабочий обход.
        echo "мишени не ответили — флаг и список сетей оставлены как были" >&2
        exit 2 ;;
    *)  echo "проба не состоялась (код $rc), флаг и список сетей оставлены как были" >&2
        exit 2 ;;
esac

# ПОДБОР ИМЁН — ДВЕ ФАЗЫ.
#
# Быстрая фаза: уже найденные имена плюс верх списка кандидатов. Порядок
# списка выстрадан замером — подавляющее большинство сетей решается в первых
# десятках имён (25.10.2026: hcaptcha.com первым подошёл 26 сетям из 34). По её
# итогу карта сразу подставляется и механизм включается: человек получает
# обход через минуты, а не после полного перебора.
#
# Длинный хвост — только для сетей, оставшихся без имени. Прежде каждую ночь
# полный перебор всех кандидатов шёл для каждой такой сети заново (десятки
# минут на слабом роутере, ревью 25.10.2026). Сеть, где хвост не дал ничего,
# записывается в отрицательный кэш и неделю хвостом не перебирается: быстрая
# фаза по-прежнему пробует для неё свежие имена каждую ночь.
QUICK="${Z2K_TCP16_QUICK:-200}"
NONAME="$ZAPRET2_DIR/state/tcp16_noname.txt"
NONAME_TTL="${Z2K_TCP16_NONAME_TTL:-604800}"
_cand_all="/tmp/z2k-tcp16-cand.$$"
_cand_quick="/tmp/z2k-tcp16-quick.$$"
_cand_tail="/tmp/z2k-tcp16-tail.$$"
_miss="/tmp/z2k-tcp16-miss.$$"

if [ "$(cat "$FLAG" 2>/dev/null)" = "1" ]; then
    # Уже найденные имена — в начало: карта пересобирается каждую ночь, и сеть,
    # чьё имя лежит в хвосте списка, без этого платила бы за весь путь до него
    # заново (замер 16.09.2026 — louisvuitton.com для AS20860 на 1247-м месте).
    # НАЧАЛО СКЛЕЙКИ СПИСКА КАНДИДАТОВ — границы объявлены явно: их вырезает
    # tests/test_tcp16_candidates.sh, и угаданная вырезка уже краснела на
    # исправном коде (та же беда была у блока добычи бинарника).
    { awk -F'\t' '/^[0-9]/ && $2 != "" { print $2 }' "$SNIOUT" 2>/dev/null
      grep -v '^#' "$CAND" 2>/dev/null
    } | awk 'NF && !seen[$0]++' > "$_cand_all"
    head -n "$QUICK" "$_cand_all" > "$_cand_quick"
    tail -n +"$((QUICK + 1))" "$_cand_all" > "$_cand_tail"
    # КОНЕЦ СКЛЕЙКИ СПИСКА КАНДИДАТОВ

    echo
    echo "подбор имён, быстрая фаза: $(_t16_count "$_cand_quick") кандидатов на каждую сеть с обрывом из $(_t16_count "$ASNOUT"), пачками по $BATCH"
    run_logged ">>" env $DETECT_ENV "$DETECT" tcp16 -targets "$TARGETS" -scan "$_cand_quick" -per-asn \
        -asn-in "$ASNOUT" -prev "$SNIOUT" -sni-out "$SNIOUT.new" -parallel "$PARALLEL" -batch "$BATCH"
    rc=$?
    case "$rc" in
        0|2) mv -f "$SNIOUT.new" "$SNIOUT" && bump_ver ;;
        *)   rm -f "$SNIOUT.new"
             echo "подбор имён не состоялся (код $rc), карта оставлена прежней" >&2
             exit 2 ;;
    esac
    reconcile_config

    # Сети с блоком, но без имени, и без свежей записи в отрицательном кэше.
    # Файлы кэша и карты обязаны существовать: awk на отсутствующем файле
    # обрывает разбор целиком, и список сетей без имени выходил пустым.
    [ -f "$NONAME" ] || : > "$NONAME"
    [ -f "$SNIOUT" ] || : > "$SNIOUT"
    _now=$(date +%s)
    awk -F'\t' -v now="$_now" -v ttl="$NONAME_TTL" '
        FILENAME == ARGV[1] { if ($1 ~ /^[0-9]+$/ && $2 != "") named[$1] = 1; next }
        FILENAME == ARGV[2] { if ($1 ~ /^[0-9]+$/ && now - $2 < ttl) fresh[$1] = 1; next }
        $1 ~ /^[0-9]+$/ && !named[$1] && !fresh[$1] { print $1 }
    ' "$SNIOUT" "$NONAME" "$ASNOUT" 2>/dev/null > "$_miss"
    if [ -s "$_miss" ] && [ -s "$_cand_tail" ]; then
        echo
        echo "подбор имён, хвост: $(_t16_count "$_cand_tail") кандидатов для $(_t16_count "$_miss") сетей без имени"
        run_logged ">>" env $DETECT_ENV "$DETECT" tcp16 -targets "$TARGETS" -scan "$_cand_tail" -per-asn \
            -asn-in "$_miss" -asn-keep "$ASNOUT" -prev "$SNIOUT" -sni-out "$SNIOUT.new" \
            -parallel "$PARALLEL" -batch "$BATCH"
        rc=$?
        case "$rc" in
            0|2)
                mv -f "$SNIOUT.new" "$SNIOUT" && bump_ver
                # Отрицательный кэш: сети, где и хвост не дал имени, — с меткой
                # времени; нашедшие имя и выпавшие из списка сетей — вон.
                awk -F'\t' -v now="$_now" '
                    FILENAME == ARGV[1] { if ($1 ~ /^[0-9]+$/ && $2 != "") named[$1] = 1; next }
                    FILENAME == ARGV[2] { if ($1 ~ /^[0-9]+$/) inlist[$1] = 1; next }
                    FILENAME == ARGV[3] { if ($1 ~ /^[0-9]+$/) miss[$1] = 1; next }
                    $1 ~ /^[0-9]+$/ && inlist[$1] && !named[$1] && !miss[$1] { print; next }
                    END { for (a in miss) if (!named[a]) print a "\t" now }
                ' "$SNIOUT" "$ASNOUT" "$_miss" "$NONAME" 2>/dev/null > "$NONAME.new"
                mv -f "$NONAME.new" "$NONAME" 2>/dev/null
                ;;
            *)  rm -f "$SNIOUT.new"
                echo "хвост подбора не состоялся (код $rc), карта быстрой фазы оставлена" >&2 ;;
        esac
    fi
fi

# Метка «прогон завершён»: по ней видно, когда мерили, и не пора ли
# перемерить; вместе с меткой начала она говорит, что прогон дошёл до конца.
date +%s > "$FLAG.ts" 2>/dev/null

reconcile_config

tail -2 "$LOG"
exit 0
