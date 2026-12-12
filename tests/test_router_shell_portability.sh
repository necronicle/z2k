#!/bin/sh
# tests/test_router_shell_portability.sh — роутерный код не зовёт того, чего на
# роутере нет: ни отсутствующих команд, ни опций, которых нет у BusyBox.
#
# ЗАЧЕМ. Issue #43: переустановка объявляла повреждёнными ВСЕ 21 игровой список
# WARP и все 22 файла кеша, отменяла перенос целиком и заново качала их из сети.
# Причина — одна строка:
#
#     _wgt=$(tail -c 1 "$1" 2>/dev/null | od -An -c 2>/dev/null | tr -d ' ')
#     [ "$_wgt" = "\n" ]
#
# BusyBox od знает ТОЛЬКО -abcdeFfhiloxsv. На -A он отвечает «od: invalid option
# -- 'A'» и выходит с ошибкой; stderr здесь закрыт, поэтому подстановка отдавала
# пусто, сравнение не проходило НИКОГДА, и проверка целостности превращалась в
# «всё битое». Та же строка стояла в переносе geosite-целей (роутер откатывался
# на шипнутый снапшот RKN вместо своего свежего) и в срезе живого лога панели.
#
# ПОЧЕМУ ЭТОГО НЕ ВИДЕЛ СЬЮТ. Тесты идут на маке и на ubuntu-latest, где od —
# из GNU coreutils, и -A/-N/-t там есть. Ни один поведенческий тест такое не
# поймает по построению: он проверяет не тот od. Ловится только запретом на
# уровне текста — и это ровно тот случай, где текстовая проверка честнее
# поведенческой.
#
# POSIX sh.
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '[PASS] %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '[FAIL] %s (want=%s got=%s)\n' "$1" "$2" "$3"; }
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "$2" "$3"; fi; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SB=$(mktemp -d) || exit 1
trap 'rm -rf "$SB"' EXIT INT TERM

# --- 1. Статический запрет ----------------------------------------------------
#
# Роутерный код — это lib/, files/, webpanel/ и корневые скрипты. scripts/ и
# tests/ идут на машине разработчика и в CI, там coreutils, и запрет к ним не
# относится.
#
# Разрешённые опции взяты из самой строки помощи BusyBox v1.37.0 на роутере:
#   Usage: od [-abcdeFfhiloxsv] [FILE]
BAD=""
# Наборы сюда ВХОДЯТ наравне с боевым кодом: тест, зовущий od -An, на роутере
# не падает — он молча получает пустую строку и краснеет, ничего не проверив
# (так было в test_webpanel_actions_fixes).
for f in $(find "$ROOT/lib" "$ROOT/files" "$ROOT/webpanel" "$ROOT/tests" "$ROOT/common" -name '*.sh' 2>/dev/null) \
         "$ROOT/z2k.sh" "$ROOT/z2k_cleanup.sh" "$ROOT/files/S99zapret2.new"; do
    [ -f "$f" ] || continue
    case "$f" in *test_router_shell_portability.sh) continue ;; esac
    # od с опцией вне набора busybox. Комментарии не считаем: в них разбор
    # этой самой аварии.
    hits=$(grep -n '[^#]*\bod  *-' "$f" 2>/dev/null \
           | grep -vE '^[0-9]+:[[:space:]]*#' \
           | grep -E '\bod +-[a-zA-Z]*[ANtjw-]' || true)
    [ -n "$hits" ] && BAD="$BAD
$(basename "$f"): $hits"
done
if [ -z "$BAD" ]; then
    ok "od зовётся только с опциями, которые есть у BusyBox"
else
    no "od зовётся только с опциями, которые есть у BusyBox" "ничего" "$BAD"
fi

# --- 2. Поведение замены ------------------------------------------------------
#
# Проверка «файл кончается переводом строки» теперь делается подстановкой
# команды: она съедает завершающие переводы строки, значит пустой результат и
# есть перевод строки. Гоняем ТУ САМУЮ функцию из install.sh, а не её копию.
sed -n '/_wg_sane() {/,/^        }/p' "$ROOT/lib/install.sh" \
    | sed 's/^        //' > "$SB/fn.sh"
if [ ! -s "$SB/fn.sh" ]; then
    no "_wg_sane извлекается из install.sh" "функция" "не найдена"
else
    ok "_wg_sane извлекается из install.sh"
    printf 'steamcommunity.com\nsteampowered.com\n' > "$SB/good.txt"
    printf 'steamcommunity.com\nsteampowe'          > "$SB/cut.txt"
    printf 'steamcommunity.com\n\377\377\377\n'     > "$SB/junk.txt"
    : > "$SB/empty.txt"
    run() { sh -c ". '$SB/fn.sh'; _wg_sane '$1'; echo \$?"; }
    assert_eq "целый список принимается"            "0" "$(run "$SB/good.txt")"
    assert_eq "обрубок без перевода строки отвергнут" "1" "$(run "$SB/cut.txt")"
    assert_eq "файл с 0xFF отвергнут"                "1" "$(run "$SB/junk.txt")"
    assert_eq "пустой файл отвергнут"                "1" "$(run "$SB/empty.txt")"
fi

# --- 3. Обе копии проверки перешли на подстановку -----------------------------
#
# Их две — игровые списки WARP и цели geosite, — и они разъезжались уже дважды.
_subst=$(grep -c -- '-z "$(tail -c 1' "$ROOT/lib/install.sh")
assert_eq "обе проверки конца файла — подстановкой, не od" "2" "$_subst"

# --- 4. Отрицательный контроль ------------------------------------------------
#
# Запрет обязан ЛОВИТЬ ту самую строку, из-за которой всё и случилось. Без этой
# проверки правило легко выродилось бы в регулярку, не совпадающую ни с чем, и
# зеленело бы вечно.
mkdir -p "$SB/lib"
printf '#!/bin/sh\n_t=$(tail -c 1 "$1" | od -An -c | tr -d " ")\n' > "$SB/lib/bait.sh"
_caught=$(grep -n '[^#]*\bod  *-' "$SB/lib/bait.sh" 2>/dev/null \
          | grep -vE '^[0-9]+:[[:space:]]*#' \
          | grep -cE '\bod +-[a-zA-Z]*[ANtjw-]')
assert_eq "правило ловит исходную строку из issue #43" "1" "$_caught"
# И не срабатывает на том, что BusyBox умеет.
printf '#!/bin/sh\nod -c "$1"\n' > "$SB/lib/fine.sh"
_false=$(grep -n '[^#]*\bod  *-' "$SB/lib/fine.sh" 2>/dev/null \
         | grep -vE '^[0-9]+:[[:space:]]*#' \
         | grep -cE '\bod +-[a-zA-Z]*[ANtjw-]')
assert_eq "и не ругается на разрешённый od -c" "0" "$_false"

# --- 5. Команды, которых на роутере нет вовсе ---------------------------------
#
# ВТОРОЙ СЛУЧАЙ ТОГО ЖЕ КЛАССА, найден при разборе issue #43. Entware собирает
# busybox без апплета pkill: `command -v pkill` пусто, `busybox pkill` отвечает
# «applet not found», в `busybox --list` есть только pgrep и killall. А в коде
# он стоял пять раз — снять зависший lighttpd при удалении панели, добить
# планировщик и движок WARP по cmdline, прибрать осиротевший tcpdump. Все пять
# под `2>/dev/null || true`: не падало, не работало, никто не замечал.
#
# Список — с роутера владельца (aarch64, Entware, busybox 1.37.0). Именно
# ЗАПРЕТ, а не сверка с полным манифестом: манифест по одному роутеру выдал бы
# ложные срабатывания на арках с другой сборкой busybox, а эти семь отсутствуют
# в Entware как таковом.
ABSENT="pkill timeout flock comm realpath nl fold"
BADCMD=""
# Наборы входят наравне с боевым кодом: отсутствующая команда в тесте не
# падает громко — она отдаёт пустоту, и проверка молча становится
# декоративной (так `comm -23` делал сторож ключей конфига).
for f in $(find "$ROOT/lib" "$ROOT/files" "$ROOT/webpanel" "$ROOT/tests" "$ROOT/common" -name '*.sh' 2>/dev/null) \
         $(find "$ROOT/files/init.d" "$ROOT/files/ndm" -type f 2>/dev/null) \
         "$ROOT/z2k.sh" "$ROOT/z2k_cleanup.sh" "$ROOT/files/S99zapret2.new"; do
    [ -f "$f" ] || continue
    case "$f" in *test_router_shell_portability.sh) continue ;; esac
    for c in $ABSENT; do
        # The redirector refresher provisions the Entware flock package and
        # checks command availability before use; it is not a BusyBox applet.
        case "$f:$c" in */files/z2k-redirector-ip-refresh.sh:flock|*/files/z2k-ytimg-refresh.sh:flock|*/files/z2k-media-test.sh:flock) continue ;; esac
        # common/ipt.sh runs flock only after `command -v flock` and otherwise
        # applies rules unserialised; its suite brings its own flock double.
        case "$f:$c" in */common/ipt.sh:flock|*/tests/test_ipt_transactions.sh:flock) continue ;; esac
        # Вызов команды: начало строки, пайп, ;, &&, ( или $( — и сразу имя.
        # Так `--connect-timeout` и `$timeout` под запрет не попадают.
        hits=$(grep -nE "(^|[|;&(]|\\\$\()[[:space:]]*${c}[[:space:]]" "$f" 2>/dev/null \
               | grep -vE '^[0-9]+:[[:space:]]*#' || true)
        [ -n "$hits" ] && BADCMD="$BADCMD
$(basename "$f") зовёт $c: $(printf '%s' "$hits" | head -2)"
    done
done
if [ -z "$BADCMD" ]; then
    ok "роутерный код не зовёт команд, которых на роутере нет"
else
    no "роутерный код не зовёт команд, которых на роутере нет" "ничего" "$BADCMD"
fi

# Отрицательный контроль: правило обязано ловить ту самую строку, что стояла в
# S99z2k-scheduler, и не ругаться на curl --connect-timeout.
printf '#!/bin/sh\npkill -f "z2k-scheduler" 2>/dev/null\n' > "$SB/lib/bait2.sh"
_c2=$(grep -cnE "(^|[|;&(]|\\\$\()[[:space:]]*pkill[[:space:]]" "$SB/lib/bait2.sh" 2>/dev/null)
assert_eq "правило ловит pkill" "1" "$_c2"
printf '#!/bin/sh\ncurl -fsSL --connect-timeout 10 "$1"\n' > "$SB/lib/fine2.sh"
_c3=$(grep -cnE "(^|[|;&(]|\\\$\()[[:space:]]*timeout[[:space:]]" "$SB/lib/fine2.sh" 2>/dev/null)
assert_eq "и не ругается на curl --connect-timeout" "0" "$_c3"

# --- 6. Позиционные аргументы `sh -c` требуют гарантии интерпретатора --------
#
# ТРЕТИЙ СЛУЧАЙ ТОГО ЖЕ КЛАССА. /bin/sh на Keenetic — не ash, а NDM Shell
# Wrapper v1.0.10, и позиционные аргументы `sh -c` он ТЕРЯЕТ. Замер на роутере
# владельца 2026-08-27:
#
#   /bin/sh     -c 'echo [$0] [$1]' _ ААА  →  [/opt/bin/sh] []
#   /opt/bin/sh -c 'echo [$0] [$1]' _ ААА  →  [_] [ААА]
#
# В files/z2k-blocked-monitor.sh так запускался tcpdump с ДВЕНАДЦАТЬЮ
# аргументами, а PATH скрипт не объявлял вовсе — единственный из наших. Под
# cron (у Entware там нет /opt/bin) команда захвата собиралась из пустых строк.
#
# Кто зовёт `sh -c` с аргументами — обязан объявить PATH, где /opt впереди:
# тогда `sh` разрешается в busybox, а он POSIX соблюдает.
BADSHC=""
for f in $(find "$ROOT/files" "$ROOT/lib" "$ROOT/webpanel" -name '*.sh' 2>/dev/null) \
         $(find "$ROOT/files/init.d" "$ROOT/files/ndm" -type f 2>/dev/null) \
         "$ROOT/z2k.sh" "$ROOT/z2k_cleanup.sh"; do
    [ -f "$f" ] || continue
    # Идиома передачи аргументов: закрывающая кавычка, затем `_` и аргументы.
    # Комментарии отбрасываем: разбор этой самой аварии написан прямо в них,
    # и без отсева правило ловило бы собственное объяснение вместо кода.
    grep -vE '^[[:space:]]*#' "$f" 2>/dev/null | grep -qE "' _( |\\\\|\$)" || continue
    grep -qE '^[[:space:]]*export PATH=.*/opt/(sbin|bin)' "$f" 2>/dev/null && continue
    BADSHC="$BADSHC $(basename "$f")"
done
if [ -z "$BADSHC" ]; then
    ok "sh -c с аргументами — только там, где PATH гарантирует busybox"
else
    no "sh -c с аргументами — только там, где PATH гарантирует busybox" "ничего" "$BADSHC"
fi

# Отрицательный контроль: правило обязано ловить файл с аргументами и без PATH.
mkdir -p "$SB/bait3"
cat > "$SB/bait3/bad.sh" <<'BAIT'
#!/bin/sh
sh -c '"$1" -i "$2"' _ "$a" "$b"
BAIT
_b3=0
grep -qE "^[[:space:]]*' _( |\\|$)|sh -c .*' _ " "$SB/bait3/bad.sh" 2>/dev/null \
  && ! grep -qE '^[[:space:]]*export PATH=.*/opt/(sbin|bin)' "$SB/bait3/bad.sh" 2>/dev/null && _b3=1
assert_eq "правило ловит sh -c с аргументами без PATH" "1" "$_b3"

# --- 7. Сами наборы тоже не имеют права зависеть от аргументов `sh -c` -------
#
# Иначе набор просто СЛЕПНЕТ на роутере: вложенная оболочка получает пустые
# аргументы, проверяемый код не исполняется, и красное означает не дефект, а
# неспособность теста что-либо проверить. Прогон 2026-08-27 дал так 13 таких
# мест в шести наборах — включая проверку слов согласия («y», «да»), которая
# на роутере читала пустую строку и объявляла мёртвой живую функцию.
#
# Аргумент передаётся переменной окружения — она переживает любую оболочку.
BADT=""
for f in "$ROOT"/tests/test_*.sh; do
    [ -f "$f" ] || continue
    case "$f" in *test_router_shell_portability.sh) continue ;; esac
    grep -vE '^[[:space:]]*#' "$f" 2>/dev/null | grep -qE "' _( |\\\\|\$)" \
        && BADT="$BADT $(basename "$f")"
done
if [ -z "$BADT" ]; then
    ok "наборы передают аргументы окружением, а не позиционно"
else
    no "наборы передают аргументы окружением" "ничего" "$BADT"
fi

# --- 8. Опции утилит, которых у busybox нет: touch -t, date -v, date -d "-N" --
#
# ЧЕТВЁРТЫЙ СЛУЧАЙ ТОГО ЖЕ КЛАССА. Замер на роутере владельца 2026-08-27:
#
#   touch --help          →  Usage: touch [-ch] FILE...   (никакого -t)
#   date -v-3d            →  date: invalid option -- 'v'
#   date -d "-3 days"     →  date: invalid date '-3 days'
#   date -d "@1787000000" →  работает
#   date -r ФАЙЛ +%s      →  работает (и у GNU, и у busybox)
#
# В test_stats_ack стояло `touch -t "$(date -v-3d … || date -d "-3 days" …)"`, и
# на роутере не работала ни одна из трёх частей: возраст установки оставался
# нулевым, а проверка «через трое суток ожидание кончается» краснела, ничего не
# проверив. Портируемые формы: `date -d @эпоха` / `date -r ФАЙЛ`, а возраст
# подделывается сдвигом «сейчас», а не mtime.
BADDT=""
for f in $(find "$ROOT/files" "$ROOT/lib" "$ROOT/webpanel" "$ROOT/tests" -name '*.sh' 2>/dev/null) \
         $(find "$ROOT/files/init.d" "$ROOT/files/ndm" -type f 2>/dev/null) \
         "$ROOT/z2k.sh" "$ROOT/z2k_cleanup.sh"; do
    [ -f "$f" ] || continue
    # Единственное разрешённое место — z2k_backdate в tests/lib/common.sh: там
    # `touch -t` СТОИТ НАМЕРЕННО и обёрнут в проверку успеха, чтобы наборы
    # могли честно пропустить проверку там, где возраст подделать нечем.
    case "$f" in
        *test_router_shell_portability.sh) continue ;;
        */tests/lib/common.sh) continue ;;
    esac
    grep -vE '^[[:space:]]*#' "$f" 2>/dev/null \
        | grep -qE 'touch +-[a-z]*t|date +-v|date +-d +"[-+]' \
        && BADDT="$BADDT $(basename "$f")"
done
if [ -z "$BADDT" ]; then
    ok "нет touch -t и относительных дат — busybox их не знает"
else
    no "нет touch -t и относительных дат" "ничего" "$BADDT"
fi

# Отрицательный контроль на все три формы.
for _bad in 'touch -t 202601010000 f' 'date -v-3d "+%s"' 'date -d "-3 days"'; do
    printf '#!/bin/sh\n%s\n' "$_bad" > "$SB/lib/dt.sh"
    _hit=$(grep -vE '^[[:space:]]*#' "$SB/lib/dt.sh" | grep -cE 'touch +-[a-z]*t|date +-v|date +-d +"[-+]')
    assert_eq "правило ловит: $_bad" "1" "$_hit"
done

# --- 9. Утилиты не зовутся по жёсткому /usr/bin и /bin ------------------------
#
# ПЯТЫЙ СЛУЧАЙ ТОГО ЖЕ КЛАССА. На Keenetic /usr/bin — это пять посторонних
# бинарников, /bin — sh и демоны прошивки; sed, awk, find и прочее живут в
# /opt/bin. Шим `exec /usr/bin/sed "$@"` в test_opkg_feed_guard молча падал, и
# на роутере краснели три проверки, ни одна из которых не про дефект.
#
# Путь к настоящей утилите берётся `command -v` У ХОЗЯИНА и зашивается при
# создании стаба.
BADABS=""
for f in "$ROOT"/tests/test_*.sh "$ROOT"/scripts/*.sh \
         $(find "$ROOT/lib" "$ROOT/files" "$ROOT/webpanel" -name '*.sh' 2>/dev/null) \
         "$ROOT/z2k.sh"; do
    [ -f "$f" ] || continue
    case "$f" in *test_router_shell_portability.sh) continue ;; esac
    grep -vE '^[[:space:]]*#' "$f" 2>/dev/null \
        | grep -qE '(^|[^A-Za-z0-9_./-])/(usr/)?bin/(sed|awk|grep|cat|tr|head|tail|cut|sort|wc|date|od|dd|find|xargs)([^A-Za-z0-9_-]|$)' \
        && BADABS="$BADABS $(basename "$f")"
done
if [ -z "$BADABS" ]; then
    ok "утилиты не зовутся по жёсткому /usr/bin и /bin"
else
    no "утилиты не зовутся по жёсткому /usr/bin и /bin" "ничего" "$BADABS"
fi

printf '#!/bin/sh\nexec /usr/bin/sed "$@"\n' > "$SB/lib/abs.sh"
_ab=$(grep -vE '^[[:space:]]*#' "$SB/lib/abs.sh" \
      | grep -cE '(^|[^A-Za-z0-9_./-])/(usr/)?bin/(sed|awk|grep)([^A-Za-z0-9_-]|$)')
assert_eq "правило ловит /usr/bin/sed" "1" "$_ab"

# --- 10. Дробный sleep -------------------------------------------------------
#
# ШЕСТОЙ СЛУЧАЙ. Busybox: `Usage: sleep [N]...`, `sleep 0.1` → «invalid number».
# Наборы писали `sleep 0.1 2>/dev/null || sleep 1`, и цикл из тридцати итераций
# растягивался с трёх секунд до тридцати: внешний код ждал три и читал пустоту.
# Правильно — задавать длительность В СЕКУНДАХ и брать шаг по
# Z2K_TEST_FRAC_SLEEP, а не «дробь или секунда» в теле цикла.
BADSL=""
for f in "$ROOT"/tests/test_*.sh \
         $(find "$ROOT/lib" "$ROOT/files" "$ROOT/webpanel" -name '*.sh' 2>/dev/null) \
         "$ROOT/z2k.sh"; do
    [ -f "$f" ] || continue
    case "$f" in *test_router_shell_portability.sh|*test_restart_helpers.sh) continue ;; esac
    grep -vE '^[[:space:]]*#' "$f" 2>/dev/null | grep -qE 'sleep +0?\.[0-9]' \
        && BADSL="$BADSL $(basename "$f")"
done
if [ -z "$BADSL" ]; then
    ok "нет дробного sleep — busybox его не принимает"
else
    no "нет дробного sleep" "ничего" "$BADSL"
fi
printf '#!/bin/sh\nsleep 0.1\n' > "$SB/lib/sl.sh"
assert_eq "правило ловит sleep 0.1" "1" \
    "$(grep -vE '^[[:space:]]*#' "$SB/lib/sl.sh" | grep -cE 'sleep +0?\.[0-9]')"

printf '\nPASSED: %d\nFAILED: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
