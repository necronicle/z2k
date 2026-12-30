#!/bin/sh
# tests/test_webpanel_api_contract.sh - контракт HTTP-ответа webpanel/cgi/api.sh:
# ответ обязан начинаться заголовками и быть разбираемым JSON'ом при ЛЮБОМ
# содержимом файлов на диске (конфиг, state.tsv, /tmp job-файлы). Дёргаем
# полным CGI-вызовом с env как у lighttpd; валидность JSON проверяет python3.
# POSIX sh compatible (busybox ash).

. "$(cd "$(dirname "$0")" && pwd)/lib/common.sh"
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0

skip() { TESTS_SKIPPED=$((TESTS_SKIPPED + 1)); printf "[SKIP] %s (%s)\n" "$1" "$2"; }

assert_eq() {
    if [ "$2" = "$3" ]; then
        TESTS_PASSED=$((TESTS_PASSED + 1)); printf "[PASS] %s\n" "$1"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1)); printf "[FAIL] %s: expected '%s', got '%s'\n" "$1" "$2" "$3"
    fi
}
assert_contains() {
    case "$3" in
        *"$2"*) TESTS_PASSED=$((TESTS_PASSED + 1)); printf "[PASS] %s\n" "$1" ;;
        *)      TESTS_FAILED=$((TESTS_FAILED + 1)); printf "[FAIL] %s: '%s' not in output: %s\n" "$1" "$2" "$3" ;;
    esac
}
assert_not_contains() {
    case "$3" in
        *"$2"*) TESTS_FAILED=$((TESTS_FAILED + 1)); printf "[FAIL] %s: unexpected '%s' in output\n" "$1" "$2" ;;
        *)      TESTS_PASSED=$((TESTS_PASSED + 1)); printf "[PASS] %s\n" "$1" ;;
    esac
}

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# python3 разбирает тела ответов — без него сюита не проверяет ничего, но и
# краснеть не должна: на роутере python3 нет, а run_all.sh гоняется и там.
# Так же поступают test_release_tooling.sh и test_update_content_verification.sh.
command -v python3 >/dev/null 2>&1 || {
    skip "контракт HTTP-ответа api.sh" "нет python3"
    printf "\nPASSED: %d\nFAILED: %d\nSKIPPED: %d\n" "$TESTS_PASSED" "$TESTS_FAILED" "$TESTS_SKIPPED"
    exit 0
}

# Оболочка, под которой запускается api.sh. Роутерный /bin/sh — busybox ash:
# ${#var} там считает БАЙТЫ, а case-шаблоны сопоставляются побайтно. macOS'ный
# /bin/sh — bash 3.2, и в UTF-8 локали он считает символы и НЕ ловит кириллицу
# диапазоном [!A-Za-z0-9_-]. Гоняя тут /bin/sh, мы бы мерили оболочку
# разработчика: проверки многобайтных имён зеленели бы при любом коде api.sh.
# dash ведёт себя как ash — берём его, если он есть.
if command -v dash >/dev/null 2>&1; then SH_UT="dash"; else SH_UT="sh"; fi
printf "api.sh под оболочкой: %s\n" "$SH_UT"

# --- sandbox ---
SB="$(mktemp -d)"
export SB
JOB_IDS=""
cleanup() {
    for _j in $JOB_IDS; do
        rm -f "/tmp/z2k-job-$_j.log" "/tmp/z2k-job-$_j.pid" "/tmp/z2k-job-$_j.exit"
    done
    rm -rf "$SB"
}
trap cleanup EXIT

ZAPRET2_DIR="$SB/opt/zapret2";                  export ZAPRET2_DIR
CONFIG_FILE="$ZAPRET2_DIR/config";              export CONFIG_FILE
LISTS_DIR="$ZAPRET2_DIR/lists";                 export LISTS_DIR
WHITELIST_FILE="$LISTS_DIR/whitelist.txt";      export WHITELIST_FILE
CUSTOM_STRAT_DIR="$LISTS_DIR/custom-strategies"; export CUSTOM_STRAT_DIR
WARP_LISTS_DIR="$LISTS_DIR/warp";               export WARP_LISTS_DIR
STATE_FILE="$ZAPRET2_DIR/state.tsv";            export STATE_FILE
STATE_FILE_FALLBACK="$SB/state-fallback.tsv";   export STATE_FILE_FALLBACK
INIT_SCRIPT="$SB/S99-stub";                     export INIT_SCRIPT
STRATEGY_CONFIG_LOCK="$SB/strategy-lock";       export STRATEGY_CONFIG_LOCK
AU_MANIFEST_CACHE="$SB/manifest.json";          export AU_MANIFEST_CACHE
Z2K_PANEL_SESS_TTL_FILE="$SB/session-ttl";       export Z2K_PANEL_SESS_TTL_FILE
mkdir -p "$LISTS_DIR" "$CUSTOM_STRAT_DIR" "$ZAPRET2_DIR/lib"
printf 'ENABLED=1\nGAME_WARP_ENABLED=0\n' > "$CONFIG_FILE"

# Заглушка генератора: regenerate_config ищет lib/config_official.sh сначала в
# $ZAPRET2_DIR/lib, потом в /tmp/z2k/lib — свой кладём первым, чтобы тест не
# зависел от того, что лежит в /tmp на машине сборки. utils.sh — по той же
# причине (иначе подхватится чужой).
cat > "$ZAPRET2_DIR/lib/config_official.sh" <<'GENERATOR'
create_official_config() {
    [ -f "$SB/test-strategy-config" ] || return 0
    local line='--lua-desync=automatic'
    if [ -f "$ZAPRET2_DIR/lists/custom-strategies/rkn_tcp.txt" ]; then
        line=$(cat "$ZAPRET2_DIR/lists/custom-strategies/rkn_tcp.txt")
    fi
    printf 'ENABLED=1\nNFQWS2_OPT="\n--filter-tcp=443 %s\n"\n' "$line" > "$1"
}
GENERATOR
cp "$SCRIPT_DIR/lib/utils.sh" "$ZAPRET2_DIR/lib/utils.sh"
printf '\nz2k_fetch() { return 1; }\n' >> "$ZAPRET2_DIR/lib/utils.sh"
mkdir -p "$ZAPRET2_DIR/nfq2"
printf '#!/bin/sh\ncase "$*" in *NOPE*) exit 1 ;; esac\nexit 0\n' > "$ZAPRET2_DIR/nfq2/nfqws2"
chmod +x "$ZAPRET2_DIR/nfq2/nfqws2"

# Init-заглушка: печатает в stdout ровно так же, как настоящий S99 при restart.
cat > "$INIT_SCRIPT" <<'INIT'
#!/bin/sh
[ "$1" = restart ] || exit 0
echo "Stopping nfqws2..."
rm -f "$Z2K_TEST_RUNNING"
echo "Starting nfqws2..."
echo restart >> "$SB/restarts"
if [ -f "$SB/fail-next-restart" ]; then
    rm -f "$SB/fail-next-restart"
    echo "test: failed to start"
    exit 1
fi
[ ! -f "$SB/fail-all-restarts" ] || exit 1
if [ -f "$SB/skip-next-start" ]; then
    rm -f "$SB/skip-next-start"
    exit 0
fi
cp "$CONFIG_FILE" "$SB/running-config" && : > "$Z2K_TEST_RUNNING"
INIT
chmod +x "$INIT_SCRIPT"

# Копия cgi/ с подменённым is_running: «сервис запущен» иначе определяется
# через pgrep по всей машине, а фоновый процесс с nfqws2 в командной строке
# сломал бы соседние сюиты. api.sh копируется БЕЗ правок — проверяем именно его.
STUBDIR="$SB/cgi"
mkdir -p "$STUBDIR"
cp "$SCRIPT_DIR/webpanel/cgi/api.sh" "$SCRIPT_DIR/webpanel/cgi/auth.sh" \
   "$SCRIPT_DIR/webpanel/cgi/actions.sh" "$STUBDIR/"
cat >> "$STUBDIR/actions.sh" <<'STUB'
is_running() { [ -f "${Z2K_TEST_RUNNING:-/nonexistent}" ]; }
STUB
Z2K_TEST_RUNNING="$SB/running"; export Z2K_TEST_RUNNING

# --- CGI helpers ---
# HTTP_X_Z2K_PANEL — то же, что app.js шлёт на каждом fetch; без него
# origin-страж в cgi/auth.sh отвечает 403 и до роутинга дело не доходит.
cgi_at() { # cgi_at <api.sh> <METHOD> <PATH_INFO> <QUERY> [bodyfile] [content-length]
    _a="$1"; _m="$2"; _p="$3"; _q="$4"; _b="${5:-}"; _cl="${6:-}"
    if [ -n "$_b" ]; then
        [ -n "$_cl" ] || _cl=$(wc -c < "$_b" | tr -d ' ')
        env REQUEST_METHOD="$_m" PATH_INFO="$_p" QUERY_STRING="$_q" \
            HTTP_HOST="192.168.1.1" HTTP_X_Z2K_PANEL="1" CONTENT_LENGTH="$_cl" \
            "$SH_UT" "$_a" < "$_b" 2>/dev/null
    else
        env REQUEST_METHOD="$_m" PATH_INFO="$_p" QUERY_STRING="$_q" \
            HTTP_HOST="192.168.1.1" HTTP_X_Z2K_PANEL="1" CONTENT_LENGTH="${_cl:-0}" \
            "$SH_UT" "$_a" < /dev/null 2>/dev/null
    fi
}
cgi()      { cgi_at "$SCRIPT_DIR/webpanel/cgi/api.sh" "$@"; }
cgi_stub() { cgi_at "$STUBDIR/api.sh" "$@"; }

cgi_body()    { awk 'blank{print} /^\r?$/{blank=1}'; }
cgi_status()  { tr -d '\r' | awk 'NR==1{print; exit}'; }
cgi_ctype()   { tr -d '\r' | awk '/^$/{exit} tolower($1)=="content-type:"{print $2}'; }

json_ok_p() { printf '%s' "$1" | python3 -c 'import json,sys; json.load(sys.stdin)' >/dev/null 2>&1 && echo 1 || echo 0; }
jget() {    # jget <json> <python-expr над d>
    printf '%s' "$1" | python3 -c '
import json, sys
d = json.load(sys.stdin)
v = eval(sys.argv[1], {"d": d})
if v is None: print("null")
elif v is True: print("true")
elif v is False: print("false")
else: print(v)
' "$2" 2>/dev/null
}

printf "\n--- /strategy/catalog ---\n"
# Запрос панели читает только штатные наборы. Совместно проверяем все
# поставляемые параметры, повторные действия одного номера и порядок строк.
RAW=$(ZAPRET2_DIR="$SCRIPT_DIR" cgi GET /strategy/catalog "")
assert_eq "формат справочника" "text/plain;" "$(printf '%s\n' "$RAW" | cgi_ctype)"
printf '%s\n' "$RAW" | cgi_body > "$SB/catalog.tsv"
CATALOG_OK=$(python3 - "$SCRIPT_DIR" "$SB/catalog.tsv" <<'PY'
from pathlib import Path
import re,sys
root=Path(sys.argv[1])
expected=[]
def add(key,line):
    words=[w for w in line.split() if re.search(r":strategy=\d+\b",w)]
    assert words,key
    expected.extend(key+"\t"+w for w in words)
tcp=(root/"strats_new2.txt").read_text().splitlines()
for pool in ("rkn","yt","gv"):
    add(pool+"_tcp",next(line for line in tcp if line.startswith("manual_autocircular_"+pool+" ")))
udp=(root/"quic_strats.ini").read_text().split("[quic_autocircular]")[1]
add("quic",next(line[5:] for line in udp.splitlines() if line.startswith("args=")))
voice=re.findall(r'^\s*discord_udp="([^"]+)"$',(root/"lib/config_official.sh").read_text(),re.M)
add("discord_udp"," ".join(voice))
actual=Path(sys.argv[2]).read_text().splitlines()
for key in ("rkn_tcp","yt_tcp","gv_tcp","quic","discord_udp"):
    assert [w for w in actual if w.startswith(key+"\t")] == [w for w in expected if w.startswith(key+"\t")],key
assert len(actual)==len(expected)
print("ok")
PY
)
assert_eq "справочник совпадает с поставкой всех пяти наборов" "ok" "$CATALOG_OK"
printf '%s\n' '--lua-desync=custom:strategy=1' > "$CUSTOM_STRAT_DIR/yt_tcp.txt"
printf '%s\n' 'manual_autocircular_yt nfqws2 --lua-desync=stock:strategy=1' > "$ZAPRET2_DIR/strats_new2.txt"
OUT=$(cgi GET /strategy/catalog "" | cgi_body)
assert_eq "не подмешивает пользовательские стратегии, переживает неполную установку" \
    "$(printf 'yt_tcp\t--lua-desync=stock:strategy=1')" "$OUT"
rm -f "$CUSTOM_STRAT_DIR/yt_tcp.txt" "$ZAPRET2_DIR/strats_new2.txt"

printf "\n--- /strategy/pool/reset: заголовки не затираются выводом restart ---\n"
# Раньше вывод init шёл перед заголовками и lighttpd отдавал ошибку после
# успешного сброса. Проверяем и HTTP, и то, какой конфиг прочитала служба.
: > "$SB/test-strategy-config"
: > "$Z2K_TEST_RUNNING"
printf 'x\n' > "$CUSTOM_STRAT_DIR/rkn_tcp.txt"
BODYF="$SB/body.txt"
printf 'pool=rkn_tcp' > "$BODYF"
RAW=$(cgi_stub POST /strategy/pool/reset "" "$BODYF")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq       "running: первая строка — статус"  "Status: 200 OK" "$(printf '%s\n' "$RAW" | cgi_status)"
assert_eq       "running: Content-Type JSON"       "application/json;" "$(printf '%s\n' "$RAW" | cgi_ctype)"
assert_eq       "running: тело — валидный JSON"    "1" "$(json_ok_p "$OUT")"
assert_contains "running: сброс отчитался ok"      '"ok":true' "$OUT"
assert_not_contains "вывод restart не попал в тело" "Starting nfqws2" "$OUT"
assert_eq       "custom-стратегия удалена"         "0" "$([ -f "$CUSTOM_STRAT_DIR/rkn_tcp.txt" ] && echo 1 || echo 0)"
assert_eq       "running: рестарт подтверждён"      "true" "$(jget "$OUT" 'd["restarted"]')"
assert_contains "служба работает на автоподборе"   '--lua-desync=automatic' "$(cat "$SB/running-config")"

rm -f "$Z2K_TEST_RUNNING"
printf 'x\n' > "$CUSTOM_STRAT_DIR/yt_tcp.txt"
printf 'pool=yt_tcp' > "$BODYF"
RAW=$(cgi_stub POST /strategy/pool/reset "" "$BODYF")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq       "stopped: первая строка — статус"  "Status: 200 OK" "$(printf '%s\n' "$RAW" | cgi_status)"
assert_eq       "stopped: тело — валидный JSON"    "1" "$(json_ok_p "$OUT")"
assert_eq       "stopped: pool в ответе"           "yt_tcp" "$(jget "$OUT" 'd["pool"]')"
assert_eq       "stopped: рестарта не было"         "false" "$(jget "$OUT" 'd["restarted"]')"
assert_eq       "stopped: init не вызывался"        "1" "$(wc -l < "$SB/restarts" | tr -d ' ')"

printf 'pool=nosuchpool' > "$BODYF"
RAW=$(cgi POST /strategy/pool/reset "" "$BODYF")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_contains "неизвестный пул -> 400"           "Status: 400" "$(printf '%s\n' "$RAW" | cgi_status)"
assert_eq       "отказ тоже валидный JSON"         "1" "$(json_ok_p "$OUT")"

printf "\n--- /strategy/pool/save и reset: откат при сбое запуска ---\n"
: > "$Z2K_TEST_RUNNING"
printf '%s' 'NOPE' > "$BODYF"
RAW=$(cgi_stub POST /strategy/pool/save 'pool=rkn_tcp' "$BODYF")
assert_eq "save: невалидная строка -> 400" "Status: 400 Bad Request" "$(printf '%s\n' "$RAW" | cgi_status)"
printf '%s' '--lua-desync=fake' > "$BODYF"
RAW=$(cgi_stub POST /strategy/pool/save 'pool=rkn_tcp' "$BODYF")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq "save: первая строка — статус" "Status: 200 OK" "$(printf '%s\n' "$RAW" | cgi_status)"
assert_eq "save: рестарт подтверждён" "true" "$(jget "$OUT" 'd["restarted"]')"
assert_contains "служба запущена с сохранённой стратегией" '--lua-desync=fake' "$(cat "$SB/running-config")"
cp "$CONFIG_FILE" "$SB/previous-config"
cp "$CUSTOM_STRAT_DIR/rkn_tcp.txt" "$SB/previous-pool"

for action in save reset; do
    case "$action" in
        save)
            : > "$SB/fail-next-restart"
            printf '%s' '--lua-desync=split2' > "$BODYF"
            ;;
        reset)
            # Даже с нулевым кодом init демон может остаться остановлен.
            : > "$SB/skip-next-start"
            printf '%s' 'pool=rkn_tcp' > "$BODYF"
            ;;
    esac
    : > "$SB/restarts"
    RAW=$(cgi_stub POST "/strategy/pool/$action" 'pool=rkn_tcp' "$BODYF")
    OUT=$(printf '%s\n' "$RAW" | cgi_body)
    assert_eq "$action: сбой запуска -> 500" "Status: 500 Internal Server Error" "$(printf '%s\n' "$RAW" | cgi_status)"
    assert_eq "$action: ответ об ошибке" "false" "$(jget "$OUT" 'd["ok"]')"
    assert_eq "$action: причина видна в ответе" "true" \
        "$(jget "$OUT" '"не удалось перезапустить службу" in d["error"]')"
    assert_eq "$action: config восстановлен" 0 "$(cmp -s "$CONFIG_FILE" "$SB/previous-config"; echo "$?")"
    assert_eq "$action: файл пула восстановлен" 0 \
        "$(cmp -s "$CUSTOM_STRAT_DIR/rkn_tcp.txt" "$SB/previous-pool"; echo "$?")"
    assert_eq "$action: служба запущена с прежним конфигом" 0 \
        "$([ -f "$Z2K_TEST_RUNNING" ] && cmp -s "$SB/running-config" "$SB/previous-config"; echo "$?")"
    assert_eq "$action: init вызван для применения и отката" 2 "$(wc -l < "$SB/restarts" | tr -d ' ')"
done

: > "$SB/fail-all-restarts"
RAW=$(cgi_stub POST /strategy/pool/reset '' "$BODYF")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq "ответ сообщает, что не запустилась и прежняя конфигурация" "true" \
    "$(jget "$OUT" '"Не удалось запустить службу с прежней конфигурацией" in d["error"]')"
assert_eq "после второго сбоя файлы всё равно восстановлены" 0 \
    "$(cmp -s "$CONFIG_FILE" "$SB/previous-config" && cmp -s "$CUSTOM_STRAT_DIR/rkn_tcp.txt" "$SB/previous-pool"; echo "$?")"
rm -f "$SB/test-strategy-config" "$SB/fail-all-restarts"

printf "\n--- /status: значение флага с кавычкой не рвёт JSON ---\n"
# read_flag снимает только ОКРУЖАЮЩИЕ кавычки, так что правленный руками
# конфиг отдаёт значение с кавычкой внутри. Раньше оно шло в "%s" как есть:
# JSON.parse во фронте падал, и весь дашборд показывал «Ошибка».
printf 'ENABLED=1\nGAME_WARP_ENABLED=0"x\nZ2K_DYNAMIC_TTL=a\\b\nZ2K_AUTOHOSTLIST=да\n' > "$CONFIG_FILE"
OUT=$(cgi GET /status "" | cgi_body)
assert_eq "тело /status — валидный JSON"      "1"    "$(json_ok_p "$OUT")"
assert_eq "кавычка доехала экранированной"    '0"x'  "$(jget "$OUT" 'd["toggles"]["game_warp"]')"
assert_eq "обратный слэш доехал экранированным" 'a\b' "$(jget "$OUT" 'd["toggles"]["dynamic_ttl"]')"
assert_eq "кириллица не превратилась в escape" 'да'  "$(jget "$OUT" 'd["toggles"]["autohostlist"]')"
cat > "$CONFIG_FILE" <<'FLAGS'
DISABLE_CUSTOM=1
DISABLE_CUSTOM=  '0'
Z2K_DYNAMIC_TTL=0
Z2K_DYNAMIC_TTL=  ""
Z2K_AU_HOUR='27'
Z2K_QUIC_OFF=1
Z2K_YT_QUIC_OFF=1
Z2K_GV_SERVER_REPLY2=1
Z2K_YOUTUBE_VIDEO_MODE=preflight
Z2K_AUTO_UPDATE_ENABLED=0
GAME_WARP_ENABLED=0
FLAGS
printf '%s' 'GAME_WARP_ENABLED=  "1"  ' >> "$CONFIG_FILE"
OUT=$(cgi GET /status "" | cgi_body)
assert_eq "последний дубликат читается без завершающего перевода строки" "1" \
    "$(jget "$OUT" 'd["toggles"]["game_warp"]')"
assert_eq "customd читает последнее значение и инвертирует его" "1" "$(jget "$OUT" 'd["toggles"]["customd"]')"
assert_eq "пустое последнее значение даёт умолчание" "1" "$(jget "$OUT" 'd["toggles"]["dynamic_ttl"]')"
assert_eq "некорректный час нормализуется до 02" "02" "$(jget "$OUT" 'd["toggles"]["au_hour"]')"
assert_eq "оба флага QUIC прочитаны" "['1', '1']" "$(jget "$OUT" '[d["toggles"][k] for k in ("quic_off", "yt_quic_off")]')"
assert_eq "YouTube WS и автообновление могут быть выключены" "['0', '0']" \
    "$(jget "$OUT" '[d["toggles"][k] for k in ("gv_preflight", "auto_update")]')"
printf '\n' >> "$CONFIG_FILE"

assert_eq "nightly checks default on" "1" "$(jget "$OUT" 'd["toggles"]["media_nightly"]')"
for val in 0 1; do
    printf 'value=%s' "$val" > "$SB/mt.body"
    js=$(cgi POST /toggle/media-nightly "" "$SB/mt.body" | cgi_body)
    _jid=$(jget "$js" 'd["job"]'); JOB_IDS="$JOB_IDS $_jid"
    _w=0; while [ ! -f "/tmp/z2k-job-$_jid.exit" ] && [ "$_w" -lt 10 ]; do sleep 1; _w=$((_w + 1)); done
    OUT=$(cgi GET /status "" | cgi_body)
    assert_eq "nightly switch persisted $val" "$val" "$(jget "$OUT" 'd["toggles"]["media_nightly"]')"
done
assert_eq "Video default is WS even with an old mode" ws "$(jget "$OUT" 'd["toggles"]["youtube_ws_mode"]')"
printf 'value=invalid' > "$SB/ws.body"
resp=$(cgi POST /youtube/ws-mode "" "$SB/ws.body")
assert_eq "WS rejects invalid mode" 1 "$(printf '%s' "$resp" | grep -c '400 Bad Request')"
for val in ws-fake ws-disorder2 ws-disorder preflight ws preflight; do
    expected=ws
    [ "$val" != preflight ] || expected=preflight
    printf 'value=%s' "$val" > "$SB/ws.body"
    js=$(cgi POST /youtube/ws-mode "" "$SB/ws.body" | cgi_body)
    _jid=$(jget "$js" 'd["job"]'); JOB_IDS="$JOB_IDS $_jid"
    _w=0; while [ ! -f "/tmp/z2k-job-$_jid.exit" ] && [ "$_w" -lt 10 ]; do sleep 1; _w=$((_w + 1)); done
    OUT=$(cgi GET /status "" | cgi_body)
    assert_eq "WS mode persisted $val" "$expected" "$(jget "$OUT" 'd["toggles"]["youtube_ws_mode"]')"
    assert_eq "WS mode does not enable disabled switch" 0 "$(jget "$OUT" 'd["toggles"]["gv_preflight"]')"
done
for category in youtube rkn discord_voice; do
 assert_eq "category $category defaults on" "1" "$(jget "$OUT" 'd["toggles"]["category_'"$category"'"]')"
done
printf 'Z2K_CATEGORY_YOUTUBE=0\nZ2K_CATEGORY_RKN=0\nZ2K_CATEGORY_DISCORD_VOICE=0\n' > "$CONFIG_FILE"
OUT=$(cgi GET /status "" | cgi_body)
for category in youtube rkn discord_voice; do
 assert_eq "category $category reads off" "0" "$(jget "$OUT" 'd["toggles"]["category_'"$category"'"]')"
done

printf "\n--- /policy/status, /warp/status, /debug: те же сырые %%s ---\n"
printf 'ENABLED=1\nPOLICY_NAME=Через ВПН\nPOLICY_EXCLUDE=0"x\n' > "$CONFIG_FILE"
OUT=$(cgi GET /policy/status "" | cgi_body)
assert_eq "policy/status — валидный JSON"  "1"          "$(json_ok_p "$OUT")"
assert_eq "имя политики с пробелом+UTF-8"  "Через ВПН"  "$(jget "$OUT" 'd["name"]')"
assert_eq "exclude с кавычкой экранирован" '0"x'        "$(jget "$OUT" 'd["exclude"]')"

printf 'ENABLED=1\nGAME_WARP_ENABLED=0"x\n' > "$CONFIG_FILE"
OUT=$(cgi GET /warp/status "" | cgi_body)
assert_eq "warp/status — валидный JSON"    "1"  "$(json_ok_p "$OUT")"
assert_eq "warp enabled экранирован"       '0"x' "$(jget "$OUT" 'd["enabled"]')"

OUT=$(cgi GET /debug "" | cgi_body)
assert_eq "debug — валидный JSON"          "1"  "$(json_ok_p "$OUT")"
printf 'ENABLED=1\n' > "$CONFIG_FILE"

printf "\n--- /warp/status: поля движка z2k-warpd; /warp/install|remove: job; /warp/devices ---\n"
# Статус панель читает из status.json движка через z2k-warp.sh status — без проб.
WARP_SCRIPT="$SB/warp-stub.sh"; export WARP_SCRIPT
export WARP_TRANSPORT_ORDERS="$SB/transport.orders"
cat > "$WARP_SCRIPT" <<'WSTUB'
#!/bin/sh
case "$1" in
    status) echo 'installed=1 enabled=1 ready=1 transport=wg endpoint=8.6.112.0:2408 iface=z2ktun0 addr=172.16.0.2 entries=12 devices=2 error= mem=27136 plan=unlimited plan_err=0 license=1 edge_colo=FRA edge_country=DE edge_rtt_ms=28 edge_checked_at=1790337600 edge_selection=foreign' ;;
    license) cat > "$LICENSE_GOT" ;;
    ipset) [ ! -f "$SB/warp-ipset.fail" ] ;;
    migrate) mkdir -p "$WARP_LISTS_DIR"; touch "$WARP_LISTS_DIR/.legacy-aggregate-purged" ;;
    wdtt-sync) echo wdtt-sync >> "$SB/warp-calls" ;;
esac
WSTUB
chmod +x "$WARP_SCRIPT"
printf 'ENABLED=1\nGAME_WARP_ENABLED=1\n' > "$CONFIG_FILE"
OUT=$(cgi GET /warp/status "" | cgi_body)
assert_eq "warp/status — валидный JSON"          "1"               "$(json_ok_p "$OUT")"
assert_eq "warp/status — installed из скрипта"   "true"            "$(jget "$OUT" 'd["installed"]')"
assert_eq "warp/status — ready"                  "true"            "$(jget "$OUT" 'd["ready"]')"
assert_eq "warp/status — transport"              "wg"              "$(jget "$OUT" 'd["transport"]')"
assert_eq "warp/status — endpoint"               "8.6.112.0:2408"  "$(jget "$OUT" 'd["endpoint"]')"
assert_eq "warp/status — страна узла"            "DE"              "$(jget "$OUT" 'd["edge_country"]')"
assert_eq "warp/status — код узла"               "FRA"             "$(jget "$OUT" 'd["edge_colo"]')"
assert_eq "warp/status — задержка узла"          "28"              "$(jget "$OUT" 'd["edge_rtt_ms"]')"
assert_eq "warp/status — отбор зарубежного узла" "foreign"         "$(jget "$OUT" 'd["edge_selection"]')"
assert_eq "warp/status — iface"                  "z2ktun0"         "$(jget "$OUT" 'd["iface"]')"
assert_eq "warp/status — devices"                "2"               "$(jget "$OUT" 'd["devices"]')"
assert_eq "warp/status — error пустой"           ""                "$(jget "$OUT" 'd["error"]')"
assert_eq "warp/status — mem_kb из скрипта"      "27136"           "$(jget "$OUT" 'd["mem_kb"]')"
assert_eq "warp/status — тип аккаунта"            "unlimited"       "$(jget "$OUT" 'd["plan"]')"
assert_eq "warp/status — ключ сохранён"           "true"            "$(jget "$OUT" 'd["license"]')"
assert_eq "warp/status — ошибки привязки нет"     "false"           "$(jget "$OUT" 'd["plan_error"]')"
assert_eq "warp/status — WDTT выключен по умолчанию" "false" "$(jget "$OUT" 'd["wdtt_enabled"]')"


assert_eq "warp/status — выбор транспорта по умолчанию автомат" "auto" "$(jget "$OUT" 'd["transport_mode"]')"
printf 'ENABLED=1\nGAME_WARP_ENABLED=1\nZ2K_WARP_TRANSPORT=h2\n' > "$CONFIG_FILE"
OUT=$(cgi GET /warp/status "" | cgi_body)
assert_eq "warp/status — выбор транспорта из конфига" "h2" "$(jget "$OUT" 'd["transport_mode"]')"

# WDTT setting is a synchronous, narrowly-scoped live apply and accepts only 0/1.
printf 'value=yes\n' > "$SB/wdtt.body"
OUT=$(cgi POST /warp/wdtt "" "$SB/wdtt.body")
assert_contains "warp/wdtt — чужое значение = 400" "400" "$OUT"
printf 'value=1\n' > "$SB/wdtt.body"
OUT=$(cgi POST /warp/wdtt "" "$SB/wdtt.body" | cgi_body)
assert_eq "warp/wdtt — valid JSON" "1" "$(json_ok_p "$OUT")"
assert_eq "warp/wdtt — flag saved" "1" "$(grep '^Z2K_WARP_WDTT=' "$CONFIG_FILE" | cut -d= -f2)"
assert_eq "warp/wdtt — live sync called" "wdtt-sync" "$(tail -n1 "$SB/warp-calls")"
OUT=$(cgi GET /warp/status "" | cgi_body)
assert_eq "warp/status — WDTT status reflects config" "true" "$(jget "$OUT" 'd["wdtt_enabled"]')"
printf 'value=0\n' > "$SB/wdtt.body"
OUT=$(cgi POST /warp/wdtt "" "$SB/wdtt.body" | cgi_body)
assert_eq "warp/wdtt — disable valid JSON" "1" "$(json_ok_p "$OUT")"
assert_eq "warp/wdtt — disable ok" "true:" "$(jget "$OUT" 'd["ok"]'):$(jget "$OUT" 'd.get("error","")')"
assert_eq "warp/wdtt — disable sync called" "wdtt-sync" "$(tail -n1 "$SB/warp-calls")"
assert_eq "warp/wdtt — disable persisted" "0" "$(grep '^Z2K_WARP_WDTT=' "$CONFIG_FILE" | cut -d= -f2)"
printf 'ENABLED=1\nGAME_WARP_ENABLED=1\nZ2K_WARP_TRANSPORT=udp"x\n' > "$CONFIG_FILE"
OUT=$(cgi GET /warp/status "" | cgi_body)
assert_eq "warp/status — мусор в выборе транспорта = автомат" "auto" "$(jget "$OUT" 'd["transport_mode"]')"

# Выбор транспорта: у включённого WARP — задача, у выключенного — только флаг.
printf 'value=bogus\n' > "$SB/tr.body"
OUT=$(cgi POST /warp/transport "" "$SB/tr.body")
assert_contains "warp/transport — чужое значение = 400" "400" "$OUT"
printf 'value=wg\n' > "$SB/tr.body"
printf 'ENABLED=1\nGAME_WARP_ENABLED=1\n' > "$CONFIG_FILE"
OUT=$(cgi POST /warp/transport "" "$SB/tr.body" | cgi_body)
assert_eq "warp/transport — у включённого WARP задача" "1" "$(jget "$OUT" '1 if d.get("job") else 0')"
_jid=$(jget "$OUT" 'd.get("job","")'); JOB_IDS="$JOB_IDS $_jid"
# Дождаться фонового перезапуска перед сменой флага в фикстуре.
_w=0; while [ ! -f "/tmp/z2k-job-$_jid.exit" ] && [ "$_w" -lt 20 ]; do sleep 1; _w=$((_w + 1)); done
printf 'ENABLED=1\nGAME_WARP_ENABLED=0\n' > "$CONFIG_FILE"
OUT=$(cgi POST /warp/transport "" "$SB/tr.body" | cgi_body)
assert_eq "warp/transport — у выключенного без задачи" "0" "$(jget "$OUT" '1 if d.get("job") else 0')"
assert_eq "warp/transport — флаг записан" "1" "$(grep -c '^Z2K_WARP_TRANSPORT=wg$' "$CONFIG_FILE")"

# Более ранний POST от той же страницы пришёл в CGI последним.
for enabled in 0 1; do
    printf 'ENABLED=1\nGAME_WARP_ENABLED=%s\n' "$enabled" > "$CONFIG_FILE"
    printf 'client=page%s&seq=11&value=h2' "$enabled" > "$SB/tr.body"
    OUT=$(cgi POST /warp/transport "" "$SB/tr.body" | cgi_body)
    assert_eq "WARP=$enabled: команда принята" true "$(jget "$OUT" 'd["ok"]')"
    _jid=$(jget "$OUT" 'd.get("job","")')
    assert_eq "WARP=$enabled: задание только у включённого" "$enabled" "$([ -n "$_jid" ] && echo 1 || echo 0)"
    if [ -n "$_jid" ]; then
        JOB_IDS="$JOB_IDS $_jid"
        _w=0; while [ ! -f "/tmp/z2k-job-$_jid.exit" ] && [ "$_w" -lt 20 ]; do sleep 1; _w=$((_w + 1)); done
    fi
    for seq in 9 11; do
        printf 'client=page%s&seq=%s&value=wg' "$enabled" "$seq" > "$SB/tr.body"
        OUT=$(cgi POST /warp/transport "" "$SB/tr.body" | cgi_body)
        assert_eq "WARP=$enabled: запоздалый или повторный POST $seq без задачи" true \
            "$(jget "$OUT" 'd.get("superseded",False) and "job" not in d')"
        assert_eq "WARP=$enabled: сохранён последний выбор" 1 "$(grep -c '^Z2K_WARP_TRANSPORT=h2$' "$CONFIG_FILE")"
    done
done
printf 'GAME_WARP_ENABLED=0\n' > "$CONFIG_FILE"
printf 'client=other&seq=1&value=auto' > "$SB/tr.body"
OUT=$(cgi POST /warp/transport "" "$SB/tr.body" | cgi_body)
assert_eq "другая вкладка имеет независимую нумерацию" 1 "$(grep -c '^Z2K_WARP_TRANSPORT=auto$' "$CONFIG_FILE")"
for params in 'client=x' 'seq=5' 'client=x&seq=0' 'client=x&seq=-4' 'client=../x&seq=1' 'client=x&seq=1000000000000000000'; do
    printf 'value=wg&%s' "$params" > "$SB/tr.body"
    assert_contains "некорректная версия $params" "400 Bad Request" "$(cgi POST /warp/transport "" "$SB/tr.body")"
done
assert_eq "плохой запрос не меняет выбор" 1 "$(grep -c '^Z2K_WARP_TRANSPORT=auto$' "$CONFIG_FILE")"

# При ошибке публикации номера запроса конфиг не должен измениться.
cat >> "$STUBDIR/actions.sh" <<'ORDER'
mv() {
    if [ "${3:-}" = "$WARP_TRANSPORT_ORDERS" ]; then return 1; fi
    command mv "$@"
}
ORDER
printf 'client=other&seq=2&value=wg' > "$SB/tr.body"
assert_contains "ошибка публикации номера" "500 Internal Server Error" "$(cgi_stub POST /warp/transport "" "$SB/tr.body")"
assert_eq "при отказе номер и выбор остались прежними" "other 1 auto" \
    "$(head -1 "$WARP_TRANSPORT_ORDERS") $(sed -n 's/^Z2K_WARP_TRANSPORT=//p' "$CONFIG_FILE")"

# Ключ WARP+: форма проверяется до файла и задачи; ключ не попадает ни в
# строку команды задачи, ни в её лог, а временный файл удаляется.
printf 'key=bad%%22key\n' > "$SB/lic.body"
OUT=$(cgi POST /warp/license "" "$SB/lic.body")
assert_contains "warp/license — чужие символы = 400" "400" "$OUT"
printf 'key=short\n' > "$SB/lic.body"
OUT=$(cgi POST /warp/license "" "$SB/lic.body")
assert_contains "warp/license — короткий ключ = 400" "400" "$OUT"
LICENSE_GOT="$SB/license.got"; export LICENSE_GOT
rm -f "$SB/license.got"
printf 'key=AbC12345-dEf67890-GhI13579\n' > "$SB/lic.body"
OUT=$(cgi POST /warp/license "" "$SB/lic.body" | cgi_body)
assert_eq "warp/license — задача" "1" "$(jget "$OUT" '1 if d.get("job") else 0')"
_jid=$(jget "$OUT" 'd.get("job","")'); JOB_IDS="$JOB_IDS $_jid"
_w=0; while [ ! -f "/tmp/z2k-job-$_jid.exit" ] && [ "$_w" -lt 20 ]; do sleep 1; _w=$((_w + 1)); done
assert_eq "warp/license — ключ дошёл до скрипта через stdin" "AbC12345-dEf67890-GhI13579" "$(head -n1 "$SB/license.got" 2>/dev/null)"
assert_eq "warp/license — в логе задачи ключа нет" "0" "$(grep -c 'AbC12345' "/tmp/z2k-job-$_jid.log")"
assert_eq "warp/license — временный файл удалён" "0" "$(ls /tmp/z2k-warp-license.* 2>/dev/null | wc -l | tr -d ' ')"
printf 'ENABLED=1\nGAME_WARP_ENABLED=1\n' > "$CONFIG_FILE"

OUT=$(cgi POST /warp/install "" | cgi_body)
assert_eq "warp/install — валидный JSON с job" "1" "$(jget "$OUT" '1 if d.get("job") else 0')"
OUT=$(cgi POST /warp/remove "" | cgi_body)
assert_eq "warp/remove — валидный JSON с job"  "1" "$(jget "$OUT" '1 if d.get("job") else 0')"

printf '192.168.1.5\nzz\nAA:BB:CC:DD:EE:FF\n11-22-33-44-55-66\n999.1.1.1\n' > "$SB/devices.body"
OUT=$(cgi POST /warp/devices/save "" "$SB/devices.body" | cgi_body)
assert_eq "warp/devices/save — валидный JSON"  "1" "$(json_ok_p "$OUT")"
assert_eq "warp/devices/save — entries=3"      "3" "$(jget "$OUT" 'd["entries"]')"
assert_eq "warp/devices/save — dropped=2"      "2" "$(jget "$OUT" 'd["dropped"]')"
assert_eq "devices.txt — три строки"           "3" "$(wc -l < "$WARP_LISTS_DIR/devices.txt" | tr -d ' ')"
assert_eq "devices.txt — MAC нормализован"     "aa:bb:cc:dd:ee:ff" "$(sed -n 2p "$WARP_LISTS_DIR/devices.txt")"
OUT=$(cgi GET /warp/devices "")
assert_eq "warp/devices — text/plain"          "1" "$(printf '%s' "$OUT" | grep -c 'Content-Type: text/plain')"
assert_eq "warp/devices — отдаёт сохранённое"  "1" "$(printf '%s' "$OUT" | grep -c '^11:22:33:44:55:66$')"

# Соседи из Keenetic: стаб ndmc отдаёт формат `show ip hotspot`.
cat > "$SB/ndmc-stub" <<'NSTUB'
#!/bin/sh
printf '                  mac: 6c:15:db:10:cc:7a\n                   ip: 10.1.30.147\n             hostname: LGwebOSTV\n                 name: Телевизор "LG"\n            interface: \n                     name: Guest\n           registered: yes\n               active: yes\n'
printf '                  mac: AA:BB:CC:DD:EE:FF\n                   ip: 192.168.1.77\n             hostname: PS5-xyz\n                 name: aa:bb:cc:dd:ee:ff - Home network - 2026-01-24\n            interface: \n                     name: Home\n           registered: no\n               active: no\n'
# Устройство НЕ В СЕТИ: ip и сегмент пусты — ровно это Марк увидел на панели
# (имя стояло на месте адреса, а на месте имени и сегмента — нули). Причина не
# косметическая: таб входит в число IFS-ПРОБЕЛЬНЫХ символов, поэтому `read`
# схлопывает два подряд идущих таба в один разделитель, и все поля после
# пустого съезжают влево. У офлайн-устройства пустых полей ДВА.
printf '                  mac: de:ad:be:ef:00:01\n                   ip: 0.0.0.0\n             hostname: \n                 name: Jellyfin\n           registered: yes\n               active: no\n'
NSTUB
chmod +x "$SB/ndmc-stub"; WARP_NDMC="$SB/ndmc-stub"; export WARP_NDMC
OUT=$(cgi GET /warp/neighbors "" | cgi_body)
assert_eq "warp/neighbors — валидный JSON"      "1" "$(json_ok_p "$OUT")"
assert_eq "warp/neighbors — три устройства"     "3" "$(jget "$OUT" 'len(d["devices"])')"
_off='[x for x in d["devices"] if x["mac"]=="de:ad:be:ef:00:01"][0]'
assert_eq "офлайн: имя на месте имени"          "Jellyfin" "$(jget "$OUT" "${_off}[\"label\"]")"
assert_eq "офлайн: адрес пуст, а не имя"        "" "$(jget "$OUT" "${_off}[\"ip\"]")"
assert_eq "офлайн: сегмент пуст, а не ноль"     "" "$(jget "$OUT" "${_off}[\"net\"]")"
assert_eq "офлайн: active=false"                "false" "$(jget "$OUT" "${_off}[\"active\"]")"
assert_eq "офлайн: on=false"                    "false" "$(jget "$OUT" "${_off}[\"on\"]")"
assert_eq "warp/neighbors — имя из Keenetic без кавычек" "Телевизор LG" "$(jget "$OUT" '[x for x in d["devices"] if x["mac"]=="6c:15:db:10:cc:7a"][0]["label"]')"
assert_eq "warp/neighbors — hostname вместо авто-имени Keenetic" "PS5-xyz" "$(jget "$OUT" '[x for x in d["devices"] if x["mac"]=="aa:bb:cc:dd:ee:ff"][0]["label"]')"
assert_eq "warp/neighbors — on по devices.txt"  "true" "$(jget "$OUT" '[x for x in d["devices"] if x["mac"]=="aa:bb:cc:dd:ee:ff"][0]["on"]')"
assert_eq "warp/neighbors — сеть"               "Guest" "$(jget "$OUT" 'd["devices"][0]["net"]')"
assert_eq "warp/neighbors — активные первыми"   "6c:15:db:10:cc:7a" "$(jget "$OUT" 'd["devices"][0]["mac"]')"
printf 'mac=6c:15:db:10:cc:7a&value=1\n' > "$SB/tg.body"
OUT=$(cgi POST /warp/devices/toggle "" "$SB/tg.body" | cgi_body)
assert_eq "warp/devices/toggle on — ok"        "true" "$(jget "$OUT" 'd["ok"]')"
assert_eq "devices.txt — MAC добавлен"         "1" "$(grep -c '^6c:15:db:10:cc:7a$' "$WARP_LISTS_DIR/devices.txt")"
printf 'mac=AA-BB-CC-DD-EE-FF&value=0\n' > "$SB/tg.body"
OUT=$(cgi POST /warp/devices/toggle "" "$SB/tg.body" | cgi_body)
assert_eq "warp/devices/toggle off — ok"       "true" "$(jget "$OUT" 'd["ok"]')"
assert_eq "devices.txt — MAC убран"            "0" "$(grep -c 'aa:bb:cc:dd:ee:ff' "$WARP_LISTS_DIR/devices.txt")"
assert_eq "devices.txt — ручная строка цела"   "1" "$(grep -c '^192.168.1.5$' "$WARP_LISTS_DIR/devices.txt")"
OUT=$(cgi GET /warp/lists "" | cgi_body)
assert_eq "warp/lists — devices.txt не показывается как список адресов" "0" "$(jget "$OUT" 'len([l for l in d["lists"] if l["name"]=="devices"])')"
printf '1.2.3.4\n' > "$SB/dev.body"
OUT=$(cgi POST /warp/list/save "name=devices&mode=create" "$SB/dev.body" | cgi_body)
assert_eq "warp/list/save — имя devices зарезервировано" "false" "$(jget "$OUT" 'd["ok"]')"
printf 'mac=zz&value=1\n' > "$SB/tg.body"
OUT=$(cgi POST /warp/devices/toggle "" "$SB/tg.body" | cgi_body)
assert_eq "warp/devices/toggle bad mac — ok:false" "false" "$(jget "$OUT" 'd["ok"]')"
# Failed live apply must not acknowledge a setting the router did not apply.
printf 'ENABLED=1\nGAME_WARP_ENABLED=1\n' > "$CONFIG_FILE"
cp "$WARP_LISTS_DIR/devices.txt" "$SB/devices-before-failure"
touch "$SB/warp-ipset.fail"
cp "$SCRIPT_DIR/files/z2k-warp-list-filter.awk" "$ZAPRET2_DIR/"
printf '8.8.8.8\n' > "$SB/routes"
RAW=$(cgi POST /warp/list/save "name=custom&mode=create" "$SB/routes")
assert_contains "сохранённый список не выдаётся за применённый" "500 Internal Server Error" "$RAW"
assert_eq "данные сохранены для повтора" "8.8.8.8" "$(cat "$WARP_LISTS_DIR/custom.txt")"
printf 'name=custom&value=0' > "$SB/off"
RAW=$(cgi POST /warp/list/toggle "" "$SB/off")
assert_contains "ошибка применения переключателя" "500 Internal Server Error" "$RAW"
assert_contains "выбор записан до ошибки применения" '"saved":true,"applied":false' "$RAW"
mkdir -p "$WARP_LISTS_DIR/games"
cp "$SB/routes" "$WARP_LISTS_DIR/games/Steam.txt"
printf 'name=Steam&value=1' > "$SB/game-on"
RAW=$(cgi POST /warp/games/toggle "" "$SB/game-on")
assert_contains "игра сохранена при ошибке применения" '"saved":true,"applied":false' "$RAW"
assert_eq "игра осталась включена" Steam "$(cat "$WARP_LISTS_DIR/.enabled")"
RAW=$(cgi POST /warp/exclude/save "" "$SB/routes")
assert_contains "ошибка применения исключений, а не разбора" "500 Internal Server Error" "$RAW"
assert_contains "исключения сохранены" '"saved":true,"applied":false' "$RAW"
assert_eq "файл исключений опубликован" "8.8.8.8" "$(cat "$WARP_LISTS_DIR/exclude.txt")"
RAW=$(cgi POST /warp/list/delete "" "$SB/off")
assert_contains "ошибка применения удаления" "500 Internal Server Error" "$RAW"
printf 'mac=aa:bb:cc:dd:ee:ff&value=1\n' > "$SB/tg.body"
OUT=$(cgi POST /warp/devices/toggle "" "$SB/tg.body" | cgi_body)
assert_eq "warp/devices/toggle apply failure reported" "false" "$(jget "$OUT" 'd["ok"]')"
assert_eq "warp/devices/toggle failure restores selection" "0" "$(cmp -s "$WARP_LISTS_DIR/devices.txt" "$SB/devices-before-failure"; echo $?)"
printf '192.168.1.111\n' > "$SB/dev.body"
OUT=$(cgi POST /warp/devices/save "" "$SB/dev.body" | cgi_body)
assert_eq "warp/devices/save apply failure reported" "false" "$(jget "$OUT" 'd["ok"]')"
assert_eq "warp/devices/save failure restores selection" "0" "$(cmp -s "$WARP_LISTS_DIR/devices.txt" "$SB/devices-before-failure"; echo $?)"
rm -f "$SB/warp-ipset.fail"
unset WARP_NDMC
printf 'ENABLED=1\n' > "$CONFIG_FILE"

printf "\n--- /state: битое 4-е поле не роняет весь ответ ---\n"
# ts печатается ЧИСЛОМ без кавычек. Обрыв записи в state.tsv оставлял там
# мусор, и невалидным становился ВЕСЬ ответ — таблица пустела целиком.
printf '# hdr\n' > "$STATE_FILE"
printf 'rkn_tcp\tgood.example\t3\t1754000000\tauto\n'      >> "$STATE_FILE"
printf 'rkn_tcp\ttorn.example\t2\t17540abc\tauto\n'        >> "$STATE_FILE"
printf 'rkn_tcp\tinj.example\t1\t1,"x":1\tfrozen\n'        >> "$STATE_FILE"
printf 'rkn_tcp\tempty.example\t1\t\tauto\n'               >> "$STATE_FILE"
# Одних цифр мало: JSON запрещает ведущий ноль, и 0123456789 из битой записи
# делает неразбираемым ВЕСЬ ответ ровно так же, как буквы в поле.
printf 'rkn_tcp\tzero.example\t1\t0123456789\tauto\n'      >> "$STATE_FILE"
OUT=$(cgi GET /state "" | cgi_body)
assert_eq "state — валидный JSON"              "1" "$(json_ok_p "$OUT")"
assert_eq "все 5 строк на месте"               "5" "$(jget "$OUT" 'len(d["entries"])')"
assert_eq "целая строка сохранила ts"          "1754000000" "$(jget "$OUT" '[e for e in d["entries"] if e["host"]=="good.example"][0]["ts"]')"
assert_eq "битый ts обнулён"                   "0" "$(jget "$OUT" '[e for e in d["entries"] if e["host"]=="torn.example"][0]["ts"]')"
assert_eq "инъекция структуры не прошла"       "0" "$(jget "$OUT" '[e for e in d["entries"] if e["host"]=="inj.example"][0]["ts"]')"
assert_eq "ведущий ноль в ts срезан"           "123456789" "$(jget "$OUT" '[e for e in d["entries"] if e["host"]=="zero.example"][0]["ts"]')"
assert_eq "лишних ключей не появилось"         "0" "$(jget "$OUT" 'sum(1 for e in d["entries"] if "x" in e)')"
rm -f "$STATE_FILE"

printf 'yt_tcp\tyoutube.com|4\t12\t123\tfrozen\n' > "$STATE_FILE"
OUT=$(cgi GET /state "" | cgi_body)
mkdir -p "$ZAPRET2_DIR/state"
printf 'yt_tcp youtube.com|4 12 123 320 2026350 2 1520\n' > "$ZAPRET2_DIR/state/media-night.tsv"
for route in /status /diag/media; do
    data=$(cgi GET "$route" "" | cgi_body)
    assert_contains "warning on $route" "youtube.com · IPv4 · TCP · №12" "$(jget "$data" 'd["mediaWarnings"]')"
done
export Z2K_MEDIA_ROOT="$SB/media"
mkdir "$Z2K_MEDIA_ROOT"
echo $$ > "$Z2K_MEDIA_ROOT/pid"
start=$(( $(date +%s) - 60 ))
printf 'site 0 100 %s\npreview 50 100 %s\nvideo 0 100 %s\nvideo-v6 0 100 %s\n' "$start" "$start" "$start" "$start" > "$Z2K_MEDIA_ROOT/plan"
for sample in "site 1 41 0 42 41:41" "site 1 41 1 45 41:43" "site 1 41 2 50 41:47" "site 1 41 apply:49" "preview 0 41 check:50" "preview 1 41 0 3 1:51" "preview 1 41 apply:99" "video 2 41 3 50 41:51" "video 1 41 apply:53" "video-v6 1 41 apply:53" "waiting-tcp16:-1"; do
    echo "${sample%:*}" > "$Z2K_MEDIA_ROOT/progress"
    data=$(cgi GET /diag/media "" | cgi_body)
    assert_eq "overall progress $sample" "${sample##*:}" "$(jget "$data" 'd.get("percent",-1)')"
    case "$sample" in
        preview*) assert_eq "ETA after first group" "true" "$(jget "$data" 'd["remaining"]>=0')" ;;
        *) assert_eq "no early ETA" "true" "$(jget "$data" '"remaining" not in d')" ;;
    esac
done
unset Z2K_MEDIA_ROOT
rm -f "$ZAPRET2_DIR/state/media-night.tsv"
assert_eq "media lock visible" "frozen" "$(jget "$OUT" 'd["entries"][0]["mode"]')"
rm -f "$STATE_FILE"

printf "\n--- /job: незнакомый id терминален (done:true) ---\n"
# С done:false поллер панели крутится вечно и не отпускает глобальный UI-lock.
OUT=$(cgi GET /job "id=190000000000" | cgi_body)
assert_eq "job — валидный JSON"     "1"       "$(json_ok_p "$OUT")"
assert_eq "status=unknown"          "unknown" "$(jget "$OUT" 'd["status"]')"
assert_eq "done=true"               "true"    "$(jget "$OUT" 'd["done"]')"
assert_eq "exit=null"               "null"    "$(jget "$OUT" 'd["exit"]')"
assert_eq "log пустой"              ""        "$(jget "$OUT" 'd["log"]')"

printf "\n--- /whitelist/import: потолок размера ---\n"
# Список засеян намеренно: whitelist_import сверяет новое со старым одной
# awk-программой на NR==FNR, а при ПУСТОМ первом файле это условие истинно и
# для второго — импорт в пустой whitelist не добавляет ничего. Баг в
# actions.sh, к пути чтения тела отношения не имеет.
printf 'seed.example\n' > "$WHITELIST_FILE"
printf 'good-one.example\nGOOD-TWO.example\n' > "$BODYF"
OUT=$(cgi POST /whitelist/import "" "$BODYF" | cgi_body)
assert_eq "импорт добавил 2 домена" "2" "$(jget "$OUT" 'd["added"]')"
# Гейт на CONTENT_LENGTH срабатывает ДО чтения тела — 3 МБ файла для этого
# создавать не нужно, проверяется ровно тот заголовок, который его включает.
RAW=$(cgi POST /whitelist/import "" "$BODYF" "3000000")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_contains "тело >2 МБ -> 413"        "Status: 413" "$(printf '%s\n' "$RAW" | cgi_status)"
assert_eq       "отказ — валидный JSON"    "1" "$(json_ok_p "$OUT")"
assert_eq       "список не тронут"         "3" "$(grep -c . "$WHITELIST_FILE")"

printf "\n--- /policy/save: денилист вместо чарсета, имя мимо eval ---\n"
# Гейт обязан совпадать с policy_save в actions.sh: имена политик Keenetic
# человек пишет по-русски и с пробелами. Безопасность держится не на чарсете,
# а на том, что в eval-строку уходит литеральный $Z2K_POLICY_NAME — это
# проверяется E2E ниже («eval не выполнил имя как код», «без glob и фона»),
# а не грепом по тексту api.sh.

policy_post() { # policy_post <urlencoded-name>
    printf 'name=%s&exclude=0' "$1" > "$BODYF"
    cgi POST /policy/save "" "$BODYF" | cgi_body
}
urlenc() { # urlenc <строка> -> %XX для КАЖДОГО байта (form_value декодирует %XX)
    # Через z2k_pct_bytes: busybox od не знает ни -A, ни -t, ни -v.
    printf '%s' "$1" | z2k_pct_bytes
}
job_wait() { # job_wait <id> — ждём появления .exit, не дольше 10 с
    _w=0
    while [ "$_w" -lt 10 ]; do
        [ -f "/tmp/z2k-job-$1.exit" ] && return 0
        _w=$((_w + 1)); sleep 1
    done
    return 1
}
# a%27b — апостроф: set_flag пишет значение в одинарных кавычках и экранирует
# его как '\'', а safe_config_read обратно не разворачивает — имя портится
# навсегда при первой перегенерации конфига.
# a%7Cb — вертикальная черта: policy_status отдаёт name=%s|exclude=%s|exists=%s,
# и на чтении назад имя режется по разделителю.
for _bad in 'a%22b' 'a%60b' 'a%3Bb' 'a%24%28id%29b' 'a%5Cb' 'a%0Ab' 'a%27b' 'a%7Cb'; do
    OUT=$(policy_post "$_bad")
    assert_eq "отклонено имя '$_bad'" "false" "$(jget "$OUT" 'd["ok"]')"
done
OUT=$(policy_post "aaaa%20aaaa%20aaaa%20aaaa%20aaaa%20aaaa%20aaaa%20aaaa%20a")
assert_eq "отклонено имя длиннее 32" "false" "$(jget "$OUT" 'd["ok"]')"

# «Через ВПН» — ровно то имя, ради которого policy_save перевели на денилист.
OUT=$(policy_post "%D0%A7%D0%B5%D1%80%D0%B5%D0%B7%20%D0%92%D0%9F%D0%9D")
assert_eq "имя с пробелом и кириллицей принято" "true" "$(jget "$OUT" 'd["ok"]')"
JOB=$(jget "$OUT" 'd["job"]'); JOB_IDS="$JOB_IDS $JOB"
job_wait "$JOB"
assert_eq "задача завершилась"                "1" "$([ -f "/tmp/z2k-job-$JOB.exit" ] && echo 1 || echo 0)"
assert_eq "имя доехало до конфига целиком"    "1" "$(grep -c 'POLICY_NAME=.*Через ВПН' "$CONFIG_FILE")"
assert_eq "eval не выполнил имя как код"      "0" "$(grep -c 'POLICY_NAME=$' "$CONFIG_FILE")"

# Глоб и управляющие операторы шелла денилист пропускает — и обязан пропускать:
# внутри eval значение раскрывается из переменной, а не парсится как код.
printf 'ENABLED=1\n' > "$CONFIG_FILE"
OUT=$(policy_post "a%20%26%20b%20%2A")
assert_eq "имя с & и * принято"  "true" "$(jget "$OUT" 'd["ok"]')"
JOB=$(jget "$OUT" 'd["job"]'); JOB_IDS="$JOB_IDS $JOB"
job_wait "$JOB"
assert_eq "имя записано дословно, без glob и фона" "1" \
    "$(grep -c 'POLICY_NAME=.*a & b \*' "$CONFIG_FILE")"

# Потолок длины — в СИМВОЛАХ, а не в байтах. Форма в панели ограничена
# maxlength="32", а ${#name} на ash/dash считает байты: «Домашняя политика» —
# это 17 символов и 33 байта, то есть сервер отбивал 400 ровно тот класс имён,
# ради которого гейт и переписывали на денилист.
#
# Проверяется вердикт МАРШРУТА (400 или задача), а не содержимое конфига:
# записью занимается policy_save в actions.sh, и её собственный потолок длины
# живёт отдельно — сюда его состояние подмешивать нельзя, иначе сюита меряет
# соседний файл.
printf 'ENABLED=1\n' > "$CONFIG_FILE"
RAW=$(printf 'name=%s&exclude=0' "$(urlenc 'Домашняя политика')" > "$BODYF"; cgi POST /policy/save "" "$BODYF")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq "кириллическое имя в 17 символов (33 байта) принято" "true" "$(jget "$OUT" 'd["ok"]')"
assert_eq "оно же: не 400 от маршрута" "Status: 200 OK" "$(printf '%s\n' "$RAW" | cgi_status)"
JOB=$(jget "$OUT" 'd["job"]'); JOB_IDS="$JOB_IDS $JOB"
job_wait "$JOB"

_i=0; NAME32=""
while [ "$_i" -lt 32 ]; do NAME32="${NAME32}я"; _i=$((_i + 1)); done
OUT=$(policy_post "$(urlenc "$NAME32")")
assert_eq "кириллическое имя ровно в 32 символа принято" "true" "$(jget "$OUT" 'd["ok"]')"
JOB=$(jget "$OUT" 'd["job"]'); JOB_IDS="$JOB_IDS $JOB"
job_wait "$JOB"

OUT=$(policy_post "$(urlenc "${NAME32}я")")
assert_eq "кириллическое имя в 33 символа отклонено" "false" "$(jget "$OUT" 'd["ok"]')"

printf "\n--- /update/history: контракт отдачи истории версий ---\n"
cat > "$AU_MANIFEST_CACHE" <<'MAN'
{
  "current": "p-2",
  "history": [
    {"v": "p-1", "type": "patch", "ts": "2026-09-01T12:00:00Z", "desc": "first", "changed_files": ["a.txt"], "steps": []},
    {"v": "p-2", "type": "patch", "ts": "2026-09-02T12:00:00Z", "desc": "second", "changed_files": ["b.txt"], "steps": []}
  ]
}
MAN
RAW=$(cgi GET /update/history "")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq "update/history: 200 OK" "Status: 200 OK" "$(printf '%s\n' "$RAW" | cgi_status)"
assert_eq "update/history: Content-Type JSON" "application/json;" "$(printf '%s\n' "$RAW" | cgi_ctype)"
assert_eq "update/history: тело — валидный JSON" "1" "$(json_ok_p "$OUT")"
assert_eq "update/history: ok=true" "true" "$(jget "$OUT" 'd["ok"]')"
assert_eq "update/history: total=2" "2" "$(jget "$OUT" 'd["total"]')"
assert_eq "update/history: newest first (v=p-2)" "p-2" "$(jget "$OUT" 'd["history"][0]["v"]')"
assert_eq "update/history: changed_files вырезано" "null" "$(jget "$OUT" 'd["history"][0].get("changed_files")')"
assert_eq "update/history: steps вырезано" "null" "$(jget "$OUT" 'd["history"][0].get("steps")')"

# Пагинация: ?offset=1&limit=1 возвращает ровно одну вторую запись
RAW=$(cgi GET /update/history "offset=1&limit=1")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq "update/history: offset=1&limit=1 длина 1" "1" "$(jget "$OUT" 'len(d["history"])')"
assert_eq "update/history: offset=1&limit=1 вторая запись (v=p-1)" "p-1" "$(jget "$OUT" 'd["history"][0]["v"]')"

# Клэмп: нечисловой offset -> 0, завышенный limit -> 100
RAW=$(cgi GET /update/history "offset=abc&limit=99999")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq "update/history: clamp ok=true" "true" "$(jget "$OUT" 'd["ok"]')"
assert_eq "update/history: clamp отдал все записи" "2" "$(jget "$OUT" 'len(d["history"])')"

# Пустой манифест: total=0, history=[]
rm -f "$AU_MANIFEST_CACHE"
printf '{}\n' > "$ZAPRET2_DIR/UPDATES.json"
OUT=$(cgi GET /update/history "" | cgi_body)
assert_eq "update/history без кэша: ok=true" "true" "$(jget "$OUT" 'd["ok"]')"
assert_eq "update/history без кэша: total=0" "0" "$(jget "$OUT" 'd["total"]')"
assert_eq "update/history без кэша: history=[]" "0" "$(jget "$OUT" 'len(d["history"])')"

printf "\n--- /auth/session-ttl: настройка срока веб-сессии ---\n"
RAW=$(cgi_stub GET /auth/session-ttl "" "")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq "срок сессии по умолчанию — 24 часа" "86400" "$(jget "$OUT" 'd["seconds"]')"
BODYF="$SB/session-ttl-body.txt"; printf 'seconds=604800' > "$BODYF"
RAW=$(cgi_stub POST /auth/session-ttl "" "$BODYF")
OUT=$(printf '%s\n' "$RAW" | cgi_body)
assert_eq "настройка срока сохраняется" "Status: 200 OK" "$(printf '%s\n' "$RAW" | cgi_status)"
assert_eq "семь дней подтверждены сервером" "604800" "$(jget "$OUT" 'd["seconds"]')"
assert_eq "срок переживает следующий CGI-запрос" "604800" "$(cat "$Z2K_PANEL_SESS_TTL_FILE")"
printf 'seconds=600' > "$BODYF"
RAW=$(cgi_stub POST /auth/session-ttl "" "$BODYF")
assert_eq "произвольный срок отвергается" "Status: 400 Bad Request" "$(printf '%s\n' "$RAW" | cgi_status)"
assert_eq "отказ не меняет сохранённый срок" "604800" "$(cat "$Z2K_PANEL_SESS_TTL_FILE")"

printf "\n--- removed experimental strategy endpoints ---\n"
for method in GET POST; do
    RAW=$(cgi_stub "$method" /strategy/unique-set "" "")
    assert_eq "unique-set $method is unavailable" "Status: 404 Not Found" "$(printf '%s\n' "$RAW" | cgi_status)"
done
RAW=$(cgi_stub POST /strategy/pools/reset-all "" "")
assert_eq "experimental reset-all is unavailable" "Status: 404 Not Found" "$(printf '%s\n' "$RAW" | cgi_status)"

printf "\n--- form_value / json_escape (вырезаны из api.sh) ---\n"
# api.sh — не библиотека: source запускает диспетчер и завершает процесс.
# Поэтому две чистые функции вырезаем из НЕГО ЖЕ (не копия, не переписывание)
# и зовём напрямую.
LIBF="$SB/apilib.sh"
awk '/^form_value/,/^\}$/'  "$SCRIPT_DIR/webpanel/cgi/api.sh" >  "$LIBF"
awk '/^json_escape/,/^\}$/' "$SCRIPT_DIR/webpanel/cgi/api.sh" >> "$LIBF"
assert_eq "обе функции вырезались" "1" "$(grep -c '^json_escape() {' "$LIBF")"

# Цель для глоба именуется как ЦЕЛАЯ пара: раскрывается весь токен "v=...",
# поэтому файл, не начинающийся с "v=", ничего бы не поймал.
: > "$SB/v=ab"
fv() { # fv <query> <key>
    ( cd "$SB" && "$SH_UT" -c '. "$0"; form_value "$1" "$2"' "$LIBF" "$1" "$2" < /dev/null )
}
# Декодирование РОВНО один раз: замена внутри $0 перезапускала match() с начала
# строки, то есть декодировала уже раскодированное (%2541 -> %41 -> A).
assert_eq "%XX декодируется один раз"    '%41'      "$(fv 'v=%2541' v)"
assert_eq "плюс -> пробел"               'a b'      "$(fv 'v=a+b' v)"
assert_eq "суффикс адресного семейства"  'host|6'   "$(fv 'v=host%7C6' v)"
assert_eq "нет раскрытия по каталогу"    '*'          "$(fv 'v=*' v)"
assert_eq "квадратные скобки не глоб"    '[a-z][a-z]' "$(fv 'v=[a-z][a-z]' v)"
assert_eq "ключа нет — пусто"            ''         "$(fv 'other=1' v)"
assert_eq "вторая пара находится"        '7'        "$(fv 'a=1&v=7&b=2' v)"

# Промах по ord[] сравнивался с 32 как ноль и печатал \u0000: на multibyte-aware
# awk так терялась кириллица в diag-выводе и job-логах.
ESC=$(printf 'привет\tмир\n' | "$SH_UT" -c '. "$0"; json_escape' "$LIBF")
assert_contains     "кириллица прошла как есть" "привет" "$ESC"
assert_not_contains "нет \u0000 в выводе"       '\u0000' "$ESC"
assert_contains     "таб экранирован"           '\t'     "$ESC"
ESC=$(printf 'a\001b"c\\d\n' | "$SH_UT" -c '. "$0"; json_escape' "$LIBF")
assert_contains     "управляющий байт всё ещё escape" '\u0001' "$ESC"
assert_contains     "кавычка экранирована"            '\"'      "$ESC"
assert_contains     "слэш экранирован"                '\\'      "$ESC"

printf "\nPASSED: %d\nFAILED: %d\nSKIPPED: %d\n" "$TESTS_PASSED" "$TESTS_FAILED" "$TESTS_SKIPPED"
[ "$TESTS_FAILED" -eq 0 ] || exit 1
exit 0
