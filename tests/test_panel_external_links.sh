#!/bin/sh
# tests/test_panel_external_links.sh — ссылки наружу в шапке и мобильном меню (issue #59).
#
# Панель открывается на роутере без интернета: шрифты, значки и скрипты лежат на
# нём же, наружу она не ходит НИ ОДНИМ запросом. Ссылка этого не нарушает —
# переход делает человек, — но соблазн «взять значок бренда с CDN» появляется
# ровно здесь, поэтому запрет проверяется тестом, а не памятью.
#
# Что охраняется:
#   * обе ссылки на месте и ведут туда же, куда README (расхождение адресов
#     заметно только тому, кто кликнул);
#   * открываются новой вкладкой и с rel=noopener — без него открытая страница
#     получает доступ к window.opener панели;
#   * шапка и мобильное меню показывают один и тот же набор ссылок;
#   * ни одного внешнего файла в разметке (значки, шрифты, скрипты).
#
# POSIX sh.

HERE=$(cd "$(dirname "$0")/.." && pwd)
H="$HERE/webpanel/www/index.html"
C="$HERE/webpanel/www/style.css"
R="$HERE/README.md"
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '[PASS] %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '[FAIL] %s (want=%s got=%s)\n' "$1" "$2" "$3"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "$2" "$3"; fi; }

for f in "$H" "$C" "$R"; do
    [ -f "$f" ] || { printf '[FAIL] нет %s\n' "$f"; exit 1; }
done

GH="https://github.com/necronicle/z2k"
TG="https://t.me/zapret2keenetic"

eq "ссылка на исходники в разметке" "1" "$(grep -c "href=\"$GH\"" "$H")"
eq "ссылка на чат в разметке"       "1" "$(grep -c "href=\"$TG\"" "$H")"

# Тот же адрес, что в README. Два места — два шанса разойтись.
eq "адрес чата совпадает с README" "yes" \
    "$(grep -q "$TG" "$R" && echo yes || echo no)"
eq "адрес репозитория совпадает с README" "yes" \
    "$(grep -q "necronicle/z2k" "$R" && echo yes || echo no)"

# Новая вкладка + noopener у КАЖДОЙ внешней ссылки.
_ext=$(grep -c 'href="https://' "$H")
_safe=$(grep 'href="https://' "$H" | grep -c 'target="_blank" rel="noopener noreferrer"')
eq "все внешние ссылки открываются новой вкладкой с noopener" "$_ext" "$_safe"

# Оригинал виден в шапке, копия — в мобильном листе «Ещё».
_links=$(sed -n '/<div class="site-links">/,/<\/div>/p' "$H")
eq "обе ссылки в шапке" "2" "$(printf '%s\n' "$_links" | grep -c 'href="https://')"
eq "в мобильном меню есть место для ссылок" "1" "$(grep -c 'class="more-bottom"' "$H")"
eq "в «Ещё» используются те же ссылки" "1" \
    "$(grep -Fc '$(".more-bottom").append($(".site-links").cloneNode(true))' "$HERE/webpanel/www/js/nord/ui.js")"

# НИ ОДНОГО внешнего файла: значки, шрифты и скрипты — только свои.
_remote=$(grep -oE '(src|href)="https?://[^"]+"' "$H" \
    | grep -vE "^href=\"$GH\"$|^href=\"$TG\"$" | head -5)
if [ -z "$_remote" ]; then
    ok "панель не тянет наружу ни одного файла"
else
    no "внешних файлов нет" "только ссылки" "$(printf '%s' "$_remote" | tr '\n' ' ')"
fi

printf '\nPASSED: %d\nFAILED: %d\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
