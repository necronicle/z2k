#!/bin/sh
# tests/test_warp_script.sh — z2k-warp.sh как тонкая обвязка над z2k-warpd.
#
# Скрипт больше не регистрирует, не пробует и не лечит туннель — это делает
# движок. Контракт, который держат тесты:
#   install  — бинарь на место + register; ничего не запускает;
#   enable   — флаг=1, ipset'ы, S51 start, ждёт ready, маршрут; rc 0/2/1;
#   disable  — флаг=0, маршрут снять, S51 stop;
#   remove   — disable + бинарь удалён, device.json остаётся;
#   selfheal — маршрут ставится/снимается по status.json;
#   status   — одна строка key=value;
#   migrate  — разовая зачистка usque.
# Всё через стабы в $SB/bin (Z2K_STUB_PATH). POSIX sh.
TESTS_PASSED=0
TESTS_FAILED=0
assert_eq() {
    if [ "$2" = "$3" ]; then
        TESTS_PASSED=$((TESTS_PASSED + 1)); printf "[PASS] %s\n" "$1"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1)); printf "[FAIL] %s: expected [%s] got [%s]\n" "$1" "$2" "$3"
    fi
}
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SB="$(mktemp -d)"
export STRATEGY_CONFIG_LOCK="$SB/strategy.lock"
trap 'rm -rf "$SB"' EXIT
mkdir -p "$SB/bin" "$SB/z2k/lists/warp/games" "$SB/etc" "$SB/sbin" "$SB/tmp"
mkdir -p "$SB/z2k/lib"
cp "$SCRIPT_DIR/lib/utils.sh" "$SB/z2k/lib/"
cp "$SCRIPT_DIR/files/z2k-warp.sh" "$SB/z2k/z2k-warp.sh"
cp "$SCRIPT_DIR/files/z2k-warp-list-filter.awk" "$SB/z2k/z2k-warp-list-filter.awk"

# --- стабы ---
# iptables с памятью: -A добавляет правило в ipt.rules, -D убирает, -C проверяет.
cat > "$SB/bin/iptables" <<EOF
#!/bin/sh
echo "\$*" >> "$SB/ipt.log"
rule=\$(echo "\$*" | sed 's/ -[ACDI] / /')
# Файл noqueue — «ядро без NFQUEUE»: правило очереди не встаёт.
case "\$*" in *NFQUEUE*) [ -f "$SB/noqueue" ] && exit 1 ;; esac
case "\$*" in
    *" -C "*) grep -qxF -- "\$rule" "$SB/ipt.rules" 2>/dev/null; exit \$? ;;
    *" -A "*|*" -I "*) echo "\$rule" >> "$SB/ipt.rules" ;;
    *" -D "*) grep -vxF -- "\$rule" "$SB/ipt.rules" > "$SB/ipt.rules.n" 2>/dev/null; mv -f "$SB/ipt.rules.n" "$SB/ipt.rules" ;;
    # Как iptables 1.4.21: --ctrepldst печатается без маски.
    "-w -t "*" -S "*) set -- \$*; sed -n "s/^-w -t \$3 \$5 /-A \$5 /p" "$SB/ipt.rules" 2>/dev/null | sed 's#--ctrepldst \([0-9.]*\)/32 #--ctrepldst \1 #' ;;
esac
exit 0
EOF
# ip6tables — та же память в своих файлах. Файл no6 — «IPv6 в ядре нет»:
# любая команда падает, скрипт обязан тогда работать только по IPv4.
cat > "$SB/bin/ip6tables" <<EOF
#!/bin/sh
[ -f "$SB/no6" ] && exit 1
echo "\$*" >> "$SB/ipt6.log"
rule=\$(echo "\$*" | sed 's/ -[ACDI] / /')
case "\$*" in
    *NFQUEUE*) [ -f "$SB/noqueue" ] && exit 1 ;;
    *" -D PREROUTING "*"-j Z2K_WARP") [ -f "$SB/ip6.delete.fail" ] && exit 1 ;;
esac
case "\$*" in
    *" -C "*) grep -qxF -- "\$rule" "$SB/ipt6.rules" 2>/dev/null; exit \$? ;;
    *" -A "*|*" -I "*) echo "\$rule" >> "$SB/ipt6.rules" ;;
    *" -D "*) grep -vxF -- "\$rule" "$SB/ipt6.rules" > "$SB/ipt6.rules.n" 2>/dev/null; mv -f "$SB/ipt6.rules.n" "$SB/ipt6.rules" ;;
    *" -F "*) set -- \$*; grep -v "^-w -t \$3 \$5 " "$SB/ipt6.rules" > "$SB/ipt6.rules.n" 2>/dev/null; mv -f "$SB/ipt6.rules.n" "$SB/ipt6.rules" ;;
    # Как ip6tables 1.4.21: --ctrepldst печатается без маски.
    "-w -t "*" -S "*) set -- \$*; [ "\$5" = Z2K_WARP ] && echo "-N Z2K_WARP"; sed -n "s/^-w -t \$3 \$5 /-A \$5 /p" "$SB/ipt6.rules" 2>/dev/null | sed 's#--ctrepldst \([0-9a-f:]*\)/128 #--ctrepldst \1 #; s/ --nflog-range 4096$//' ;;
esac
exit 0
EOF
cat > "$SB/bin/ip" <<EOF
#!/bin/sh
echo "\$*" >> "$SB/ip.log"
case "\$*" in
    "-6 route replace default dev z2ktun0 table 989") touch "$SB/route6" ;;
    "-6 route flush table 989") [ -f "$SB/ip6.flush.fail" ] && exit 1; rm -f "$SB/route6" ;;
    "-6 route show table 989") [ ! -f "$SB/route6" ] || echo 'default dev z2ktun0' ;;
    "rule show"*) cat "$SB/rules" 2>/dev/null ;;
    "rule add"*) echo "\$*" >> "$SB/rules" ;;
    "rule del"*) : > "$SB/rules" ;;
    *"neigh show"*) cat "$SB/neigh" 2>/dev/null ;;
esac
exit 0
EOF
cat > "$SB/bin/ipset" <<EOF
#!/bin/sh
echo "\$*" >> "$SB/ipset.log"
case "\$1" in
    restore)
        cat > "$SB/ipset.restore"
        cat "$SB/ipset.restore" >> "$SB/ipset.log"
        [ -f "$SB/ipset.fail" ] && exit 1
        ;;
    swap)
        if [ "\$2" = z2k_warp_new ] && [ -f "$SB/hold" ]; then
            touch "$SB/paused"
            n=0
            while [ -f "$SB/hold" ]; do
                [ "\$n" -lt 12 ] || exit 1
                sleep 1; n=\$((n+1))
            done
        fi
        [ "\$2" = z2k_warp_new ] && cp "$SB/ipset.restore" "$SB/ipset.destinations"
        ;;
    list)
        [ "\$2" = -n ] && [ -z "\$3" ] && { [ -f "$SB/client-set" ] && echo z2kd_192.168.1.10; [ -f "$SB/client-set6" ] && echo z2kd6_192.168.1.10; exit 0; }
        case "\$*" in *z2k_warp*|*nozapret*) echo "Members:"; exit 0 ;; esac
        exit 1 ;;
esac
exit 0
EOF
cat > "$SB/bin/z2k-warpd-stub" <<EOF
#!/bin/sh
echo "\$*" >> "$SB/warpd.log"
case "\$1" in
    register) [ -f "$SB/reg.fail" ] && { echo "register_blocked boom" >&2; exit 1; }; echo '{"id":"dev"}' > "$SB/etc/device.json"; exit 0 ;;
    license)
        cat >> "$SB/license.stdin"; echo >> "$SB/license.stdin"
        case "\$*" in
            *--proxy*) [ -f "$SB/lic.proxyfail" ] && { echo "register_blocked relay" >&2; exit 1; } ;;
            *) [ -f "$SB/lic.directfail" ] && { echo "register_blocked direct" >&2; exit 1; } ;;
        esac
        [ -f "$SB/lic.reject" ] && { echo "license_rejected: license: HTTP 400: Invalid license" >&2; exit 3; }
        echo '{"account_type":"unlimited","premium_data":0,"quota":0,"checked":1}' > "$SB/etc/account.json"
        echo "account_type=unlimited plus=true"; exit 0 ;;
    version) echo "z2k-warpd test" ;;
esac
exit 0
EOF
cat > "$SB/bin/S51" <<EOF
#!/bin/sh
echo "\$1" >> "$SB/s51.log"
case "\$1" in
    start) touch "$SB/s51.running" ;;
    stop)  rm -f "$SB/s51.running" ;;
    status) [ -f "$SB/s51.running" ] ;;
esac
EOF
cat > "$SB/bin/warp-hook" <<EOF
#!/bin/sh
echo "\$type \$table" >> "$SB/warp-hook.log"
[ ! -f "$SB/hook.fail" ]
EOF
cat > "$SB/bin/logger" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$SB/logger.log"
EOF
chmod +x "$SB"/bin/*
printf 'GAME_WARP_ENABLED=0\n' > "$SB/z2k/config"
printf '{"iface":"z2ktun0","id":"dev","endpoint":{"v4":"8.6.112.0","h2":"162.159.198.2"}}\n' > "$SB/etc/device.json"
printf '1.2.3.0/24\n' > "$SB/z2k/lists/warp/my.txt"

W() { # запуск скрипта с окружением песочницы
    Z2K_STUB_PATH="$SB/bin" ZAPRET2_DIR="$SB/z2k" CONFIG_FILE="$SB/z2k/config" \
    WARP_BIN="$SB/sbin/z2k-warpd" WARP_INIT="$SB/bin/S51" WARP_DEVICE="$SB/etc/device.json" \
    WARP_DOMAINS="$SB/tmp/domains.v1" WARP_DOMAINS_EXCL="$SB/tmp/domains-excl.v1" WARP_STATUS="$SB/tmp/status.json" WARP_LISTS_DIR="$SB/z2k/lists/warp" WARP_READY_WAIT="${RW:-1}" \
    WARP_NDM_HOOK="$SB/bin/warp-hook" WARP_DOMAIN_STATUS="$SB/tmp/domain-status.json" \
    WARP_OP_LOCK_WAIT="${LW:-5}" \
    WARP_LOG="$SB/tmp/engine.log" \
    WARP_FETCH_STUB="$SB/bin/z2k-warpd-stub" \
    sh "$SB/z2k/z2k-warp.sh" "$@"
}
flag() { sed -n 's/^GAME_WARP_ENABLED=//p' "$SB/z2k/config" | tr -d '"'; }
ready() { printf '{"ready":%s,"transport":"wg","endpoint":"8.6.112.0:2408","iface":"z2ktun0","addr":"172.16.0.2","last_error":"%s","rx":1,"tx":1,"handshake_age":3,"pid":4242,"mem_kb":27136,"edge_colo":"FRA","edge_country":"DE","edge_rtt_ms":28,"edge_checked_at":1790337600,"edge_selection":"foreign"}\n' "$1" "$2" > "$SB/tmp/status.json"; }
clearlogs() { rm -f "$SB"/*.log "$SB/rules"; }   # ipt.rules — состояние, не лог: не чистим

# ---------- install ----------
rc=0; W install >/dev/null 2>&1 || rc=$?
assert_eq "install: rc 0" "0" "$rc"
assert_eq "install: binary placed" "yes" "$([ -x "$SB/sbin/z2k-warpd" ] && echo yes || echo no)"
assert_eq "install: register called" "1" "$(grep -c '^register' "$SB/warpd.log")"
assert_eq "install: does not start the daemon" "0" "$(grep -c start "$SB/s51.log" 2>/dev/null || echo 0)"
touch "$SB/reg.fail"; rm -f "$SB/etc/device.json"
rc=0; out=$(W install 2>&1) || rc=$?
assert_eq "install: register failure → rc 1" "1" "$rc"
assert_eq "install: register failure reported with code" "yes" "$(printf '%s' "$out" | grep -q register_blocked && echo yes || echo no)"
rm -f "$SB/reg.fail"
printf '{"iface":"z2ktun0","id":"dev","endpoint":{"v4":"8.6.112.0","h2":"162.159.198.2"}}\n' > "$SB/etc/device.json"

# ---------- enable (ready) ----------
touch "$SB/client-set"
clearlogs; ready true ""
rc=0; W enable >/dev/null 2>&1 || rc=$?
assert_eq "enable ready: rc 0" "0" "$rc"
assert_eq "enable: flag set" "1" "$(flag)"
assert_eq "enable: S51 started" "1" "$(grep -c '^start' "$SB/s51.log")"
assert_eq "enable: ip rule pref 90 fwmark mask table 989" "1" "$(grep -c 'rule add pref 90 fwmark 0x989/0x989 table 989' "$SB/ip.log")"
assert_eq "enable: route default dev z2ktun0 table 989" "1" "$(grep -c 'route replace default dev z2ktun0 table 989' "$SB/ip.log")"
assert_eq "enable: static destination enters source gate" "1" "$(grep -c -- '-A PREROUTING -m set --match-set z2k_warp dst -j Z2K_WARP' "$SB/ipt.log")"
assert_eq "enable: no whole-device route" "0" "$(grep -c -- '-A PREROUTING -m set --match-set z2k_warp_src src -j MARK --set-xmark 0x989/0x989' "$SB/ipt.log")"
assert_eq "enable: unsupported pair set not created" "0" "$(grep -c 'hash:net,net' "$SB/ipset.log")"
assert_eq "enable: DNS client set marked only in PREROUTING" "1" "$(grep -c -- '-A PREROUTING -s 192.168.1.10/32 -m set --match-set z2kd_192.168.1.10 dst -j Z2K_WARP' "$SB/ipt.log")"
# Ответы DNS — в очередь 189 с обходом: warpd отпускает ответ, когда адреса
# уже в наборах, а без warpd ответ идёт мимо очереди.
assert_eq "enable: LAN, native VPN and both WDTT modes router DNS queued" "8" "$(grep -c -- '-I OUTPUT .*--sport 53.*-j NFQUEUE --queue-num 189 --queue-bypass' "$SB/ipt.log")"
assert_eq "enable: LAN, native VPN and both WDTT modes forwarded DNS queued for established flow" "8" "$(grep -c -- '-I FORWARD .*--sport 53.*--ctstate ESTABLISHED.*-j NFQUEUE --queue-num 189 --queue-bypass' "$SB/ipt.log")"
assert_eq "enable: no NFLOG copy next to the queue" "0" "$(grep -c -- '-I .*-j NFLOG' "$SB/ipt.log")"
# Устройства с IPv6 спрашивают DNS роутера по IPv6 (замер 14.11 на Mac):
# те же копии обязаны стоять и в ip6tables, иначе домены не работают.
assert_eq "enable: router DNS over IPv6 queued" "8" "$(grep -c -- '-I OUTPUT .*--sport 53.*-j NFQUEUE --queue-num 189 --queue-bypass' "$SB/ipt6.log")"
assert_eq "enable: forwarded DNS over IPv6 queued" "8" "$(grep -c -- '-I FORWARD .*--sport 53.*--ctstate ESTABLISHED.*-j NFQUEUE --queue-num 189 --queue-bypass' "$SB/ipt6.log")"
# Туннель не доказал IPv6 (в status.json нет addr6): в ip6tables ни метки, ни
# входа, ни NAT — IPv6 устройств идёт напрямую.
assert_eq "enable: no IPv6 routing without a proven IPv6 tunnel" "0" "$(grep -c -- '-t mangle -[AI] \|-t nat -[AI] \|z2ktun' "$SB/ipt6.log")"
assert_eq "enable: ipset loaded from user list" "1" "$(grep -c 'add z2k_warp_new 1.2.3.0/24' "$SB/ipset.log")"
assert_eq "enable: MASQUE-эндпоинт НЕ исключается из десинка (измерено: без десинка туннель не несёт трафик)" "0" "$(grep -c 'nozapret' "$SB/ipset.log")"
# СОЗДАВАТЬ правила в OUTPUT нельзя — это единственный способ увести пакеты
# самого роутера, и до r-62 мы так делали. Но ПРОВЕРЯТЬ и СНИМАТЬ там мы
# обязаны: реликтовые правила остались на роутерах, переживших те версии, и
# снимались только при выключении WARP, то есть на живом туннеле не снимались
# никогда. Поэтому сторожим то, что и должно сторожиться, — отсутствие -A/-I,
# а не всякое упоминание цепочки.
assert_eq "enable: no route MARK in OUTPUT" "0" \
    "$(grep -Ec -- '-(A|I) OUTPUT .* -j MARK' "$SB/ipt.log")"
assert_eq "enable: реликтовые правила в OUTPUT проверяются на снятие" "1" \
    "$([ "$(grep -cE -- '-C OUTPUT .*z2k_warp' "$SB/ipt.log")" -gt 0 ] && echo 1 || echo 0)"

# ---------- enable (not ready) ----------
clearlogs; ready false no_endpoint; W disable >/dev/null 2>&1; clearlogs
rc=0; out=$(W enable 2>&1) || rc=$?
assert_eq "enable not-ready: rc 2" "2" "$rc"
assert_eq "enable not-ready: flag stays 1" "1" "$(flag)"
assert_eq "enable not-ready: reason code on stderr" "1" "$(printf '%s' "$out" | grep -c no_endpoint)"
assert_eq "enable not-ready: no policy route" "0" "$(cat "$SB/ip.log" 2>/dev/null | grep -c 'rule add')"

# ---------- новое действие перебивает зависшее ----------
# Включение ждёт готовности до WARP_READY_WAIT. Пока оно висело, выключить WARP
# или выбрать другой транспорт было нельзя — теперь последнее нажатие главнее.
clearlogs; ready false no_endpoint; W disable >/dev/null 2>&1; clearlogs
( rc=0; RW=60 W enable >/dev/null 2>&1 || rc=$?; echo "$rc" > "$SB/bg.rc" ) &
bg=$!
sleep 2
t0=$(date +%s)
rc=0; W disable >/dev/null 2>&1 || rc=$?
wait "$bg"
t1=$(date +%s)
assert_eq "перебивка: выключение прошло" "0" "$rc"
assert_eq "перебивка: зависшее включение вышло с кодом 3" "3" "$(cat "$SB/bg.rc")"
assert_eq "перебивка: включение ушло за секунды, а не дождалось конца" "yes" "$([ $((t1 - t0)) -le 6 ] && echo yes || echo no)"
assert_eq "перебивка: флаг выключен" "0" "$(flag)"
assert_eq "перебивка: движок остановлен последним" "stop" "$(tail -n1 "$SB/s51.log")"
assert_eq "перебивка: маршрут не поднят" "0" "$(cat "$SB/ip.log" 2>/dev/null | grep -c 'rule add')"

# Смена транспорта поверх зависшего включения: включение уступает, туннель
# перезапускается.
clearlogs; ready false no_endpoint
( rc=0; RW=60 W enable >/dev/null 2>&1 || rc=$?; echo "$rc" > "$SB/bg.rc" ) &
bg=$!
sleep 2
rc=0; W restart >/dev/null 2>&1 || rc=$?
wait "$bg"
assert_eq "перебивка рестартом: включение вышло с кодом 3" "3" "$(cat "$SB/bg.rc")"
assert_eq "перебивка рестартом: сам рестарт дошёл до конца (не ready → 2)" "2" "$rc"
assert_eq "перебивка рестартом: флаг остался включён" "1" "$(flag)"

# Застрявший держатель замка — жив, но не отпускает. Новое действие ждёт
# WARP_OP_LOCK_WAIT, снимает его и делает своё.
clearlogs
sleep 60 & stuck=$!
mkdir -p "$SB/tmp/op.lock"; echo "$stuck" > "$SB/tmp/op.lock/pid"; echo "$stuck" > "$SB/tmp/op"
rc=0; LW=1 W disable >/dev/null 2>&1 || rc=$?
assert_eq "застрявший замок: выключение прошло" "0" "$rc"
assert_eq "застрявший замок: держатель снят" "dead" "$(kill -0 "$stuck" 2>/dev/null && echo alive || echo dead)"
assert_eq "застрявший замок: флаг выключен" "0" "$(flag)"
kill "$stuck" 2>/dev/null
# Держатель умер, не сняв замок, — замок битый, ждать нечего.
mkdir -p "$SB/tmp/op.lock"; echo 999999 > "$SB/tmp/op.lock/pid"
t0=$(date +%s); W disable >/dev/null 2>&1; t1=$(date +%s)
assert_eq "битый замок: снят без ожидания" "yes" "$([ $((t1 - t0)) -le 2 ] && echo yes || echo no)"
assert_eq "после действий замок не остаётся" "no" "$([ -d "$SB/tmp/op.lock" ] && echo yes || echo no)"

# ---------- ключ WARP+ ----------
# Ключ идёт в движок через stdin, не аргументом: аргументы видны в списке
# процессов и в логе задачи панели.
clearlogs; rm -f "$SB/license.stdin" "$SB/lic."*
rc=0; out=$(printf 'AbC12345-dEf67890-GhI13579' | W license 2>&1) || rc=$?
assert_eq "ключ: применён" "0" "$rc"
assert_eq "ключ: дошёл до движка через stdin" "AbC12345-dEf67890-GhI13579" "$(head -n1 "$SB/license.stdin")"
assert_eq "ключ: в аргументах движка его нет" "0" "$(grep -c 'AbC12345' "$SB/warpd.log")"
assert_eq "ключ: статус показывает тип аккаунта" "plan=unlimited plan_err=0" "$(W status | grep -o 'plan=[a-z]* plan_err=[01]')"
# Напрямую не вышло — через релей, тем же ключом.
clearlogs; rm -f "$SB/license.stdin"; touch "$SB/lic.directfail"
rc=0; printf 'AbC12345-dEf67890-GhI13579' | W license >/dev/null 2>&1 || rc=$?
assert_eq "ключ через релей: применён" "0" "$rc"
assert_eq "ключ через релей: вторая попытка шла через --proxy" "1" "$(grep -c -- 'license .*--proxy' "$SB/warpd.log")"
assert_eq "ключ через релей: оба раза тот же ключ" "2" "$(grep -c 'AbC12345-dEf67890-GhI13579' "$SB/license.stdin")"
# Отказ Cloudflare через релей не повторяется: ответ был бы тем же.
clearlogs; rm -f "$SB/lic."*; touch "$SB/lic.reject"
rc=0; out=$(printf 'bad-key-000' | W license 2>&1) || rc=$?
assert_eq "отказ Cloudflare: код 3" "3" "$rc"
assert_eq "отказ Cloudflare: через релей не повторяли" "0" "$(grep -c -- '--proxy' "$SB/warpd.log")"
assert_eq "отказ Cloudflare: текст отказа виден" "1" "$(printf '%s' "$out" | grep -c 'Invalid license')"
rm -f "$SB/lic."* "$SB/etc/account.json"

# ---------- enable (no binary) ----------
clearlogs; W disable >/dev/null 2>&1; clearlogs; mv "$SB/sbin/z2k-warpd" "$SB/sbin/z2k-warpd.off"
rc=0; W enable >/dev/null 2>&1 || rc=$?
assert_eq "enable no-binary: rc 1" "1" "$rc"
assert_eq "enable no-binary: flag reverted" "0" "$(flag)"
mv "$SB/sbin/z2k-warpd.off" "$SB/sbin/z2k-warpd"

# ---------- automatic recovery ----------
clearlogs
rc=0; W enable --if-idle >/dev/null 2>&1 || rc=$?
assert_eq "automatic recovery: disabled WARP is skipped" "0" "$rc"
assert_eq "automatic recovery: disabled flag stays 0" "0" "$(flag)"
assert_eq "automatic recovery: disabled WARP does not touch ipset" "no" "$([ -e "$SB/ipset.log" ] && echo yes || echo no)"
printf 'GAME_WARP_ENABLED=1\n' > "$SB/z2k/config"
touch "$SB/ipset.fail"
: > "$SB/ipset.destinations"
rc=0; W enable --if-idle >/dev/null 2>&1 || rc=$?
assert_eq "automatic recovery: ipset failure returns 1" "1" "$rc"
assert_eq "automatic recovery: ipset failure preserves enabled flag" "1" "$(flag)"
assert_eq "automatic recovery: ipset failure is logged" "yes" \
    "$(grep -q 'Automatic restore failed' "$SB/logger.log" 2>/dev/null && echo yes || echo no)"
assert_eq "automatic recovery: failed restore leaves destination set empty" "no" "$([ -s "$SB/ipset.destinations" ] && echo yes || echo no)"
ready true ""
touch "$SB/s51.running"
rc=0; W selfheal >/dev/null 2>&1 || rc=$?
assert_eq "automatic recovery: selfheal reports repeated failure" "1" "$rc"
rm -f "$SB/ipset.fail"
rc=0; W selfheal >/dev/null 2>&1 || rc=$?
assert_eq "automatic recovery: selfheal succeeds once failure clears" "0" "$rc"
assert_eq "automatic recovery: selfheal restores the selected subnet" "yes" \
    "$(grep -qx 'add z2k_warp_new 1.2.3.0/24 -exist' "$SB/ipset.destinations" && echo yes || echo no)"
: > "$SB/z2k/lists/warp/my.txt"
rc=0; W ipset >/dev/null 2>&1 || rc=$?
assert_eq "automatic recovery: valid empty list is applied successfully" "0" "$rc"
clearlogs
W selfheal >/dev/null 2>&1
assert_eq "automatic recovery: valid empty list stays empty" "no" "$([ -s "$SB/ipset.destinations" ] && echo yes || echo no)"
assert_eq "automatic recovery: valid empty list is not reloaded" "0" "$(grep -c '^create z2k_warp_new ' "$SB/ipset.log")"
printf '1.2.3.0/24\n' > "$SB/z2k/lists/warp/my.txt"

# Замораживаем первый процесс после restore. Пока он не закончит swap,
# ни ручной вызов, ни фон не должны даже создавать второй временный набор.
clearlogs
touch "$SB/hold"
W enable --if-idle >/dev/null 2>&1 & first=$!
n=0
while [ ! -f "$SB/paused" ] && [ "$n" -lt 6 ]; do sleep 1; n=$((n+1)); done
assert_eq "дошли до swap" yes "$([ -f "$SB/paused" ] && echo yes)"
printf '5.6.7.0/24\n' > "$SB/z2k/lists/warp/my.txt"
for cmd in selfheal ipset; do
    rc=0; LW=0 W "$cmd" >/dev/null 2>&1 || rc=$?
    assert_eq "$cmd: занятый набор не объявлен обновлённым" 1 "$rc"
done
assert_eq "только один писатель до swap" 1 "$(grep -c '^create z2k_warp_new ' "$SB/ipset.log")"
rm -f "$SB/hold"
rc=0; wait "$first" || rc=$?
assert_eq "первый процесс завершился" 0 "$rc"
W selfheal >/dev/null 2>&1
assert_eq "просроченный запрос не затёрт завершением старой операции" yes \
    "$(grep -qx 'add z2k_warp_new 5.6.7.0/24 -exist' "$SB/ipset.destinations" && echo yes)"
printf '1.2.3.0/24\n' > "$SB/z2k/lists/warp/my.txt"
touch "$SB/ipset.fail"
rc=0; W ipset >/dev/null 2>&1 || rc=$?
assert_eq "последующий сбой виден" 1 "$rc"
rm -f "$SB/ipset.fail" "$SB/ipset.destinations"
W selfheal >/dev/null 2>&1
assert_eq "после гонки и отказа selfheal вернул подсеть" yes \
    "$(grep -qx 'add z2k_warp_new 1.2.3.0/24 -exist' "$SB/ipset.destinations" && echo yes)"

# ---------- disable ----------
ready true ""; W enable >/dev/null 2>&1; clearlogs
W disable >/dev/null 2>&1
assert_eq "disable: S51 stop" "1" "$(grep -c '^stop' "$SB/s51.log")"
assert_eq "disable: flag 0" "0" "$(flag)"
assert_eq "disable: destination gate detached" "1" "$(grep -c -- '-D PREROUTING -m set --match-set z2k_warp dst -j Z2K_WARP' "$SB/ipt.log")"
assert_eq "disable: legacy --set-mark form checked twice" "2" "$(grep -c -- '-C PREROUTING -m set --match-set z2k_warp dst -j MARK --set-mark 0x989' "$SB/ipt.log")"
assert_eq "disable: table 989 flushed twice" "2" "$(grep -c '^route flush table 989' "$SB/ip.log")"
assert_eq "disable: rule removed twice" "2" "$(grep -c '^rule del fwmark 0x989/0x989 table 989' "$SB/ip.log")"
assert_eq "disable: IPv6 table 989 flushed" "yes" "$(grep -q '^-6 route flush table 989' "$SB/ip.log" && echo yes || echo no)"

# ---------- без IPv6 в ядре ----------
# Нет ip6tables или IPv6 — WARP работает как раньше, только по IPv4.
printf 'GAME_WARP_ENABLED=0\n' > "$SB/z2k/config"; rm -f "$SB/ipt6.rules"; touch "$SB/no6"
ready true ""; clearlogs
rc=0; W enable >/dev/null 2>&1 || rc=$?
assert_eq "no IPv6: enable still succeeds" "0" "$rc"
assert_eq "no IPv6: IPv4 DNS still queued" "8" "$(grep -c -- '-I OUTPUT .*--sport 53.*-j NFQUEUE' "$SB/ipt.log")"
assert_eq "no IPv6: nothing written to ip6tables" "no" "$([ -s "$SB/ipt6.log" ] && echo yes || echo no)"
rm -f "$SB/no6"
W disable >/dev/null 2>&1

# ---------- ядро без NFQUEUE ----------
# Очередь не встаёт — копия NFLOG, как до придерживания: обучение без
# задержки ответа лучше, чем никакого.
printf 'GAME_WARP_ENABLED=0\n' > "$SB/z2k/config"; rm -f "$SB/ipt.rules" "$SB/ipt6.rules"; touch "$SB/noqueue"
ready true ""; clearlogs
rc=0; W enable >/dev/null 2>&1 || rc=$?
assert_eq "no NFQUEUE: enable still succeeds" "0" "$rc"
assert_eq "no NFQUEUE: router DNS copied to NFLOG" "8" "$(grep -c -- '-I OUTPUT .*--sport 53.*-j NFLOG --nflog-group 189 --nflog-range 4096' "$SB/ipt.log")"
assert_eq "no NFQUEUE: forwarded DNS copied to NFLOG" "8" "$(grep -c -- '-I FORWARD .*--sport 53.*--ctstate ESTABLISHED.*-j NFLOG --nflog-group 189' "$SB/ipt.log")"
rm -f "$SB/noqueue"
# Обновление: копии прошлой версии уступают место очереди, а не стоят рядом.
clearlogs; W enable >/dev/null 2>&1
assert_eq "upgrade: old NFLOG copies removed" "0" "$(grep -c -- 'NFLOG' "$SB/ipt.rules")"
assert_eq "upgrade: queue placed instead" "16" "$(grep -c -- '--sport 53.*-j NFQUEUE --queue-num 189 --queue-bypass' "$SB/ipt.rules")"
clearlogs; W selfheal >/dev/null 2>&1
for family in ipt ipt6; do
    assert_eq "$family: полный снимок обходится без поштучных проверок" 0 \
        "$(grep -c -- '-t filter -C .*--sport 53' "$SB/$family.log")"
done
# Посторонний NFLOG в обеих таблицах не переводит проверку на поштучный
# обход. Когда рядом появляется собственная старая копия, удаляем только её.
FOREIGN_NFLOG='-w -t filter OUTPUT -p tcp --dport 22 -j NFLOG --nflog-group 200'
OLD_NFLOG='-w -t filter OUTPUT -o br+ -p udp --sport 53 -j NFLOG --nflog-group 189 --nflog-range 4096'
for family in ipt ipt6; do printf '%s\n' "$FOREIGN_NFLOG" >> "$SB/$family.rules"; done
clearlogs; W selfheal >/dev/null 2>&1
for family in ipt ipt6; do
    assert_eq "$family: посторонний NFLOG сохраняет проверку снимком" 0 \
        "$(grep -c -- '-t filter -C .*--sport 53' "$SB/$family.log")"
    printf '%s\n' "$OLD_NFLOG" >> "$SB/$family.rules"
done
clearlogs; W selfheal >/dev/null 2>&1
for family in ipt ipt6; do
    assert_eq "$family: собственная старая копия удалена" 0 \
        "$(grep -cxF -- "$OLD_NFLOG" "$SB/$family.rules")"
    assert_eq "$family: посторонняя копия сохранена" 1 \
        "$(grep -cxF -- "$FOREIGN_NFLOG" "$SB/$family.rules")"
done
grep -v 'OUTPUT -o br+ -p udp --sport 53' "$SB/ipt.rules" > "$SB/ipt.trim"
mv "$SB/ipt.trim" "$SB/ipt.rules"
clearlogs; W selfheal >/dev/null 2>&1
assert_eq "самолечение возвращает пропавшее правило" 1 \
    "$(grep -c -- '-I OUTPUT -o br+ -p udp --sport 53 .*NFQUEUE' "$SB/ipt.log")"
W disable >/dev/null 2>&1
assert_eq "disable: WARP DNS queue removed" "0" "$(grep -c -- '--sport 53.*NFQUEUE\|--sport 53.*NFLOG' "$SB/ipt.rules")"
assert_eq "disable: foreign NFLOG stays" "1" "$(grep -cxF -- "$FOREIGN_NFLOG" "$SB/ipt.rules")"

# ---------- соединение держит маршрут ----------
# Путь решает первый пакет: пакеты соединения через WARP (ответный адрес —
# адрес туннеля) остаются в WARP, прочие установленные — мимо, и это раньше
# исключений. Вход в цепочку для них — свой: свой вход соединения мог пропасть.
printf 'GAME_WARP_ENABLED=0\n' > "$SB/z2k/config"; rm -f "$SB/ipt.rules"
printf '{"iface":"z2ktun0","id":"dev","addr_v4":"172.16.0.2","endpoint":{"v4":"8.6.112.0","h2":"162.159.198.2"}}\n' > "$SB/etc/device.json"
ready true ""; clearlogs; W enable >/dev/null 2>&1
STICKY='! -i z2ktun0 -m conntrack --ctstate RELATED,ESTABLISHED --ctrepldst 172.16.0.2/32'
assert_eq "sticky: WARP flow keeps its mark" "yes" "$(grep -qxF -- "-w -t mangle Z2K_WARP $STICKY -j MARK --set-xmark 0x989/0x989" "$SB/ipt.rules" && echo yes || echo no)"
assert_eq "sticky: other established flows keep their path" "yes" "$(grep -qxF -- '-w -t mangle Z2K_WARP -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN' "$SB/ipt.rules" && echo yes || echo no)"
_st=$(grep -nxF -- '-w -t mangle Z2K_WARP -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN' "$SB/ipt.rules" | head -1 | cut -d: -f1)
_ex=$(grep -nxF -- '-w -t mangle Z2K_WARP -m set --match-set z2k_warp_excl dst -j RETURN' "$SB/ipt.rules" | head -1 | cut -d: -f1)
assert_eq "sticky: decided before exclusions" "yes" "$([ -n "$_st" ] && [ -n "$_ex" ] && [ "$_st" -lt "$_ex" ] && echo yes || echo no)"
assert_eq "sticky: own entry into the chain" "1" "$(grep -cxF -- "-w -t mangle PREROUTING $STICKY -j Z2K_WARP" "$SB/ipt.rules")"
W policy-sync >/dev/null 2>&1
assert_eq "sticky: entry not duplicated by sync" "1" "$(grep -cxF -- "-w -t mangle PREROUTING $STICKY -j Z2K_WARP" "$SB/ipt.rules")"
# Новый адрес туннеля (перерегистрация) — старый вход уходит.
printf '{"iface":"z2ktun0","id":"dev","addr_v4":"172.16.0.3","endpoint":{"v4":"8.6.112.0","h2":"162.159.198.2"}}\n' > "$SB/etc/device.json"
W policy-sync >/dev/null 2>&1
assert_eq "sticky: stale address entry replaced" "0 1" "$(grep -c -- '--ctrepldst 172.16.0.2/32 -j Z2K_WARP' "$SB/ipt.rules") $(grep -c -- '--ctrepldst 172.16.0.3/32 -j Z2K_WARP' "$SB/ipt.rules")"
W disable >/dev/null 2>&1
assert_eq "sticky: entry removed on disable" "0" "$(grep -c -- 'PREROUTING .*--ctrepldst' "$SB/ipt.rules")"
printf '{"iface":"z2ktun0","id":"dev","endpoint":{"v4":"8.6.112.0","h2":"162.159.198.2"}}\n' > "$SB/etc/device.json"
rm -f "$SB/ipt.rules"

# ---------- IPv6 через туннель ----------
# Движок доказал IPv6 (addr6 в status.json) — IPv6 устройств уходит в туннель
# теми же режимами, что IPv4: своя цепочка в ip6tables, устройства по MAC,
# ip -6 rule в таблицу 989. Нет addr6 — всё IPv6 напрямую.
ready6() { printf '{"ready":true,"transport":"wg","endpoint":"8.6.112.0:2408","iface":"z2ktun0","addr":"172.16.0.2","addr6":"2606:4700:110:8a36::1","last_error":"","rx":1,"tx":1,"handshake_age":3,"pid":4242}\n' > "$SB/tmp/status.json"; }
has6() { grep -qxF -- "$1" "$SB/ipt6.rules" && echo yes || echo no; }
printf 'GAME_WARP_ENABLED=0\n' > "$SB/z2k/config"; rm -f "$SB/ipt.rules" "$SB/ipt6.rules"
printf '{"iface":"z2ktun0","id":"dev","addr_v4":"172.16.0.2","addr_v6":"2606:4700:110:8a36::1","endpoint":{"v4":"8.6.112.0","h2":"162.159.198.2"}}\n' > "$SB/etc/device.json"
mv "$SB/z2k/lists/warp/my.txt" "$SB/my.txt.keep"
printf '192.168.1.10\n' > "$SB/z2k/lists/warp/devices.txt"
printf '192.168.1.10 dev br0 lladdr AA:BB:CC:DD:EE:01 REACHABLE\n' > "$SB/neigh"
ready6; clearlogs; W enable >/dev/null 2>&1
S6='! -i z2ktun0 -m conntrack --ctstate RELATED,ESTABLISHED --ctrepldst 2606:4700:110:8a36::1/128'
assert_eq "ipv6 device: WARP flow keeps its mark" "yes" "$(has6 "-w -t mangle Z2K_WARP $S6 -j MARK --set-xmark 0x989/0x989")"
assert_eq "ipv6 device: exclusions first" "yes yes" "$(has6 '-w -t mangle Z2K_WARP -m set --match-set z2k_warp_excl6 dst -j RETURN') $(has6 '-w -t mangle Z2K_WARP -m set --match-set z2k_warp_xdns6 dst -j RETURN')"
assert_eq "ipv6 device: non-internet and own networks direct" "yes yes" "$(has6 '-w -t mangle Z2K_WARP ! -d 2000::/3 -j RETURN') $(has6 '-w -t mangle Z2K_WARP -m set --match-set z2k_warp_lan6 dst -j RETURN')"
assert_eq "ipv6 device: device marked by MAC" "yes" "$(has6 '-w -t mangle Z2K_WARP -m set --match-set z2k_warp_src6 src -j MARK --set-xmark 0x989/0x989')"
assert_eq "ipv6 device: entries" "yes yes yes" "$(has6 '-w -t mangle PREROUTING -m set --match-set z2k_warp_src6 src -j Z2K_WARP') $(has6 '-w -t mangle PREROUTING -m set --match-set z2k_warp6 dst -j Z2K_WARP') $(has6 "-w -t mangle PREROUTING $S6 -j Z2K_WARP")"
assert_eq "ipv6 device: device MAC loaded" "yes" "$(grep -q 'add z2k_warp_src6_new aa:bb:cc:dd:ee:01' "$SB/ipset.log" && echo yes || echo no)"
assert_eq "ipv6 device: route in table 989" "yes yes" "$(grep -q '^-6 route replace default dev z2ktun0 table 989' "$SB/ip.log" && echo yes || echo no) $(grep -q '^-6 rule add pref 90 fwmark 0x989/0x989 table 989' "$SB/ip.log" && echo yes || echo no)"
assert_eq "ipv6 sync: sticky entry kept, not re-added" "0" "$(clearlogs; W policy-sync >/dev/null 2>&1; grep -c -- '-D PREROUTING .*ctrepldst' "$SB/ipt6.log")"
assert_eq "ipv6 device: status says ipv6=1" "1" "$(W status 2>/dev/null | grep -c ' ipv6=1')"
# Синхронизация не плодит входы и не пересобирает цепочку.
clearlogs; W policy-sync >/dev/null 2>&1
assert_eq "ipv6 sync: entries not duplicated" "1" "$(grep -cxF -- '-w -t mangle PREROUTING -m set --match-set z2k_warp_src6 src -j Z2K_WARP' "$SB/ipt6.rules")"
assert_eq "ipv6 sync: chain not rebuilt" "0" "$(grep -c -- '-t mangle -F Z2K_WARP' "$SB/ipt6.log")"
# Туннель перестал возить IPv6 — метки и маршрут IPv6 снимаются, IPv4 цел.
ready true ""; clearlogs; W policy-sync >/dev/null 2>&1
assert_eq "ipv6 lost: entries removed" "0" "$(grep -c -- 'PREROUTING .*-j Z2K_WARP' "$SB/ipt6.rules")"
assert_eq "ipv6 lost: chain emptied" "0" "$(grep -c -- '^-w -t mangle Z2K_WARP ' "$SB/ipt6.rules")"
assert_eq "ipv6 lost: rule removed" "yes" "$(grep -q '^-6 rule del fwmark 0x989/0x989 table 989' "$SB/ip.log" && echo yes || echo no)"
assert_eq "ipv6 lost: IPv4 device routing intact" "1" "$(grep -cxF -- '-w -t mangle PREROUTING -m set --match-set z2k_warp_src src -j Z2K_WARP' "$SB/ipt.rules")"
# Весь трафик сети: входы с LAN и клиентов WG-сервера с ULA.
rm -f "$SB/z2k/lists/warp/devices.txt"; ready6; clearlogs; W policy-sync >/dev/null 2>&1
assert_eq "ipv6 all: LAN and native VPN entries" "yes yes" "$(has6 '-w -t mangle PREROUTING -i br+ -j Z2K_WARP') $(has6 '-w -t mangle PREROUTING -s fc00::/7 -i nwg+ -j Z2K_WARP')"
assert_eq "ipv6 all: device entry gone" "0" "$(grep -c -- 'z2k_warp_src6 src -j Z2K_WARP' "$SB/ipt6.rules")"
# Списки: IPv6-адреса из списка и исключений — в свои наборы.
printf '2a00:1450::/32\nexample.com\n' > "$SB/z2k/lists/warp/my.txt"
printf '2a02:6b8::/32\n' > "$SB/z2k/lists/warp/exclude.txt"
clearlogs; W ipset >/dev/null 2>&1
assert_eq "ipv6 lists: list address loaded" "1" "$(grep -c 'add z2k_warp6_new 2a00:1450::/32' "$SB/ipset.log")"
assert_eq "ipv6 lists: exclusion loaded" "1" "$(grep -c 'add z2k_warp_excl6_new 2a02:6b8::/32' "$SB/ipset.log")"
assert_eq "ipv6 lists: not in IPv4 set" "0" "$(grep -c 'add z2k_warp_new 2a00' "$SB/ipset.log")"
assert_eq "ipv6 lists: whole-network entry gone" "0" "$(grep -c -- 'PREROUTING -i br+ -j Z2K_WARP' "$SB/ipt6.rules")"
# Выключение: и правила устройств от warpd, и цепочка, и наборы z2kd6_.
echo '-w -t mangle PREROUTING -m mac --mac-source AA:BB:CC:DD:EE:01 -m set --match-set z2kd6_192.168.1.10 dst -j Z2K_WARP' >> "$SB/ipt6.rules"
touch "$SB/client-set6" "$SB/ip6.delete.fail" "$SB/ip6.flush.fail"
clearlogs
rc=0; W disable >/dev/null 2>&1 || rc=$?
assert_eq "ipv6 disable: cleanup failure reported" "1" "$rc"
assert_eq "ipv6 disable: preference remains off" "0" "$(flag)"
assert_eq "ipv6 disable: pending cleanup kept" "yes" "$([ -f "$SB/tmp/disable-pending" ] && echo yes)"
assert_eq "ipv6 disable: injected deletion failure leaves the jump" "1" "$(grep -c -- 'z2kd6_.* -j Z2K_WARP' "$SB/ipt6.rules")"
rm -f "$SB/ip6.delete.fail"
rc=0; W selfheal >/dev/null 2>&1 || rc=$?
assert_eq "ipv6 disable: isolated route flush failure reported" "1" "$rc"
assert_eq "ipv6 disable: failed route flush leaves the route" "yes" "$([ -f "$SB/route6" ] && echo yes)"
rm -f "$SB/ip6.flush.fail"
clearlogs
rc=0; W selfheal >/dev/null 2>&1 || rc=$?
assert_eq "ipv6 disable: retry succeeds" "0" "$rc"
assert_eq "ipv6 disable: retry clears pending" "no" "$([ -f "$SB/tmp/disable-pending" ] && echo yes || echo no)"
assert_eq "ipv6 disable: retry removes the route" "no" "$([ -f "$SB/route6" ] && echo yes || echo no)"
assert_eq "ipv6 disable: retry does not start the daemon" "0" "$(grep -c '^start' "$SB/s51.log")"
assert_eq "ipv6 disable: every jump removed" "0" "$(grep -c -- '-j Z2K_WARP' "$SB/ipt6.rules")"
assert_eq "ipv6 disable: chain deleted" "1" "$(grep -c -- '-t mangle -X Z2K_WARP' "$SB/ipt6.log")"
assert_eq "ipv6 disable: warpd IPv6 set destroyed" "1" "$(grep -c '^destroy z2kd6_192.168.1.10' "$SB/ipset.log")"
rm -f "$SB/client-set6" "$SB/neigh" "$SB/z2k/lists/warp/exclude.txt" "$SB/ipt6.rules" "$SB/ipt.rules"
mv "$SB/my.txt.keep" "$SB/z2k/lists/warp/my.txt"
printf '{"iface":"z2ktun0","id":"dev","endpoint":{"v4":"8.6.112.0","h2":"162.159.198.2"}}\n' > "$SB/etc/device.json"

# ---------- selfheal ----------
printf 'GAME_WARP_ENABLED=1\n' > "$SB/z2k/config"; touch "$SB/s51.running"; clearlogs
ready true ""; W selfheal >/dev/null 2>&1
assert_eq "selfheal ready: route asserted" "1" "$(grep -c 'route replace default dev z2ktun0 table 989' "$SB/ip.log")"
assert_eq "selfheal ready: missing return FORWARD rule triggers live hook" "1" "$(grep -c '^iptables filter$' "$SB/warp-hook.log")"
touch "$SB/hook.fail"
rc=0; W selfheal >/dev/null 2>&1 || rc=$?
assert_eq "selfheal сообщает об отказе восстановления FORWARD" 1 "$rc"
rm -f "$SB/hook.fail"
clearlogs; ready false no_endpoint; W selfheal >/dev/null 2>&1
assert_eq "selfheal dead: MARK removed (fail open)" "1" "$(grep -c -- '-D PREROUTING -m set --match-set z2k_warp dst' "$SB/ipt.log")"
clearlogs; rm -f "$SB/s51.running"; ready true ""; W selfheal >/dev/null 2>&1
assert_eq "selfheal: daemon down → started" "1" "$(grep -c '^start' "$SB/s51.log")"
printf 'GAME_WARP_ENABLED=0\n' > "$SB/z2k/config"; clearlogs; W selfheal >/dev/null 2>&1
assert_eq "selfheal: mode off → no-op" "0" "$(cat "$SB/ip.log" "$SB/s51.log" 2>/dev/null | wc -l | tr -d ' ')"
# Движок исчез без «stopped» в логе (SIGKILL/OOM) — selfheal оставляет след с pid
# из status.json ДО перезапуска; после штатной остановки следа нет.
printf 'GAME_WARP_ENABLED=1\n' > "$SB/z2k/config"; clearlogs; rm -f "$SB/s51.running"; ready true ""
printf '2026-09-02 13:57:18 ladder: wg:8.6.112.0:2408 ok (8.6.112.0:2408)\n' > "$SB/tmp/engine.log"
W selfheal >/dev/null 2>&1
assert_eq "selfheal: тихая смерть → след в логе движка с pid" "1" "$(grep -c 'исчез без остановки (pid 4242)' "$SB/tmp/engine.log")"
assert_eq "selfheal: тихая смерть → всё равно перезапуск" "1" "$(grep -c '^start' "$SB/s51.log")"
clearlogs; rm -f "$SB/s51.running"
printf '2026-09-02 13:57:18 ladder: wg:8.6.112.0:2408 ok\n2026-09-02 14:00:00 stopped\n' > "$SB/tmp/engine.log"
W selfheal >/dev/null 2>&1
assert_eq "selfheal: штатный stop → следа нет" "0" "$(grep -c 'исчез без остановки' "$SB/tmp/engine.log")"

# ---------- status ----------
printf 'GAME_WARP_ENABLED=1\n' > "$SB/z2k/config"; ready true ""
st=$(W status 2>/dev/null)
assert_eq "status: installed/enabled/ready" "installed=1 enabled=1 ready=1" "$(printf '%s' "$st" | grep -o 'installed=[01] enabled=[01] ready=[01]')"
assert_eq "status: transport+endpoint" "transport=wg endpoint=8.6.112.0:2408" "$(printf '%s' "$st" | grep -o 'transport=[a-z0-9]* endpoint=[0-9.:]*')"
assert_eq "status: edge location and RTT" "edge_colo=FRA edge_country=DE edge_rtt_ms=28" "$(printf '%s' "$st" | grep -o 'edge_colo=FRA edge_country=DE edge_rtt_ms=28')"
rm -f "$SB/tmp/status.json"
st=$(W status 2>/dev/null)
assert_eq "status: no status file → ready=0" "ready=0" "$(printf '%s' "$st" | grep -o 'ready=[01]')"
ready false "handshake timeout: peer unreachable"
st=$(W status 2>/dev/null)
assert_eq "status: пробелы в last_error заменяются на подчёркивания" "error=handshake_timeout:_peer_unreachable" "$(printf '%s' "$st" | grep -o ' error=[^ ]*' | tr -d ' ')"
rm -f "$SB/tmp/status.json"

# ---------- весь трафик: WARP включён, ничего не выбрано ----------
# Решение владельца 11.10.2026: включённый WARP без выбранных устройств и без
# включённых списков заворачивает весь интернет-трафик локальной сети. Вход в
# цепочку — только с сегментов LAN (br+) и с частных адресов клиентов WG-сервера
# (nwg+); с WAN — никогда, иначе ответы из интернета ушли бы в туннель.
# Стаб iptables не умеет -F, поэтому состояние правил чистим перед прогонами.
allrules() { grep -cxF -- "$1" "$SB/ipt.rules" 2>/dev/null || true; }
scope() { W status 2>/dev/null | grep -o 'scope=[a-z]*'; }
# Правила цепочки: стаб не умеет -F, а enable синхронизирует дважды, поэтому
# проверяем наличие, а не число (в живом коде цепочку чистит -F перед заливкой).
hasrule() { [ "$(allrules "$1")" -gt 0 ] && echo yes || echo no; }
BR='-w -t mangle PREROUTING -i br+ -j Z2K_WARP'
mv "$SB/z2k/lists/warp/my.txt" "$SB/my.txt.keep"
printf 'GAME_WARP_ENABLED=0\n' > "$SB/z2k/config"
rm -f "$SB/ipt.rules"; clearlogs; ready true ""
W enable >/dev/null 2>&1
assert_eq "all: LAN bridges enter the gate" "1" "$(allrules "$BR")"
assert_eq "all: native VPN clients enter only from private sources" "4" \
    "$(grep -c -- '^-w -t mangle PREROUTING -i nwg+ -s [0-9./]* -j Z2K_WARP$' "$SB/ipt.rules")"
assert_eq "all: no unconditional entry, WAN never enters" "0" "$(allrules '-w -t mangle PREROUTING -j Z2K_WARP')"
assert_eq "all: chain marks the rest after local returns" "yes" "$(hasrule '-w -t mangle Z2K_WARP -j MARK --set-xmark 0x989/0x989')"
assert_eq "all: LAN destinations stay direct" "yes" "$(hasrule '-w -t mangle Z2K_WARP -d 192.168.0.0/16 -j RETURN')"
assert_eq "all: multicast stays direct" "yes" "$(hasrule '-w -t mangle Z2K_WARP -d 224.0.0.0/3 -j RETURN')"
assert_eq "all: status reports scope" "scope=all" "$(scope)"
# Клиенты WDTT — только по своему тумблеру. Локальные адреса обязаны уйти
# напрямую РАНЬШЕ их маркировки: удалённому клиенту нужен доступ к дому.
WD='-w -t mangle PREROUTING -i wdtt0 -j Z2K_WARP'
assert_eq "all: WDTT clients stay out without their opt-in" "0" "$(allrules "$WD")"
printf 'GAME_WARP_ENABLED=1\nZ2K_WARP_WDTT=1\n' > "$SB/z2k/config"
rm -f "$SB/ipt.rules"; W policy-sync >/dev/null 2>&1
assert_eq "all: WDTT opt-in lets WDTT clients in" "1" "$(allrules "$WD")"
assert_eq "all: WDTT clients marked by ingress" "yes" "$(hasrule '-w -t mangle Z2K_WARP -i wdtt0 -j MARK --set-xmark 0x989/0x989')"
_lan=$(grep -nxF -- '-w -t mangle Z2K_WARP -d 192.168.0.0/16 -j RETURN' "$SB/ipt.rules" | head -1 | cut -d: -f1)
_wd=$(grep -nxF -- '-w -t mangle Z2K_WARP -i wdtt0 -j MARK --set-xmark 0x989/0x989' "$SB/ipt.rules" | head -1 | cut -d: -f1)
assert_eq "all: home LAN stays direct before WDTT marking" "yes" "$([ -n "$_lan" ] && [ -n "$_wd" ] && [ "$_lan" -lt "$_wd" ] && echo yes || echo no)"
printf 'GAME_WARP_ENABLED=1\n' > "$SB/z2k/config"
W policy-sync >/dev/null 2>&1
assert_eq "all: WDTT opt-out removes their entry" "0" "$(allrules "$WD")"
assert_eq "all: LAN entry survives the WDTT switch" "1" "$(allrules "$BR")"
W disable >/dev/null 2>&1
assert_eq "all: disable detaches LAN entries" "0" "$(allrules "$BR")"
assert_eq "all: status off when disabled" "scope=off" "$(scope)"

# Переход «весь трафик → списки» обязан снять входы с LAN: цепочка режима
# списков без устройств кончается безусловным -j MARK и завернула бы всё.
rm -f "$SB/ipt.rules"; ready true ""; W enable >/dev/null 2>&1
mv "$SB/my.txt.keep" "$SB/z2k/lists/warp/my.txt"
W enable >/dev/null 2>&1
assert_eq "all → lists: LAN entries removed" "0" "$(allrules "$BR")"
assert_eq "all → lists: status reports lists" "scope=lists" "$(scope)"
mv "$SB/z2k/lists/warp/my.txt" "$SB/my.txt.keep"

# Выбор человека решает, а не содержимое ipset: выбранный, но ещё не скачанный
# игровой список и включённый пустой свой список — это режим списков.
printf 'somegame\n' > "$SB/z2k/lists/warp/.enabled"
rm -f "$SB/ipt.rules"; ready true ""; W enable >/dev/null 2>&1
assert_eq "all: selected but missing game list keeps list mode" "0" "$(allrules "$BR")"
rm -f "$SB/z2k/lists/warp/.enabled"
: > "$SB/z2k/lists/warp/empty.txt"
rm -f "$SB/ipt.rules"; ready true ""; W enable >/dev/null 2>&1
assert_eq "all: enabled empty own list keeps list mode" "0" "$(allrules "$BR")"
rm -f "$SB/z2k/lists/warp/empty.txt"
printf 'aa:bb:cc:dd:ee:ff\n' > "$SB/z2k/lists/warp/devices.txt"
rm -f "$SB/ipt.rules"; ready true ""; W enable >/dev/null 2>&1
assert_eq "all: selected device means device mode" "0" "$(allrules "$BR")"
assert_eq "all: status reports devices" "scope=devices" "$(scope)"
rm -f "$SB/z2k/lists/warp/devices.txt"
mv "$SB/my.txt.keep" "$SB/z2k/lists/warp/my.txt"
W disable >/dev/null 2>&1; rm -f "$SB/ipt.rules"

# ---------- remove ----------
ready true ""; W enable >/dev/null 2>&1; clearlogs
rc=0; W remove >/dev/null 2>&1 || rc=$?
assert_eq "remove: rc 0" "0" "$rc"
assert_eq "remove: binary gone" "no" "$([ -e "$SB/sbin/z2k-warpd" ] && echo yes || echo no)"
assert_eq "remove: device.json kept" "yes" "$([ -s "$SB/etc/device.json" ] && echo yes || echo no)"
assert_eq "remove: flag 0" "0" "$(flag)"
assert_eq "remove: S51 stopped" "1" "$(grep -c '^stop' "$SB/s51.log")"
# Наборы z2k: списки, устройства и оба набора исключений (адреса и домены).
for _set in z2k_warp z2k_warp_src z2k_warp_excl z2k_warp_xdns; do
    assert_eq "remove: ipset $_set destroyed" "1" "$(grep -cx "destroy $_set" "$SB/ipset.log")"
done
assert_eq "remove: client DNS set destroyed" "1" "$(grep -c '^destroy z2kd_192.168.1.10' "$SB/ipset.log")"

# ---------- migrate: зачистка usque — наше всегда, чужое никогда ----------
# Наши следы по имени (z2k-usque, session.conf в нашем каталоге, стампы)
# сносятся всегда; пакет usque-keenetic — только при уликах, что его принёс
# z2k (S51usque без +x: старый init снимал бит; или наши следы рядом). Чужой
# живой пакет (S51usque с +x, без наших следов) не трогаем. Маркера нет:
# улики уходят вместе с зачисткой, повторный прогон чужое не тронет.
cat > "$SB/bin/opkg" <<EOF
#!/bin/sh
echo "\$*" >> "$SB/opkg.log"
case "\$1" in list-installed) [ -f "$SB/pkg.installed" ] && echo "usque-keenetic - 1.0" ;; remove) rm -f "$SB/pkg.installed" ;; esac
exit 0
EOF
chmod +x "$SB/bin/opkg"
MIG() {
    Z2K_STUB_PATH="$SB/bin" ZAPRET2_DIR="$SB/z2k" WARP_LISTS_DIR="$SB/z2k/lists/warp" WARP_DEVICE="$SB/etc/device.json" \
        WARP_LEGACY_BIN="$SB/sbin/z2k-usque" WARP_LEGACY_INIT="$SB/initd/S51usque" WARP_LEGACY_DIR="$SB/etc/z2k-warp-legacy" \
        WARP_PURGE_MARK="$SB/etc/z2k-warp-legacy/.usque-purged" \
        sh "$SB/z2k/z2k-warp.sh" migrate >/dev/null 2>&1
}
mkdir -p "$SB/etc/z2k-warp-legacy" "$SB/initd"

cat > "$SB/bin/ndmc" <<EOF
#!/bin/sh
echo "\$2" >> "$SB/ndmc.log"
EOF
chmod +x "$SB/bin/ndmc"
# (а) наследие z2k: бинарь, снятый нами бит на S51usque, session.conf, iface, стампы, пакет стоит
touch "$SB/sbin/z2k-usque" "$SB/initd/S51usque" "$SB/etc/z2k-warp-legacy/session.conf" "$SB/z2k/.z2k-warp-kick" "$SB/pkg.installed"
echo opkgtun1 > "$SB/etc/z2k-warp-legacy/iface"
chmod -x "$SB/initd/S51usque"; rm -f "$SB/opkg.log" "$SB/ndmc.log"
MIG
assert_eq "migrate(ours): NDM interface removed by our recorded name" "1" "$(grep -c '^no interface OpkgTun1$' "$SB/ndmc.log")"
assert_eq "migrate(ours): NDM config saved" "1" "$(grep -c '^system configuration save$' "$SB/ndmc.log")"
assert_eq "migrate(ours): iface record removed after NDM" "no" "$([ -e "$SB/etc/z2k-warp-legacy/iface" ] && echo yes || echo no)"
assert_eq "migrate(ours): usque binary removed" "no" "$([ -e "$SB/sbin/z2k-usque" ] && echo yes || echo no)"
assert_eq "migrate(ours): S51usque removed" "no" "$([ -e "$SB/initd/S51usque" ] && echo yes || echo no)"
assert_eq "migrate(ours): session.conf removed" "no" "$([ -e "$SB/etc/z2k-warp-legacy/session.conf" ] && echo yes || echo no)"
assert_eq "migrate(ours): kick stamp removed" "no" "$([ -e "$SB/z2k/.z2k-warp-kick" ] && echo yes || echo no)"
assert_eq "migrate(ours): package removed" "1" "$(grep -c '^remove usque-keenetic' "$SB/opkg.log")"
assert_eq "migrate(ours): device.json untouched" "yes" "$([ -s "$SB/etc/device.json" ] && echo yes || echo no)"
assert_eq "migrate(ours): user list untouched" "yes" "$([ -s "$SB/z2k/lists/warp/my.txt" ] && echo yes || echo no)"

# (б) после зачистки юзер ставит usque-keenetic сам (+x, наших следов нет) — не трогаем
touch "$SB/pkg.installed" "$SB/initd/S51usque"; chmod +x "$SB/initd/S51usque"; rm -f "$SB/opkg.log"
MIG
assert_eq "migrate(after purge): foreign package kept" "0" "$([ -f "$SB/opkg.log" ] && grep -c '^remove' "$SB/opkg.log" || echo 0)"
assert_eq "migrate(after purge): foreign S51usque kept" "yes" "$([ -e "$SB/initd/S51usque" ] && echo yes || echo no)"

# (в) то же на свежем роутере, где z2k никогда WARP не ставил; чужой OpkgTun не трогаем
rm -f "$SB/opkg.log" "$SB/ndmc.log"
MIG
assert_eq "migrate(foreign): no ndmc calls (foreign OpkgTun untouched)" "0" "$([ -f "$SB/ndmc.log" ] && wc -l < "$SB/ndmc.log" | tr -d ' ' || echo 0)"
assert_eq "migrate(foreign): package kept" "0" "$([ -f "$SB/opkg.log" ] && grep -c '^remove' "$SB/opkg.log" || echo 0)"
assert_eq "migrate(foreign): S51usque kept" "yes" "$([ -e "$SB/initd/S51usque" ] && echo yes || echo no)"

# (г) наши следы рядом с исполняемым S51usque (эпоха r-61.x, до нашего init) — улика, сносим
touch "$SB/etc/z2k-warp-legacy/session.conf"; rm -f "$SB/opkg.log"
MIG
assert_eq "migrate(r-61 era): package removed on our evidence" "1" "$(grep -c '^remove usque-keenetic' "$SB/opkg.log")"
assert_eq "migrate(r-61 era): evidence consumed" "no" "$([ -e "$SB/etc/z2k-warp-legacy/session.conf" ] && echo yes || echo no)"
# …и сразу следом юзер ставит пакет снова — улик больше нет, не трогаем
touch "$SB/pkg.installed" "$SB/initd/S51usque"; chmod +x "$SB/initd/S51usque"; rm -f "$SB/opkg.log"
MIG
assert_eq "migrate(re-added by user): package kept" "0" "$([ -f "$SB/opkg.log" ] && grep -c '^remove' "$SB/opkg.log" || echo 0)"

# (д) любой наш артефакт — улика, и потребляется за один прогон: стамп
# старого z2k-warp.sh пишется только когда z2k сам гонял usque.
touch "$SB/z2k/.z2k-warp-reg"; rm -f "$SB/opkg.log"
MIG
assert_eq "migrate(stamp): our stamp removed" "no" "$([ -e "$SB/z2k/.z2k-warp-reg" ] && echo yes || echo no)"
touch "$SB/sbin/z2k-usque"
MIG
assert_eq "migrate(after purge): z2k-usque binary still removed" "no" "$([ -e "$SB/sbin/z2k-usque" ] && echo yes || echo no)"

printf "\nPASSED: %d\nFAILED: %d\n" "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
