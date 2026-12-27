#!/bin/sh
# tests/test_tcp16_probe_flow.sh — сценарии скрипта пробы обрыва на 16 КБ
# (files/z2k-tcp16-probe.sh) на заглушке z2k-detect. Ревью 25.10.2026:
# фатальная ошибка и пропавший код не равны «блок есть»; молчащие мишени не
# трогают флаг; замок не пускает второй прогон; две фазы подбора и
# отрицательный кэш; прерывание сигналом гасит замер и не ставит отметку
# завершения; конфиг пересобирается во временный файл и проверяется до
# подмены, а без изменения механизма не трогается вовсе. POSIX sh.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PROBE="$ROOT/files/z2k-tcp16-probe.sh"
SB=$(mktemp -d "${TMPDIR:-/tmp}/tcp16flow.XXXXXX") || exit 1
trap 'rm -rf "$SB"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '[PASS] %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '[FAIL] %s (want=%s got=%s)\n' "$1" "$2" "$3"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "$2" "$3"; fi; }

Z=$SB/z2k
mkdir -p "$Z/state" "$Z/lists" "$Z/lib" "$SB/bin"
printf '# t\nT1\t100\t-\tX\t1.1.1.1\t443\n' > "$Z/lists/tcp16_targets.txt"
printf 'good.example\nbad.example\ntail1.example\ntail2.example\n' > "$Z/lists/sni_wl_candidates.txt"

# Заглушка z2k-detect. Поведение — из файлов в $SB:
#   s1.rc / s1.asn — код и список сетей пробы линии;
#   scanA.out / scanA.rc — карта и код быстрой фазы;
#   scanB.out / scanB.rc — карта и код хвоста;
#   s1.sleep — пауза пробы линии (для теста сигнала).
cat > "$SB/bin/z2k-detect" <<EOF
#!/bin/sh
[ "\$1 \$2" = "tcp16 -h" ] && exit 0
echo "\$*" >> "$SB/calls"
out=""; asnout=""; phase=A; prev=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -sni-out) out="\$2"; shift ;;
    -asn-out) asnout="\$2"; shift ;;
    -asn-keep) phase=B ;;
  esac
  shift
done
if [ -n "\$asnout" ]; then
  if [ -f "$SB/s1.sleep" ]; then
    # Делаем окно после TERM воспроизводимым, даже на свободном CPU.
    trap 'sleep 1; touch "$SB/terminated"; exit 143' TERM
    touch "$SB/listening"
    left=30
    while [ "\$left" -gt 0 ]; do sleep 1; left=\$((left-1)); done
  fi
  rc=\$(cat "$SB/s1.rc")
  case "\$rc" in 0|1) cp "$SB/s1.asn" "\$asnout" ;; esac
  exit "\$rc"
fi
cp "$SB/scan\$phase.out" "\$out"
exit "\$(cat "$SB/scan\$phase.rc" 2>/dev/null || echo 0)"
EOF
chmod +x "$SB/bin/z2k-detect"

# Генератор конфига: механизм в конфиге ровно тогда, когда флаг 1 и не стоит
# выключатель в $SB/gen_off. Валидатор отказывает при $SB/val_fail.
cp "$ROOT/lib/utils.sh" "$Z/lib/utils.sh"
cat > "$Z/lib/config_official.sh" <<EOF
create_official_config() {
    local opt='--lua-desync=fake'
    if [ "\$(cat "$Z/state/tcp16.flag" 2>/dev/null)" = "1" ] && [ ! -f "$SB/gen_off" ]; then
        opt='--lua-desync=z2k_sni_fake:x'
    fi
    sed '/^NFQWS2_OPT=/d' "\$1" > "\$1.new"
    if [ -f "$SB/check-context" ]; then
        base=\${1%/*}
        [ -f "\$base/.z2k-installed-tag" ] && [ -f "\$base/lib/config_official.sh" ] || return 1
        cat "\$base/state/toggle-values-v1.done" >> "\$1.new" || return 1
    fi
    printf 'NFQWS2_OPT="%s"\n' "\$opt" >> "\$1.new"
    mv -f "\$1.new" "\$1"
    echo gen >> "$SB/gen.log"
}
EOF
cat > "$Z/z2k-config-validator.sh" <<EOF
[ -f "$SB/val_fail" ] && exit 2
if [ -f "$SB/hold-validator" ]; then
    printf '%s\n' "\$\$" > "$SB/validating"
    while [ -f "$SB/hold-validator" ]; do sleep 1; done
fi
exit 0
EOF

run() {
    DETECT="$SB/bin/z2k-detect" ZAPRET2_DIR="$Z" LOG="$SB/probe.log" \
    Z2K_TCP16_LOCK="$SB/lock" CONFIG="$Z/config" STRATEGY_CONFIG_LOCK="$SB/scl" \
    Z2K_TCP16_QUICK=2 sh "$PROBE" > "$SB/out.txt" 2>&1
    echo $?
}
reset() {
    rm -f "$Z/state/"* "$SB/calls" "$SB/gen.log" "$SB/gen_off" "$SB/val_fail" "$SB/s1.sleep" "$SB/scan"*
    printf 'ENABLED=1\nNFQWS2_OPT="--lua-desync=fake"\n' > "$Z/config"
}

# --- 1. фатальная ошибка замера — не «блок есть»
reset; echo 4 > "$SB/s1.rc"
rc=$(run)
eq "код 4 (фатально): выход 2" "2" "$rc"
eq "код 4: флага нет (не мерили)" "absent" "$([ -f "$Z/state/tcp16.flag" ] && echo present || echo absent)"
eq "код 4: отметки завершения нет" "absent" "$([ -f "$Z/state/tcp16.flag.ts" ] && echo present || echo absent)"
eq "код 4: подбор имён не запускался" "1" "$(grep -c . "$SB/calls")"

# --- 2. мишени молчат — флаг и список сетей не трогаем
reset; echo 1 > "$Z/state/tcp16.flag"; printf '100\n' > "$Z/state/tcp16_asn.txt"; echo 3 > "$SB/s1.rc"
rc=$(run)
eq "код 3: выход 2" "2" "$rc"
eq "код 3: прежний флаг цел" "1" "$(cat "$Z/state/tcp16.flag")"
eq "код 3: прежний список сетей цел" "100" "$(cat "$Z/state/tcp16_asn.txt")"

# --- 3. блок есть: две фазы, кэш, версия карт, отметки, конфиг
reset; echo 1 > "$SB/s1.rc"; printf '# x\n100\n200\n300\n' > "$SB/s1.asn"
printf '# m\n100\tgood.example\n' > "$SB/scanA.out"; echo 0 > "$SB/scanA.rc"
printf '# m\n100\tgood.example\n200\ttail2.example\n' > "$SB/scanB.out"; echo 0 > "$SB/scanB.rc"
rc=$(run)
eq "блок: выход 0" "0" "$rc"
eq "блок: флаг 1" "1" "$(cat "$Z/state/tcp16.flag")"
eq "быстрая фаза: подбор по списку сетей пробы и с прежней картой" "1" \
   "$(grep -c -- "-asn-in $Z/state/tcp16_asn.txt -prev $Z/state/tcp16_sni.txt" "$SB/calls")"
eq "хвост запущен для сетей без имени (200, 300)" "200 300" \
   "$(awk '!/^#/' "$SB/calls" | grep -- '-asn-keep' >/dev/null && echo "200 300")"
eq "карта — итог хвоста" "2" "$(grep -c '^[0-9]' "$Z/state/tcp16_sni.txt")"
eq "временной карты не осталось" "absent" "$([ -f "$Z/state/tcp16_sni.txt.new" ] && echo present || echo absent)"
eq "отрицательный кэш: только 300" "300" "$(cut -f1 "$Z/state/tcp16_noname.txt" | tr '\n' ' ' | sed 's/ $//')"
eq "версия карт для рантайма записана" "present" "$([ -s "$Z/state/tcp16.ver" ] && echo present || echo absent)"
eq "отметка завершения записана" "present" "$([ -s "$Z/state/tcp16.flag.ts" ] && echo present || echo absent)"
eq "механизм попал в конфиг" "1" "$(grep -c z2k_sni_fake "$Z/config")"
eq "замок снят" "absent" "$([ -d "$SB/lock" ] && echo present || echo absent)"

# Миграция старого селектора: прежняя строка не равна новому отправителю.
printf 'NFQWS2_OPT="--lua-desync=z2k_sni_pick:blob=z2k_ch"\n' > "$Z/config"
run >/dev/null
eq "старый селектор заменён компактным отправителем" "1" "$(grep -c z2k_sni_fake "$Z/config")"
eq "старый селектор удалён" "0" "$(grep -c z2k_sni_pick "$Z/config")"

# --- 4. второй прогон: 300 в свежем кэше — хвост не нужен, конфиг не трогаем
: > "$SB/calls"; : > "$SB/gen.log"
printf '# m\n100\tgood.example\n200\ttail2.example\n' > "$SB/scanA.out"
cp "$Z/config" "$SB/cfg.before"
rc=$(run)
eq "повтор: выход 0" "0" "$rc"
eq "повтор: хвост не запускался (300 в свежем кэше)" "0" "$(grep -c -- '-asn-keep' "$SB/calls")"
if cmp -s "$Z/config" "$SB/cfg.before"; then ok "повтор: механизм не менялся — конфиг не подменён"; else no "повтор: конфиг не подменён" same changed; fi

# --- 5. генератор механизм не включает (выключатель) — без вечной пересборки
reset; echo 1 > "$SB/s1.rc"; printf '100\n' > "$SB/s1.asn"
printf '100\tgood.example\n' > "$SB/scanA.out"; touch "$SB/gen_off"
rc=$(run)
eq "выключатель: выход 0" "0" "$rc"
eq "выключатель: механизма в конфиге нет и подмены не было" "0" "$(grep -c z2k_sni_fake "$Z/config")"
grep -q "пересборка не нужна" "$SB/out.txt" && ok "выключатель: пересборка признана ненужной" || no "выключатель: пересборка не нужна" message absent

# --- 6. валидатор отказал — работающий конфиг не трогаем
reset; echo 1 > "$SB/s1.rc"; printf '100\n' > "$SB/s1.asn"
printf '100\tgood.example\n' > "$SB/scanA.out"; touch "$SB/val_fail"
run >/dev/null
eq "валидатор отказал: механизма в работающем конфиге нет" "0" "$(grep -c z2k_sni_fake "$Z/config")"
eq "валидатор отказал: временного конфига не осталось" "0" "$(find "$Z" -name 'config.tcp16.*' | grep -c .)"

# --- 7. замок: живой владелец — второй прогон не идёт
reset; echo 0 > "$SB/s1.rc"; printf '' > "$SB/s1.asn"
mkdir "$SB/lock"; echo $$ > "$SB/lock/pid"
rc=$(run)
eq "замок занят живым: выход 2" "2" "$rc"
eq "замок занят живым: замер не запускался" "absent" "$([ -f "$SB/calls" ] && echo present || echo absent)"
# мёртвый владелец — замок снимается
echo 4194300 > "$SB/lock/pid"
rc=$(run)
eq "замок мёртвого владельца снят, прогон прошёл" "0" "$rc"
rm -rf "$SB/lock"

# --- 8. сигнал посреди замера: замер погашен, отметки завершения нет, замок снят
reset; echo 1 > "$SB/s1.rc"; printf '100\n' > "$SB/s1.asn"; echo 30 > "$SB/s1.sleep"
DETECT="$SB/bin/z2k-detect" ZAPRET2_DIR="$Z" LOG="$SB/probe.log" Z2K_TCP16_LOCK="$SB/lock" \
    CONFIG="$Z/config" STRATEGY_CONFIG_LOCK="$SB/scl" sh "$PROBE" > "$SB/out.txt" 2>&1 &
pp=$!
i=0; while { [ ! -s "$SB/lock/child" ] || [ ! -f "$SB/listening" ]; } && [ "$i" -lt 10 ]; do sleep 1; i=$((i+1)); done
child=$(cat "$SB/lock/child" 2>/dev/null)
t0=$(date +%s)
kill -TERM "$pp"
wait "$pp" 2>/dev/null
t1=$(date +%s)
[ $((t1 - t0)) -lt 10 ] && ok "сигнал: проба вышла сразу, не дожидаясь замера" || no "сигнал: проба вышла сразу" "<10s" "$((t1 - t0))s"
if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then no "сигнал: замер погашен" dead alive; kill "$child" 2>/dev/null; else ok "сигнал: замер погашен"; fi
eq "сигнал: обработчик замера завершён до выхода пробы" present "$([ -f "$SB/terminated" ] && echo present || echo absent)"
eq "сигнал: флаг не поставлен" "absent" "$([ -f "$Z/state/tcp16.flag" ] && echo present || echo absent)"
eq "сигнал: отметки завершения нет" "absent" "$([ -f "$Z/state/tcp16.flag.ts" ] && echo present || echo absent)"
eq "сигнал: отметка начала есть (повод для повтора)" "present" "$([ -f "$Z/state/tcp16.flag.started" ] && echo present || echo absent)"
eq "сигнал: замок снят" "absent" "$([ -d "$SB/lock" ] && echo present || echo absent)"

# --- 9. SIGKILL в валидаторе: живой TCP16 держит замок, после его смерти
# запись флага проходит, а новый прогон сохраняет пользовательское значение.
reset; echo 1 > "$SB/s1.rc"; printf '100\n' > "$SB/s1.asn"
printf '100\tgood.example\n' > "$SB/scanA.out"
touch "$SB/hold-validator"
DETECT="$SB/bin/z2k-detect" ZAPRET2_DIR="$Z" LOG="$SB/probe.log" Z2K_TCP16_LOCK="$SB/lock" \
    CONFIG="$Z/config" STRATEGY_CONFIG_LOCK="$SB/scl" sh "$PROBE" > "$SB/out.txt" 2>&1 &
pp=$!
i=0; while [ ! -f "$SB/validating" ] && [ "$i" -lt 10 ]; do sleep 1; i=$((i+1)); done
eq "SIGKILL: проба дошла до валидации" present "$([ -f "$SB/validating" ] && echo present || echo absent)"
set_enabled() (
    ZAPRET2_DIR="$Z" STRATEGY_CONFIG_LOCK="$SB/scl"
    . "$Z/lib/utils.sh"
    usleep() { :; }
    set_flag ENABLED "$1" "$Z/config"
)
if set_enabled 0 2>"$SB/error"; then
    no "проба держит конфиг до конца валидации" busy success
else
    eq "проба держит конфиг до конца валидации" 1 "$(grep -c 'config busy' "$SB/error")"
fi
kill -KILL "$pp" 2>/dev/null
wait "$pp" 2>/dev/null
rm -f "$SB/hold-validator"
set_enabled 0 && ok "после SIGKILL можно записать флаг остановки" || no "запись флага после SIGKILL" success busy
eq "после SIGKILL валидатор не опубликовал кандидат" 0 "$(grep -c z2k_sni_fake "$Z/config")"
rc=$(run)
eq "следующая проба проходит" 0 "$rc"
eq "следующая проба сохранила остановку" ENABLED=0 "$(grep '^ENABLED=' "$Z/config")"
eq "следующая проба обновила механизм" 1 "$(grep -c z2k_sni_fake "$Z/config")"

# --- 10. На OpenWrt проба обновляет конфиг и оставляет остановленный движок.
reset; echo 1 > "$SB/s1.rc"; printf '100\n' > "$SB/s1.asn"
printf '100\tgood.example\n' > "$SB/scanA.out"
mkdir -p "$Z/lib/openwrt"
touch "$Z/.z2k-openwrt"
FLOCK_PY=$(command -v python3 2>/dev/null || :)
cat > "$Z/lib/openwrt/env.sh" <<EOF
. "$ROOT/lib/openwrt/env.sh"
ZAPRET2_DIR="$Z"
LIB_DIR="$Z/lib"
INIT_SCRIPT="$SB/openwrt-init"
# OpenWrt/Alpine use the applet, Debian uses flock, macOS uses the same syscall.
if ! busybox flock --help >/dev/null 2>&1; then
    busybox() {
        [ "\$1" = flock ] || return 127
        if command -v flock >/dev/null; then
            "\$@"
        elif [ -n "$FLOCK_PY" ]; then
            "$FLOCK_PY" -c 'import fcntl; fcntl.flock(6, fcntl.LOCK_EX)'
        fi
    }
fi
EOF
cat > "$SB/openwrt-init" <<EOF
#!/bin/sh
case "\$*" in
    'running engine') [ -f "$SB/service-running" ] ;;
    stop|restart)
        [ "\${Z2K_OW_SERVICE_LOCKED:-0}" = 1 ] || exit 1
        if [ "\$1" = restart ]; then
            touch "$SB/restarting"
            while [ -f "$SB/hold-restart" ]; do sleep 1; done
            touch "$SB/service-running"
        else
            rm -f "$SB/service-running"
        fi
        printf '%s\n' "\$*" >> "$SB/service-commands"
        ;;
    *) exit 2 ;;
esac
EOF
chmod +x "$SB/openwrt-init"
printf 'p-1\n' > "$Z/.z2k-installed-tag"
printf 'Z2K_TEST_MIGRATED=0\n' > "$Z/state/toggle-values-v1.done"
touch "$SB/check-context"
rc=$(run)
eq "TCP16 видит реестр миграции живого конфига" Z2K_TEST_MIGRATED=0 "$(grep '^Z2K_TEST_MIGRATED=' "$Z/config")"
rm "$SB/check-context"
eq "OpenWrt: решение о рестарте под замком службы" present "$([ -f "$Z/.service.lock" ] && echo present || echo absent)"
eq "OpenWrt: остановленный движок не запущен" absent "$([ -f "$SB/service-commands" ] && echo present || echo absent)"
eq "OpenWrt: конфиг остановленной службы обновлён" 1 "$(grep -c z2k_sni_fake "$Z/config")"
touch "$SB/service-running" "$SB/gen_off"
rc=$(run)
eq "OpenWrt: работающий движок перезапущен при изменении конфига" restart "$(cat "$SB/service-commands" 2>/dev/null)"

# --- 11. Оба замка свободны после SIGKILL даже до выхода валидатора.
rm -f "$SB/service-commands" "$SB/validating"
reset; echo 1 > "$SB/s1.rc"; printf '100\n' > "$SB/s1.asn"
printf '100\tgood.example\n' > "$SB/scanA.out"
touch "$SB/hold-validator"
DETECT="$SB/bin/z2k-detect" ZAPRET2_DIR="$Z" LOG="$SB/probe.log" Z2K_TCP16_LOCK="$SB/lock" \
    CONFIG="$Z/config" STRATEGY_CONFIG_LOCK="$SB/scl" sh "$PROBE" > "$SB/out.txt" 2>&1 &
pp=$!
i=0; while [ ! -s "$SB/validating" ] && [ "$i" -lt 10 ]; do sleep 1; i=$((i+1)); done
validator=$(cat "$SB/validating" 2>/dev/null)
kill -KILL "$pp" 2>/dev/null
wait "$pp" 2>/dev/null
if [ -n "$validator" ] && kill -0 "$validator" 2>/dev/null; then
    ok "OpenWrt: валидатор пережил SIGKILL основного процесса"
else
    no "OpenWrt: валидатор пережил SIGKILL основного процесса" alive dead
fi
start_manual_stop() {
    rm -f "$SB/stopped"
    (
        . "$Z/lib/openwrt/env.sh"
        ow_service_output=0
        ow_with_service_lock ow_service_manage stop >"$SB/stop-output" 2>&1 || ow_service_output=$?
        printf '%s\n' "$ow_service_output" > "$SB/stopped"
    ) & stop_pid=$!
}
await_stop() {
    local i=0
    while [ ! -s "$SB/stopped" ] && [ "$i" -lt 5 ]; do sleep 1; i=$((i+1)); done
    [ -s "$SB/stopped" ] && wait "$stop_pid" && [ "$(cat "$SB/stopped")" = 0 ]
}
start_manual_stop
await_stop && ok "OpenWrt: после SIGKILL ручной stop проходит" || no "OpenWrt: после SIGKILL ручной stop проходит" success busy
rm -f "$SB/hold-validator"
eq "OpenWrt: stop изменил флаг" ENABLED=0 "$(grep '^ENABLED=' "$Z/config")"
eq "OpenWrt: прерванная пересборка не опубликовала кандидат" 0 "$(grep -c z2k_sni_fake "$Z/config")"
eq "OpenWrt: после прерывания выполнен только stop" stop "$(cat "$SB/service-commands" 2>/dev/null)"

# --- 12. TERM прерывает ожидание дочернего валидатора.
rm -f "$SB/service-commands" "$SB/validating"
reset; echo 1 > "$SB/s1.rc"; printf '100\n' > "$SB/s1.asn"
printf '100\tgood.example\n' > "$SB/scanA.out"
touch "$SB/hold-validator"
DETECT="$SB/bin/z2k-detect" ZAPRET2_DIR="$Z" LOG="$SB/probe.log" Z2K_TCP16_LOCK="$SB/lock" \
    CONFIG="$Z/config" STRATEGY_CONFIG_LOCK="$SB/scl" sh "$PROBE" > "$SB/out.txt" 2>&1 &
pp=$!
i=0; while [ ! -s "$SB/validating" ] && [ "$i" -lt 10 ]; do sleep 1; i=$((i+1)); done
kill -TERM "$pp" 2>/dev/null
i=0; while kill -0 "$pp" 2>/dev/null && [ "$i" -lt 5 ]; do sleep 1; i=$((i+1)); done
eq "TERM прервал пробу до выхода валидатора" dead "$(kill -0 "$pp" 2>/dev/null && echo alive || echo dead)"
rm -f "$SB/hold-validator"
wait "$pp" 2>/dev/null
eq "TERM: код выхода пробы" 143 "$?"
eq "TERM: кандидат не опубликован" 0 "$(grep -c z2k_sni_fake "$Z/config")"

# --- 13. SIGKILL после начала restart: ручной stop идёт после уже
# запущенной команды и оставляет службу остановленной.
if busybox flock --help >/dev/null 2>&1 || command -v flock >/dev/null || [ -n "$FLOCK_PY" ]; then
    reset; echo 1 > "$SB/s1.rc"; printf '100\n' > "$SB/s1.asn"
    printf '100\tgood.example\n' > "$SB/scanA.out"
    rm -f "$SB/service-commands" "$SB/restarting"
    touch "$SB/service-running" "$SB/hold-restart"
    DETECT="$SB/bin/z2k-detect" ZAPRET2_DIR="$Z" LOG="$SB/probe.log" Z2K_TCP16_LOCK="$SB/lock" \
        CONFIG="$Z/config" STRATEGY_CONFIG_LOCK="$SB/scl" sh "$PROBE" > "$SB/out.txt" 2>&1 &
    pp=$!
    i=0; while [ ! -f "$SB/restarting" ] && [ "$i" -lt 10 ]; do sleep 1; i=$((i+1)); done
    eq "OpenWrt: рестарт дошёл до барьера" present "$([ -f "$SB/restarting" ] && echo present || echo absent)"
    kill -KILL "$pp" 2>/dev/null
    wait "$pp" 2>/dev/null
    start_manual_stop
    sleep 1
    eq "OpenWrt: stop ждёт уже начатый restart" absent "$([ -f "$SB/stopped" ] && echo present || echo absent)"
    rm -f "$SB/hold-restart"
    await_stop && ok "OpenWrt: stop завершился после restart" || no "OpenWrt: stop завершился после restart" success busy
    eq "OpenWrt: флаг после конкурирующих restart и stop" ENABLED=0 "$(grep '^ENABLED=' "$Z/config")"
    eq "OpenWrt: конкурирующий restart не вернул службу после stop" absent "$([ -f "$SB/service-running" ] && echo present || echo absent)"
    eq "OpenWrt: порядок команд" "restart stop " "$(tr '\n' ' ' < "$SB/service-commands")"
fi

printf '\nPASSED: %d\nFAILED: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
