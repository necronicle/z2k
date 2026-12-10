#!/bin/sh
# tests/test_insta_refresh_cert_mismatch.sh — имя, которое не покрыто
# сертификатом, тоже обязано обновляться.
#
# ПОЛЕ 16.09.2026. Два человека прислали свои `ip host`, и у обоих на
# instagram.c10r.instagram.com стоял один и тот же адрес 157.240.214.63 —
# прошитый установкой и к тому времени мёртвый (с узла не отвечает ни ICMP, ни
# TCP 80/443). На остальных шести именах у них жили свежие 57.144.x, то есть
# рефреш работал и просто обходил это имя стороной.
#
# ПРИЧИНА. Сертификат Meta на этих узлах выписан на *.instagram.com, а
# звёздочка закрывает ровно одну метку: instagram.c10r.instagram.com (две метки
# перед apex) под неё не попадает. Рукопожатие проходит, но curl без -k отдаёт
# 000, проба считала адрес мёртвым, и filter_alive честно оставлял прежнюю
# запись. Прежняя была дохлой — и такой оставалась на каждом роутере навсегда.
#
# Пин мёртвого адреса ХУЖЕ отсутствия пина: своим резолвом человек получил бы
# живой узел, а так упирается в чёрную дыру.
#
# Здесь настоящий скрипт проверяет псевдоним c10r через IPv4 в SNI и
# instagram.com при проверке сертификата. Недоступный адрес остаётся отсеян.
#
# POSIX sh.

ROOT=$(cd "$(dirname "$0")/.." && pwd)
R="$ROOT/files/z2k-insta-ip-refresh.sh"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '[PASS] %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '[FAIL] %s (want=%s got=%s)\n' "$1" "$2" "$3"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "$2" "$3"; fi; }

[ -f "$R" ] || { printf '[FAIL] нет %s\n' "$R"; exit 1; }

SB=$(mktemp -d "${TMPDIR:-/tmp}/instacert.XXXXXX") || exit 1
trap 'rm -rf "$SB"' EXIT
mkdir -p "$SB/bin" "$SB/z2k/lists"
cp "$ROOT/files/lists/meta-ranges.txt" "$SB/z2k/lists/meta-ranges.txt"

DEAD=157.240.214.63   # то, что стоит у людей с установки
LIVE1=57.144.222.192  # то, что отдаёт резолвер сейчас
LIVE2=57.144.248.192

# --- подставной ndmc: держит состояние записей в файле ------------------------
cat > "$SB/bin/ndmc" <<EOF
#!/bin/sh
_cmd=""
while [ \$# -gt 0 ]; do [ "\$1" = "-c" ] && { shift; _cmd="\$1"; }; shift; done
case "\$_cmd" in
    "show running-config") cat "$SB/records" ;;
    "no ip host "*)
        _rec="\${_cmd#no }"
        # grep -v без совпадений даёт код 1 — на && строка бы не удалилась
        grep -vF "\$_rec" "$SB/records" > "$SB/records.new" 2>/dev/null
        mv "$SB/records.new" "$SB/records"
        echo "\$_cmd" >> "$SB/ndmc.log" ;;
    *) echo "\$_cmd" >> "$SB/ndmc.log"
       case "\$_cmd" in "ip host "*) echo "\$_cmd" >> "$SB/records" ;; esac ;;
esac
exit 0
EOF

cat > "$SB/bin/openssl" <<EOF
#!/bin/sh
case "\$1" in
    dgst) cat >/dev/null; echo "(stdin)= 00ff"; exit 0 ;;
    s_client) printf '%s\n' "\$*" >> "$SB/probe.log" ;;
    *) exit 1 ;;
esac
case "\$*" in
    "s_client -connect $LIVE1:443 -servername $LIVE1 -verify_hostname instagram.com -verify_return_error -tls1_2 -brief -no_ign_eof"|"s_client -connect $LIVE2:443 -servername $LIVE2 -verify_hostname instagram.com -verify_return_error -tls1_2 -brief -no_ign_eof")
        printf 'Verification: OK\n' >&2 ;;
    *) exit 1 ;;
esac
EOF

cat > "$SB/bin/curl" <<EOF
#!/bin/sh
case "\$*" in
    */resolve*) printf '%s' '{"results":{"instagram.c10r.instagram.com":["$LIVE1","$LIVE2"]}}'; exit 0 ;;
esac
exit 28
EOF
chmod +x "$SB/bin/ndmc" "$SB/bin/openssl" "$SB/bin/curl"

printf 'Z2K_INSTA_DNS=1\nZ2K_RESOLVE_SECRET=test\n' > "$SB/z2k/config"
printf 'ip host instagram.c10r.instagram.com %s\n' "$DEAD" > "$SB/records"
: > "$SB/ndmc.log"; : > "$SB/probe.log"

Z2K_STUB_PATH="$SB/bin" ZAPRET2_DIR="$SB/z2k" CONFIG_FILE="$SB/z2k/config" \
    LOG_FILE="$SB/refresh.log" sh "$R" >/dev/null 2>&1

eq "мёртвая запись снята" "1" \
    "$(grep -c "^no ip host instagram.c10r.instagram.com $DEAD\$" "$SB/ndmc.log")"
eq "живой адрес прописан" "1" \
    "$(grep -c "^ip host instagram.c10r.instagram.com $LIVE1\$" "$SB/ndmc.log")"
eq "в состоянии роутера мёртвого адреса больше нет" "0" \
    "$(grep -c "$DEAD" "$SB/records")"
eq "изменение сохранено в конфигурацию" "1" \
    "$(grep -c '^system configuration save$' "$SB/ndmc.log")"
eq "в журнале нет отказа «ни один не ответил»" "0" \
    "$(grep -c 'ни один из адресов не ответил' "$SB/refresh.log")"

if grep -q -- "-servername $LIVE1 -verify_hostname instagram.com -verify_return_error" "$SB/probe.log"; then
    ok "c10r проверяет сертификат по instagram.com"
else
    no "c10r проверяет сертификат по instagram.com" strict missing
fi

# Недоступный IP не должен попасть в пины.
SB2="$SB/dead"; mkdir -p "$SB2/z2k/lists"
cp "$ROOT/files/lists/meta-ranges.txt" "$SB2/z2k/lists/meta-ranges.txt"
printf 'Z2K_INSTA_DNS=1\nZ2K_RESOLVE_SECRET=test\n' > "$SB2/z2k/config"
printf 'ip host instagram.c10r.instagram.com 57.144.240.1\n' > "$SB/records"
: > "$SB/ndmc.log"
cat > "$SB/bin/curl" <<EOF
#!/bin/sh
case "\$*" in
    */resolve*) printf '%s' '{"results":{"instagram.c10r.instagram.com":["$DEAD"]}}'; exit 0 ;;
esac
printf '000'
exit 0
EOF
chmod +x "$SB/bin/curl"
Z2K_STUB_PATH="$SB/bin" ZAPRET2_DIR="$SB2/z2k" CONFIG_FILE="$SB2/z2k/config" \
    LOG_FILE="$SB/refresh2.log" sh "$R" >/dev/null 2>&1
eq "мёртвый адрес не прописывается" "0" \
    "$(grep -c "ip host instagram.c10r.instagram.com $DEAD\$" "$SB/ndmc.log")"
eq "прежняя запись при этом не снесена" "1" \
    "$(grep -c '57.144.240.1' "$SB/records")"

# --- Затравка установки не должна быть мертвечиной ---------------------------
# Адрес из затравки живёт на роутере до первого удачного рефреша, а у части
# людей — годами: именно он и стоял у обоих приславших.
eq "в затравке install.sh мёртвого адреса нет" "0" \
    "$(grep -c "ip host instagram.c10r.instagram.com $DEAD" "$ROOT/lib/install.sh")"
eq "затравка c10r на месте" "1" \
    "$(grep -c 'ip host instagram.c10r.instagram.com [0-9]' "$ROOT/lib/install.sh")"

# Без Meta-диапазонов нельзя применять даже доступный адрес.
mv "$SB2/z2k/lists/meta-ranges.txt" "$SB2/z2k/lists/meta-ranges.disabled"
if Z2K_STUB_PATH="$SB/bin" ZAPRET2_DIR="$SB2/z2k" CONFIG_FILE="$SB2/z2k/config" \
    LOG_FILE="$SB/refresh3.log" sh "$R"; then
    no "без ranges рефреш запрещён" rejected accepted
else
    ok "без ranges рефреш запрещён"
fi

printf '\nPASSED: %d\nFAILED: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
