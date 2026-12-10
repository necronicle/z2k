#!/bin/sh
# tests/test_cleanup_removes_dns_pins.sh
#
# Деинсталлятор обязан снимать ВСЕ статические DNS-записи, которые мы ставили.
#
# ЗАЧЕМ. До 19.08.2026 z2k_cleanup.sh снимал только семь rutracker-пинов,
# перечисленных руками. Instagram, WhatsApp и 4pda оставались висеть навсегда:
# человек сносит z2k, а роутер продолжает резолвить эти домены в прошитые нами
# адреса. Через недели адреса протухают, и у него ломается то, что без z2k
# работало бы нормально — причём причину найти неоткуда. Плюс у Keenetic
# потолок 256 статических записей, и его уже однажды съели пинами Discord.
#
# ГЛАВНОЕ ТРЕБОВАНИЕ — НЕ ДУБЛИРОВАТЬ СПИСОК. Он должен читаться из HOSTS
# в z2k-insta-ip-refresh.sh, то есть оттуда же, откуда берётся при установке.
# Список, набранный во втором месте руками, отстаёт: 4pda добавили 19.08, и в
# удаление он не попал бы. Этот тест сторожит именно связь, а не перечень.

DIR="$(cd "$(dirname "$0")/.." && pwd)"
CLEANUP="$DIR/z2k_cleanup.sh"
REFRESH="$DIR/files/z2k-insta-ip-refresh.sh"
# Путей удаления ДВА, и забыть один — ровно то, что уже случилось: сначала
# починили аварийную дочистку, а обычное удаление из меню осталось прежним.
INSTALL="$DIR/lib/install.sh"
UTILS="$DIR/lib/utils.sh"
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "[PASS] $1"; }
bad() { FAIL=$((FAIL + 1)); echo "[FAIL] $1"; }

for f in "$CLEANUP" "$REFRESH" "$INSTALL" "$UTILS"; do
    [ -f "$f" ] || { echo "нет $f"; exit 1; }
done

# --- 1. Список берётся из скрипта обновления, а не набран заново -------------
if grep -q 'z2k-insta-ip-refresh.sh' "$CLEANUP"; then
    ok "деинсталлятор читает список доменов из скрипта обновления"
else
    bad "список доменов не связан с z2k-insta-ip-refresh.sh — отстанет при добавлении нового"
fi

# --- 2. Снимаются пины всех имён из HOSTS, которыми владеет резолвер ---------
# Прогоняем настоящий блок удаления с подставным ndmc: он отдаёт running-config
# со всеми доменами и записывает, что у него просили удалить.
all_hosts=$(grep -m1 '^HOSTS=' "$REFRESH" | sed 's/HOSTS=//; s/"//g')
hosts=$(printf '%s\n' $all_hosts | awk '$0 !~ /^(static|mmg|pps)\.whatsapp\.net$/')
[ -n "$hosts" ] || { bad "не разобрал HOSTS"; echo; echo "PASSED: $PASS"; echo "FAILED: $FAIL"; exit 1; }

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/opt"
cp "$REFRESH" "$tmp/opt/z2k-insta-ip-refresh.sh"

# Подставной ndmc: на show отдаёт по две записи на домен плюс чужие,
# на "no ip host" — пишет строку в журнал и отвечает успехом.
{
    echo '#!/bin/sh'
    echo 'case "$2" in'
    echo '  "show running-config")'
    for h in $all_hosts; do
        echo "    echo 'ip host $h 1.2.3.4'"
        echo "    echo 'ip host $h 5.6.7.8'"
    done
    # VPS WhatsApp names may also contain user-owned addresses.
    for h in whatsapp.com whatsapp.net g.whatsapp.net static.whatsapp.net mmg.whatsapp.net pps.whatsapp.net dit.whatsapp.net v.whatsapp.net crashlogs.whatsapp.net; do
        echo "    echo 'ip host $h 9.9.9.9'"
    done
    echo "    echo 'ip host scontent-test.cdninstagram.com 157.240.2.35'"
    echo "    echo 'ip host scontent-test.cdninstagram.com 4.4.4.4'"
    echo "    echo 'ip host video-custom.whatsapp.net 109.120.146.246'"
    echo "    echo 'ip host video-d2k.fbcdn.net 157.240.2.35'"
    # чужие записи, которых трогать нельзя
    echo "    echo 'ip host example.com 9.9.9.9'"
    echo "    echo 'ip host not-4pda.to 9.9.9.9'"
    echo '    ;;'
    echo '  "system configuration save") ;;'
    echo '  *) echo "$2" >> "$NDMC_LOG" ;;'
    echo 'esac'
    echo 'exit 0'
} > "$tmp/bin/ndmc"
chmod +x "$tmp/bin/ndmc"
cat > "$tmp/opt/.z2k-meta-media-owned" <<'PINS'
scontent-test.cdninstagram.com 157.240.2.35
video-d2k.fbcdn.net 157.240.2.35
PINS
export Z2K_D2K_PINS="$tmp/d2k.tsv"
printf 'video-d2k.fbcdn.net\t157.240.2.35\n' > "$Z2K_D2K_PINS"
d2k_filter=$(awk '/^_z2k_not_d2k_pins\(\) \{/,/^\}/' "$CLEANUP")

: > "$tmp/ndmc.log"
block=$(awk '/^# DNS-пины остальных доменов/,/^# Бинарь и его init-скрипт/' "$CLEANUP" \
        | sed '$d')
[ -n "$block" ] || { bad "не нашёл блок удаления пинов в деинсталляторе"; echo; echo "PASSED: $PASS"; echo "FAILED: $FAIL"; exit 1; }

PATH="$tmp/bin:$PATH" NDMC_LOG="$tmp/ndmc.log" ZAPRET2_DIR="$tmp/opt" \
    sh -c "log_info() { :; }; log_skip() { :; }; $d2k_filter; _z2k_cfg_flag() { :; }; $block" >/dev/null 2>&1

missed=""
for h in $hosts; do
    grep -q "^no ip host $h " "$tmp/ndmc.log" || missed="$missed $h"
done
if [ -z "$missed" ]; then
    ok "все $(echo "$hosts" | wc -w | tr -d ' ') домена из HOSTS сняты"
else
    bad "не сняты домены:$missed"
fi

# Обе записи каждого домена, а не только первая: адреса переписывает
# ежедневное обновление, и их на домен обычно несколько.
n=$(grep -c '^no ip host' "$tmp/ndmc.log" 2>/dev/null || echo 0)
want=$(( $(echo "$hosts" | wc -w | tr -d ' ') * 2 + 1 ))
if [ "$n" = "$want" ]; then
    ok "сняты все записи каждого домена ($n)"
else
    bad "снято $n записей, ожидалось $want — часть адресов останется висеть"
fi

# --- 3. Чужое не трогаем ------------------------------------------------------
# Совпадение по имени должно быть точным: not-4pda.to содержит 4pda.to как
# подстроку, и подстрочный поиск снёс бы чужую запись.
if grep -Eq 'example.com|not-4pda|whatsapp.*9.9.9.9|scontent-test.*4.4.4.4|video-custom|video-d2k' "$tmp/ndmc.log"; then
    bad "деинсталлятор трогает чужие записи:"
    grep 'example.com\|not-4pda' "$tmp/ndmc.log" | head -3
else
    ok "чужие записи не тронуты (совпадение по имени точное)"
fi

# --- 4. Обычное удаление снимает то же самое ---------------------------------
# uninstall_zapret2 из lib/install.sh — путь, которым люди пользуются из меню.
# Аварийный z2k_cleanup.sh скачивается с ветки и нужен, когда установка уже
# разрушена; чинить только его недостаточно.
_un=$(awk '/^uninstall_zapret2\(\)/,/^}/' "$INSTALL")
case "$_un" in
    *z2k-insta-ip-refresh.sh*) ok "обычное удаление читает список доменов оттуда же" ;;
    *) bad "uninstall_zapret2 не снимает пины Instagram/WhatsApp/4pda" ;;
esac

# Execute the menu uninstall DNS block too; user WA addresses must survive.
block=$(printf '%s\n' "$_un" | awk '/    # Записи Instagram и WhatsApp/,/    rm -f .*lists/ {if($0 !~ /    rm -f .*lists/) print}')
: > "$tmp/ndmc.log"
PATH="$tmp/bin:$PATH" NDMC_LOG="$tmp/ndmc.log" ZAPRET2_DIR="$tmp/opt" \
    sh -c "_z2k_cfg_flag() { :; }; $d2k_filter; $block" >/dev/null 2>&1
if grep -Eq 'example.com|not-4pda|whatsapp.*9.9.9.9|scontent-test.*4.4.4.4|video-custom|video-d2k' "$tmp/ndmc.log"; then
    bad "обычное удаление снимает чужие записи"
elif grep -Fxq 'no ip host scontent-test.cdninstagram.com 157.240.2.35' "$tmp/ndmc.log"; then
    ok "обычное удаление снимает свою CDN-запись и сохраняет чужие"
else
    bad "обычное удаление не снимает свою CDN-запись"
fi

# --- 5. Миграция снимает пины 4pda, которые прошил r-77.2 --------------------
# Домен убран из HOSTS 19.08.2026 (блок по адресу продержался несколько часов),
# но людям он уже прошился релизом. Обновлять эти записи больше некому: адреса
# Cloudflare ротирует, и через недели они станут мёртвыми — сайт перестанет
# открываться у тех, у кого без нас открывался бы. Снимать их обязана миграция.
# Функция переехала в lib/utils.sh 31.08.2026: её зовёт шаг обновления
# cleanup-ip-hosts, а апдейтер подключает utils.sh и НЕ подключает install.sh —
# пока она лежала там, шаг у всех молча писал «функция недоступна». Ищем её там,
# где она теперь живёт, а не там, где привыкли.
_mig=$(awk '/^cleanup_legacy_ip_hosts\(\)/,/^}/' "$UTILS")
case "$_mig" in
    *4pda*) ok "миграция снимает прошитые ранее записи 4pda" ;;
    *)      bad "миграция не трогает 4pda — записи от r-77.2 останутся навсегда" ;;
esac

# Снимать надо при ЛЮБОМ адресе: их переписывало ежедневное обновление, и
# сверка с конкретным IP пропустила бы всё, кроме исходного.
case "$_mig" in
    *'"4pda.to"'*'\.4pda\.to$'*) ok "миграция ловит и апекс, и поддомены, независимо от адреса" ;;
    *) bad "миграция сверяет 4pda не по имени — часть записей уцелеет" ;;
esac

# И самого домена в рабочих списках больше быть не должно, иначе он вернётся
# следующим же прогоном обновления.
case " $hosts " in
    *" 4pda.to "*) bad "4pda всё ещё в HOSTS — обновление пропишет его заново" ;;
    *)             ok "4pda убран из HOSTS" ;;
esac

# --- 6. Rutracker-пины на месте ----------------------------------------------
# Их снимает отдельный, более ранний блок — правка не должна была его задеть.
if grep -q 'no ip host \$_d \$RTP_SENTINEL' "$CLEANUP"; then
    ok "снятие rutracker-пинов не задето"
else
    bad "пропало снятие rutracker-пинов"
fi

echo
echo "PASSED: $PASS"
echo "FAILED: $FAIL"
[ "$FAIL" = "0" ]
