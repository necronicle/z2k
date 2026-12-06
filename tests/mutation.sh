#!/bin/sh
# tests/mutation.sh — mutation testing for the code paths that broke in the field.
#
# A green test suite proves nothing on its own: it may be asserting on stubs, or guarding
# behaviour nobody depends on. This harness answers the only question that matters —
# "if someone silently breaks this guard, does a test go red?"
#
# Each MUTANT below is a real regression we either shipped or nearly shipped. The harness
# applies it to a scratch copy, runs the suite, and requires the suite to FAIL. A mutant that
# SURVIVES is a hole: the code is unprotected there, whatever the coverage number says.
#
# Usage: sh tests/mutation.sh          (exit 0 = every mutant was killed)

set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GO="${GO:-$HOME/go/bin/go1.25.13}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

KILLED=0
SURVIVED=0
STALE=0
SURVIVORS=""
STALES=""

pass() { printf '  [KILLED]   %s\n' "$1"; KILLED=$((KILLED + 1)); }
fail() { printf '  [SURVIVED] %s\n' "$1"; SURVIVED=$((SURVIVED + 1)); SURVIVORS="$SURVIVORS\n    - $1"; }

# Протухший мутант — это НЕ убитый мутант.
#
# Якорь (строка, которую мутант портит) уезжает при обычном рефакторинге. Раньше
# такой случай печатался как [SKIP] и не попадал никуда: ни в KILLED, ни в
# SURVIVED. Счёт при этом честно показывал «18 killed, 0 survived», хотя часть
# мутантов не запускалась вовсе — то есть проверка молча исчезала ровно тогда,
# когда её код правили, а это единственный момент, когда она нужна.
#
# Теперь протухшие считаются отдельно и роняют прогон: чинится это правкой
# якоря на одну строку, а цена необнаружения — вся защита соответствующего
# поведения.
stale() { printf '  [STALE]    %s\n' "$1"; STALE=$((STALE + 1)); STALES="$STALES\n    - $1"; }

# МУТАНТЫ ГОНЯЮТСЯ ПАРАЛЛЕЛЬНО.
#
# Каждый мутант и так работает на СВОЕЙ копии кода — репозиторий не портится, —
# поэтому мешать друг другу им нечем; мешал только общий каталог $WORK/<вид>.
# Замер 05.09.2026: 18 мутантов по очереди стоили 193 c, то есть 44 % всего CI
# после того, как остальные стадии распараллелили.
#
# Вердикт пишется в файл, а не в счётчик: подоболочка не может увеличить KILLED
# у родителя. Родитель печатает вердикты в исходном порядке, поэтому вывод
# совпадает с последовательным прогоном строка в строку.
#
# СТРАХОВКА ОТ ПОТЕРИ. Мутант, который не запустился, — худший исход: счёт
# покажет «все убиты», а защиты не будет. Поэтому каждый запуск учитывается, и
# отсутствие вердикта считается выжившим, а не пропускается молча.
MUT_SEQ=0
BATCH=""
VERD="$WORK/verdicts"; mkdir -p "$VERD"

_mut_start() { MUT_SEQ=$((MUT_SEQ + 1)); BATCH="$BATCH $MUT_SEQ"; }

_drain() {
    wait
    for _d_id in $BATCH; do
        if [ ! -f "$VERD/$_d_id" ]; then
            printf '  [ПОТЕРЯН]  мутант #%s не оставил вердикта\n' "$_d_id"
            SURVIVED=$((SURVIVED + 1))
            SURVIVORS="$SURVIVORS\n    - мутант #$_d_id не отработал"
            continue
        fi
        _d_verd=$(cut -f1 "$VERD/$_d_id")
        _d_desc=$(cut -f2- "$VERD/$_d_id")
        case "$_d_verd" in
            pass)  pass  "$_d_desc" ;;
            fail)  fail  "$_d_desc" ;;
            stale) stale "$_d_desc" ;;
        esac
    done
    BATCH=""
}

# ---------------------------------------------------------------------------
# Go mutants — rt-proxy/main.go
# ---------------------------------------------------------------------------
go_mutant() {
    desc="$1"; from="$2"; to="$3"
    _mut_start; _id="$MUT_SEQ"; _dir="$WORK/go.$_id"
    (
        mkdir -p "$_dir"
        cp "$ROOT/rt-proxy/"*.go "$ROOT/rt-proxy/go.mod" "$_dir/"
        if ! grep -qF "$from" "$_dir/main.go"; then
            printf 'stale\t%s (якорь не найден — мутант протух)\n' "$desc" > "$VERD/$_id"
            exit 0
        fi
        python3 - "$_dir/main.go" "$from" "$to" <<'PY'
import sys
path, frm, to = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path, encoding='utf-8').read()
open(path, 'w', encoding='utf-8').write(s.replace(frm, to, 1))
PY
        if (cd "$_dir" && CGO_ENABLED=0 "$GO" test -count=1 ./... >/dev/null 2>&1); then
            printf 'fail\tgo: %s\n' "$desc" > "$VERD/$_id"
        else
            printf 'pass\tgo: %s\n' "$desc" > "$VERD/$_id"
        fi
    ) &
}

printf '\n=== Go mutants (rt-proxy) ===\n'

# The regression that hung RuTracker on a fresh browser start: accept after ONE record.
go_mutant "second-record requirement removed (accept after just the ServerHello)" \
    'hdr2, err := br.Peek(off + 5)' \
    'hdr2, err := br.Peek(off); _ = hdr2; if false {} ; hdr2, err = make([]byte, off+5), error(nil); if err != nil {} ; hdr2, err = br.Peek(off), error(nil)'

# Accepting any record type after the ServerHello lets a proxy answering for ITSELF through.
go_mutant "second-record type check removed" \
    'case 0x14, 0x16, 0x17: // ChangeCipherSpec, handshake, application_data — a flight continuing' \
    'case 0x14, 0x16, 0x17, 0x15, 0x00:'

# A resumed handshake is ~137 bytes; a byte-count gate demotes every healthy node. Guard it.
go_mutant "second record not required to be complete" \
    'if _, err := br.Peek(off + 5 + n2); err != nil {' \
    'if _, err := br.Peek(0); err != nil {'

# Weakening the record-type check lets a proxy answering for itself pass as a relayed site.
go_mutant "handshake record-type check inverted" \
    'if hdr[0] != 0x16 {' \
    'if hdr[0] == 0x16 {'

# Removing the length sanity check re-opens absurd allocations / desynced streams.
go_mutant "record-length sanity check removed" \
    'if n <= 0 || n > 16384 {' \
    'if n < 0 {'

# demote() is what stops a proven-dead node being handed to the very next client.
go_mutant "demote() made a no-op" \
    'func (p *pool) demote(ip string) {' \
    'func (p *pool) demote(ip string) { if true { return };'

# A pool that hands out the same node defeats the whole retry design.
go_mutant "pick() pinned to the first node" \
    'ip := p.live[p.rr%uint64(len(p.live))]' \
    'ip := p.live[0]'

# The probe must pull real body bytes; dropping that is how stalling nodes got back in.
go_mutant "probe body-byte requirement removed" \
    'if n, err := io.CopyN(io.Discard, rd, int64(*probeBytes)); err != nil || n < int64(*probeBytes) {' \
    'if n, err := io.CopyN(io.Discard, rd, 0); err != nil && n < 0 {'

# ---------------------------------------------------------------------------
# Shell mutants — files/z2k-warp.sh against tests/test_warp_script.sh
# ---------------------------------------------------------------------------
sh_mutant() {
    desc="$1"; from="$2"; to="$3"; suite="${4:-test_warp_script.sh}"
    _mut_start; _id="$MUT_SEQ"; _dir="$WORK/sh.$_id"
    (
        cp -R "$WORK/sh-base" "$_dir"
        if ! grep -qF "$from" "$_dir/files/z2k-warp.sh"; then
            printf 'stale\t%s (якорь не найден — мутант протух)\n' "$desc" > "$VERD/$_id"
            exit 0
        fi
        python3 - "$_dir/files/z2k-warp.sh" "$from" "$to" <<'PY'
import sys
path, frm, to = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path, encoding='utf-8').read()
open(path, 'w', encoding='utf-8').write(s.replace(frm, to, 1))
PY
        if sh "$_dir/tests/$suite" >/dev/null 2>&1; then
            printf 'fail\tsh: %s\n' "$desc" > "$VERD/$_id"
        else
            printf 'pass\tsh: %s\n' "$desc" > "$VERD/$_id"
        fi
    ) &
}

_drain

printf '\n=== Shell mutants (z2k-warp.sh) ===\n'

# A mutant is only meaningful if the unmodified fixture passes. Copy the
# destination parser and policy hook too; missing dependencies are not kills.
mkdir -p "$WORK/sh-base/files/ndm" "$WORK/sh-base/tests"
cp "$ROOT/files/z2k-warp.sh" "$ROOT/files/z2k-warp-list-filter.awk" "$WORK/sh-base/files/"
cp "$ROOT/files/ndm/93-z2k-warp.sh" "$WORK/sh-base/files/ndm/"
cp "$ROOT/tests/test_warp_script.sh" "$ROOT/tests/test_warp_scope.sh" "$ROOT/tests/warp_scope_test.py" "$WORK/sh-base/tests/"
for suite in test_warp_script.sh test_warp_scope.sh; do
    if ! sh "$WORK/sh-base/tests/$suite" > "$WORK/sh-baseline.log" 2>&1; then
        cat "$WORK/sh-baseline.log"
        printf 'Unmodified shell fixture failed: %s\n' "$suite" >&2
        exit 1
    fi
done


# Fail-open: мёртвый туннель обязан отпустить трафик напрямую, а не держать его в чёрной дыре.
sh_mutant "fail-open removed (dead tunnel keeps the route)" \
    '        warp_pbr_down            # fail open: напрямую лучше, чем в чёрную дыру' \
    '        warp_pbr_up'

# Маршрут — только на доказанно живой туннель.
sh_mutant "enable routes regardless of readiness" \
    '    if warp_ready; then
        warp_pbr_up' \
    '    if true; then
        warp_pbr_up'

# «Удалить» оставляет ключ устройства: иначе каждая переустановка — новое устройство у Cloudflare.
sh_mutant "remove burns the device key" \
    '    rm -f "$WARP_BIN" "$WARP_BIN".new.* 2>/dev/null' \
    '    rm -f "$WARP_BIN" "$WARP_BIN".new.* "$WARP_DEVICE" 2>/dev/null'

# Без движка флаг обязан откатиться, иначе панель врёт «включено».
sh_mutant "enable without engine leaves the flag on" \
    '    [ -x "$WARP_BIN" ] || { _wlog "движок не установлен — нажмите «Установить»"; warp_set_flag 0; warp_op_unlock; warp_op_end; return 1; }' \
    '    [ -x "$WARP_BIN" ] || { _wlog "движок не установлен — нажмите «Установить»"; warp_op_unlock; warp_op_end; return 1; }'

# --set-mark затирает mark-word Keenetic; форма с маской — не косметика.
sh_mutant "MARK regresses to --set-mark (clobbers the mark word)" \
    '    else
        printf '\''%s\n'\'' "-j MARK --set-xmark $WARP_MARK/$WARP_MARK"' \
    '    else
        printf '\''%s\n'\'' "-j MARK --set-mark $WARP_MARK"' \
    test_warp_scope.sh

# То же для режима «весь трафик» (11.10.2026): у него своя строка MARK, и
# якорь выше её не задевает.
sh_mutant "all-traffic MARK regresses to --set-mark" \
    '        printf '\''%s\n'\'' "-j MARK --set-xmark $WARP_MARK/$WARP_MARK"
        return 0
    fi
    if warp_full_device_mode; then' \
    '        printf '\''%s\n'\'' "-j MARK --set-mark $WARP_MARK"
        return 0
    fi
    if warp_full_device_mode; then'

# Selfheal при выключенном режиме — no-op, иначе реген воскрешает выключенную функцию.
sh_mutant "selfheal runs with the mode off" \
    'warp_selfheal() {
    [ "$(warp_flag)" = "1" ] || return 0' \
    'warp_selfheal() {
    true'

# Установка — это бинарь и ключ, и только. Демон стартует по тумблеру.
sh_mutant "install starts the daemon" \
    '    if out=$("$WARP_BIN" register --device "$WARP_DEVICE" 2>&1); then
        _wlog "$out"; return 0' \
    '    if out=$("$WARP_BIN" register --device "$WARP_DEVICE" 2>&1); then
        _wlog "$out"; sh "$WARP_INIT" start >/dev/null 2>&1; return 0'

# ---------------------------------------------------------------------------
# Init-script mutants — files/init.d/S51z2k-warp against tests/test_warp_init_thin.sh
# ---------------------------------------------------------------------------
init_mutant() {
    desc="$1"; from="$2"; to="$3"
    _mut_start; _id="$MUT_SEQ"; _dir="$WORK/init.$_id"
    (
        mkdir -p "$_dir/files/init.d" "$_dir/tests"
        cp "$ROOT/files/init.d/S51z2k-warp" "$_dir/files/init.d/"
        cp "$ROOT/tests/test_warp_init_thin.sh" "$_dir/tests/"
        if ! grep -qF "$from" "$_dir/files/init.d/S51z2k-warp"; then
            printf 'stale\t%s (якорь не найден — мутант протух)\n' "$desc" > "$VERD/$_id"
            exit 0
        fi
        python3 - "$_dir/files/init.d/S51z2k-warp" "$from" "$to" <<'PY2'
import sys
path, frm, to = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path, encoding='utf-8').read()
open(path, 'w', encoding='utf-8').write(s.replace(frm, to, 1))
PY2
        if sh "$_dir/tests/test_warp_init_thin.sh" >/dev/null 2>&1; then
            printf 'fail\tinit: %s\n' "$desc" > "$VERD/$_id"
        else
            printf 'pass\tinit: %s\n' "$desc" > "$VERD/$_id"
        fi
    ) &
}

_drain

printf '\n=== Init mutants (S51z2k-warp) ===\n'

# Без бинаря — штатно, exit 0; иначе Entware считает сервис сломанным на каждом буте.
init_mutant "missing engine reported as failure" \
    '[ -x "$BIN" ] || exit 0' \
    '[ -x "$BIN" ] || exit 1'

# Повторный start не плодит второй демон.
init_mutant "second start spawns a second daemon" \
    '        if running; then' \
    '        if false; then'

# MIPS без asyncpreemptoff — известный краш Go.
init_mutant "MIPS async-preempt guard removed" \
    'case "$(uname -m)" in mips*) export GODEBUG=asyncpreemptoff=1 ;; esac' \
    ':'

_drain

# ---------------------------------------------------------------------------
# Go mutants — Telegram UDP relay (vps-relay & mtproxy-client)
# ---------------------------------------------------------------------------
tg_go_mutant() {
    mod="$1"; file="$2"; desc="$3"; from="$4"; to="$5"
    _mut_start; _id="$MUT_SEQ"; _dir="$WORK/tg_go.$_id"
    (
        mkdir -p "$_dir"
        cp "$ROOT/$mod/"*.go "$ROOT/$mod/go.mod" "$_dir/"
        [ -f "$ROOT/$mod/go.sum" ] && cp "$ROOT/$mod/go.sum" "$_dir/" || true
        if ! python3 - "$_dir/$file" "$from" "$to" <<'PY'
import sys
path, frm, to = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path, encoding='utf-8').read()
if frm not in s:
    sys.exit(3)
open(path, 'w', encoding='utf-8').write(s.replace(frm, to, 1))
PY
        then
            printf 'stale\t%s (%s: якорь не найден — мутант протух)\n' "$desc" "$mod/$file" > "$VERD/$_id"
            exit 0
        fi
        if (cd "$_dir" && CGO_ENABLED=0 "$GO" test -count=1 -run 'TestUDP' ./... >/dev/null 2>&1); then
            printf 'fail\tgo(%s): %s\n' "$mod" "$desc" > "$VERD/$_id"
        else
            printf 'pass\tgo(%s): %s\n' "$mod" "$desc" > "$VERD/$_id"
        fi
    ) &
}

printf '\n=== Go mutants (vps-relay & mtproxy-client UDP) ===\n'

# Нельзя пускать loopback/приватные/mapped IP через UDP-релей.
tg_go_mutant "vps-relay" "udp.go" "allowedUDP bypasses private/loopback/4in6 guard" \
    'if !a.IsGlobalUnicast() || a.IsPrivate() || a.Is4In6() {' \
    'if false && (!a.IsGlobalUnicast() || a.IsPrivate() || a.Is4In6()) {'

# Поток UDP жёстко привязан к первому endpoint; смена цели внутри flowID запрещена.
tg_go_mutant "vps-relay" "udp.go" "UDP flow retargeting check removed" \
    'if f != nil && f.dst != dst {' \
    'if false && f != nil && f.dst != dst {'

# Не больше одного UDP-канала на установку одновременно.
tg_go_mutant "vps-relay" "session.go" "per-install UDP session quota removed" \
    'if !acquireUDPInstall(s) {' \
    'if false && !acquireUDPInstall(s) {'

# При обрыве UDP WSS готовность и маршруты должны отзываться до backoff.
tg_go_mutant "mtproxy-client" "udp.go" "UDP disconnect omits withdraw() before backoff" \
    '			ws.Close()
			withdraw()' \
    '			ws.Close()'

# Клиент обязан требовать согласованный субпротокол z2k-udp-v1.
tg_go_mutant "mtproxy-client" "udp.go" "dialUDPAt accepts missing z2k-udp-v1 subprotocol" \
    'if ws.Subprotocol() != "z2k-udp-v1" {' \
    'if false && ws.Subprotocol() != "z2k-udp-v1" {'

_drain

# ---------------------------------------------------------------------------
# Shell mutants — Telegram UDP routing & S98/S99 invariants
# ---------------------------------------------------------------------------
mkdir -p "$WORK/tg-sh-base/lib" "$WORK/tg-sh-base/files/init.d" \
         "$WORK/tg-sh-base/files/ndm" "$WORK/tg-sh-base/files/lua" \
         "$WORK/tg-sh-base/tests"
cp "$ROOT/lib/utils.sh" "$ROOT/lib/config_official.sh" "$WORK/tg-sh-base/lib/"
cp "$ROOT/files/z2k-tg-redirect.sh" "$ROOT/files/z2k-tg-watchdog.sh" "$ROOT/files/S99zapret2.new" "$WORK/tg-sh-base/files/"
cp "$ROOT/files/init.d/S98tg-tunnel" "$WORK/tg-sh-base/files/init.d/"
cp "$ROOT/files/ndm/90-z2k-tg-redirect.sh" "$WORK/tg-sh-base/files/ndm/"
cp "$ROOT/files/lua/z2k-tcp16.lua" "$ROOT/files/lua/z2k-alert.lua" "$ROOT/files/lua/z2k-quic-silence.lua" "$WORK/tg-sh-base/files/lua/" 2>/dev/null || true
cp "$ROOT/tests/test_tg_udp.sh" "$ROOT/tests/test_tg_nfq_exclusion.sh" "$WORK/tg-sh-base/tests/"

for _ts in test_tg_udp.sh test_tg_nfq_exclusion.sh; do
    if ! sh "$WORK/tg-sh-base/tests/$_ts" > "$WORK/tg-sh-baseline.log" 2>&1; then
        cat "$WORK/tg-sh-baseline.log"
        printf 'Unmodified Telegram UDP fixture failed: %s\n' "$_ts" >&2
        exit 1
    fi
done

tg_sh_mutant() {
    desc="$1"; relfile="$2"; from="$3"; to="$4"; suite="${5:-test_tg_udp.sh}"
    _mut_start; _id="$MUT_SEQ"; _dir="$WORK/tgsh.$_id"
    (
        cp -R "$WORK/tg-sh-base" "$_dir"
        if ! python3 - "$_dir/$relfile" "$from" "$to" <<'PY'
import sys
path, frm, to = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path, encoding='utf-8').read()
if frm not in s:
    sys.exit(3)
open(path, 'w', encoding='utf-8').write(s.replace(frm, to, 1))
PY
        then
            printf 'stale\t%s (%s: якорь не найден — мутант протух)\n' "$desc" "$relfile" > "$VERD/$_id"
            exit 0
        fi
        if sh "$_dir/tests/$suite" >/dev/null 2>&1; then
            printf 'fail\ttg-sh: %s\n' "$desc" > "$VERD/$_id"
        else
            printf 'pass\ttg-sh: %s\n' "$desc" > "$VERD/$_id"
        fi
    ) &
}

printf '\n=== Shell mutants (Telegram UDP routing & S98/S99) ===\n'

# Регрессия PR #107 / p-85.6: однобитная маска 0x8000000/0x8000000 угоняет чужие политики Keenetic (0x0ffffaaa).
tg_sh_mutant "policy rule regresses from full mask /0xffffffff to single-bit" \
    "files/z2k-tg-redirect.sh" \
    'fwmark "$Z2K_TG_UDP_MARK/0xffffffff" table "$Z2K_TG_UDP_TABLE"' \
    'fwmark "$Z2K_TG_UDP_MARK/$Z2K_TG_UDP_MARK" table "$Z2K_TG_UDP_TABLE"' \
    test_tg_udp.sh

# Таблица 988 обязана возвращать нетелеграмный трафик через throw default.
tg_sh_mutant "throw default route omitted from table 988" \
    "files/z2k-tg-redirect.sh" \
    'ip "$fam" route replace throw default table "$Z2K_TG_UDP_TABLE" || return 1' \
    'true' \
    test_tg_udp.sh

# Цепочка Z2K_TG_UDP обязана пропускать трафик с уже выставленной политикой (mark != 0).
tg_sh_mutant "Keenetic existing mark RETURN guard removed from Z2K_TG_UDP" \
    "files/z2k-tg-redirect.sh" \
    '    "$cmd" -t mangle -C Z2K_TG_UDP -m mark ! --mark 0x0/0xffffffff -j RETURN || \
        "$cmd" -t mangle -I Z2K_TG_UDP 1 -m mark ! --mark 0x0/0xffffffff -j RETURN || return 1' \
    '    true' \
    test_tg_udp.sh

# Повторный start S98tg-tunnel при живом супервизоре не имеет права сносить UDP-маршруты.
tg_sh_mutant "repeat S98tg-tunnel start invokes z2k_tg_udp_down" \
    "files/init.d/S98tg-tunnel" \
    '            if command -v z2k_tg_udp_ensure >/dev/null 2>&1; then z2k_tg_udp_ensure || true; fi
            echo "tg-tunnel supervisor already running (pid $_sup)"' \
    '            if command -v z2k_tg_udp_down >/dev/null 2>&1; then z2k_tg_udp_down; fi
            echo "tg-tunnel supervisor already running (pid $_sup)"' \
    test_tg_udp.sh

# Quoted alt_rule в S99zapret2.new ломает word-splitting при очистке правил после выключения 1->0.
tg_sh_mutant "S99zapret2 post4 alt_rule passed as single quoted argument" \
    "files/S99zapret2.new" \
    '[ -z "$alt_rule" ] || ipt_add_del 0 POSTROUTING -t mangle -o $i $alt_rule' \
    '[ -z "$alt_rule" ] || ipt_add_del 0 POSTROUTING -t mangle -o $i "$alt_rule"' \
    test_tg_nfq_exclusion.sh

_drain

printf '\n=== mutation score: %d killed, %d survived, %d stale ===\n' "$KILLED" "$SURVIVED" "$STALE"
if [ "$SURVIVED" -ne 0 ]; then
    printf 'SURVIVING MUTANTS (unguarded behaviour):%b\n' "$SURVIVORS"
    exit 1
fi
if [ "$STALE" -ne 0 ]; then
    printf 'ПРОТУХШИЕ МУТАНТЫ (не запускались — поведение НЕ проверено):%b\n' "$STALES"
    printf 'Якорь уехал при правке кода. Обновите строку-якорь, иначе счёт врёт.\n'
    exit 1
fi
printf 'every mutant was killed by the suite\n'
