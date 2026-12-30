#!/bin/sh
# tests/test_login_no_sidebar_gap.sh — на экране входа не остаётся места под
# боковое меню, которого там нет.
#
# Повод: жалобы 05.09.2026. body держит постоянный `padding-left` под
# фиксированный sidebar. На экране входа меню скрывается, а отступ оставался —
# и вся страница вместе с шапкой съезжала вправо на всю его ширину. Замер в
# headless-браузере: при окне 1280 центр карточки стоял на 760 вместо 640,
# то есть ровно на половину ширины меню.
#
# Проверка расположения карточки в браузере — tests/browser/panel-north.cjs.
# POSIX sh (busybox ash).

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CSS="$ROOT/webpanel/www/style.css"
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1"; }

[ -f "$CSS" ] || { echo "нет $CSS"; exit 1; }

# Блок правила входа: от селектора до закрывающей скобки.
_login_block=$(awk '/^body\[data-page="login"\] \{/{f=1} f{print} f && /^\}/{exit}' "$CSS")

if printf '%s' "$_login_block" | grep -qE 'padding-left:[[:space:]]*0'; then
    ok "экран входа обнуляет место под боковое меню"
else
    bad "экран входа не обнуляет padding-left — страница съедет вправо на ширину меню"
fi

# Старое значение localStorage не должно сдвигать форму.
if grep -Eq '^body\[data-sidebar[^]]*\].*padding-left' "$CSS"; then
    bad "состояние старого меню возвращает отступ"
else
    ok "нет отступа от старого сворачиваемого меню"
fi

# В новом интерфейсе есть отдельные десктопное и мобильное меню.
_login_hide=$(grep -F 'body[data-page="login"] :is(' "$CSS" | grep -E 'display: *none')
for control in .line-nav .dock '#pages'; do
    if printf '%s\n' "$_login_hide" | grep -qF "$control"; then
        ok "на входе скрыто $control"
    else
        bad "на входе видно $control"
    fi
done

echo
echo "PASSED: $PASS"
echo "FAILED: $FAIL"
[ "$FAIL" -eq 0 ]
