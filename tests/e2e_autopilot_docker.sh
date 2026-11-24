#!/bin/sh
# tests/e2e_autopilot_docker.sh — мультиархитектурный E2E-стенд YouTube Autopilot в Docker.
#
# Не входит в run_all.sh (требует Docker и binfmt/QEMU), запускается вручную:
#   sh tests/e2e_autopilot_docker.sh
#
# Покрывает три слоя:
#   A) Полноценные эмуляторы роутера (--platform linux/amd64, linux/arm64, linux/arm/v7)
#      на BusyBox ash + Alpine 3.22 c --privileged и реальным netfilter ядра:
#        - Профиль 1: Dual-stack Keenetic (PPE-обёртка + реальный iptables/ip6tables,
#          миграция connskip 30->60, S99 gvsub start/stop/HUP, очистка legacy-цепочек,
#          z2k_preflight_v6_gate, config_official.sh, z2k-diag.sh, webpanel/cgi/api.sh).
#        - Профиль 2: Урезанный роутер без ip6tables и без модуля -j PPE
#          (проверка DISABLE_IPV6=0 и DISABLE_IPV6=1, ноль "not found", -no-ipv6).
#        - Профиль 3: Полный прогон test_webpanel_autopilot.sh под BusyBox ash без nfqws2
#          (проверяет ветку flatten+AST + Lua smoke-check на всех 3 архитектурах).
#   B) Кросс-архитектурный запуск отгружаемых z2k-detect/builds/z2k-detect-linux-* под QEMU/binfmt
#      (8 исполняемых архитектур + проверка ELF64 BE заголовка для ppc64).
#   C) Матрица версий Lua: lua5.1, luajit, lua5.3, lua5.4 по всем Lua-тестам и мутантам.

set -u

MSYS_NO_PATHCONV=1
export MSYS_NO_PATHCONV

ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
IMAGE="${Z2K_E2E_IMAGE:-alpine:3.22}"
ARCHS="${Z2K_E2E_PLATFORMS:-linux/amd64 linux/arm64 linux/arm/v7}"

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
    echo "Docker недоступен"
    exit 2
fi

WORK=$(mktemp -d) || exit 1
TAG_SFX="$$"
BUILT_IMAGES=""

cleanup() {
    for _img in $BUILT_IMAGES; do
        docker rmi -f "$_img" >/dev/null 2>&1 || :
    done
    rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

mkdir -p "$WORK/src" "$WORK/docker"
(
    cd "$ROOT" || exit 1
    tar -cf - \
        z2k.sh \
        z2k_cleanup.sh \
        lib \
        files \
        webpanel \
        tests/lib \
        tests/test_webpanel_autopilot.sh \
        tests/test_z2k_state_persist.lua \
        tests/test_z2k_gv_autopilot.lua \
        tests/test_z2k_gv_autopilot_edge.lua \
        tests/test_lua_guard_mutants.sh \
        tests/test_z2k_gv_autopilot.sh \
        z2k-detect/builds
) | (
    cd "$WORK/src" || exit 1
    tar -xf -
)

cat > "$WORK/docker/Dockerfile.router" <<EOF
FROM $IMAGE
RUN apk add --no-cache iptables iptables-legacy ip6tables ipset python3 lua5.3
EOF

cat > "$WORK/docker/Dockerfile.cross" <<EOF
FROM $IMAGE
RUN apk add --no-cache qemu-mips qemu-mipsel qemu-arm qemu-i386 lua5.1 luajit lua5.3 lua5.4 python3
EOF

# ---------------------------------------------------------------------------
# Внутренний сценарий для Блока A (исполняется под BusyBox ash в контейнере)
# ---------------------------------------------------------------------------
cat > "$WORK/src/inner_router.sh" <<'INNER_ROUTER'
#!/bin/sh
set -u

WANT_UNAME="${1:-}"
TESTS_PASS=0
TESTS_FAIL=0

ok() {
    TESTS_PASS=$((TESTS_PASS + 1))
    printf '  [PASS] %s\n' "$1"
}

bad() {
    TESTS_FAIL=$((TESTS_FAIL + 1))
    printf '  [FAIL] %s: expected=%s actual=%s\n' "$1" "$2" "$3"
}

check_eq() {
    if [ "$2" = "$3" ]; then
        ok "$1"
    else
        bad "$1" "$2" "$3"
    fi
}

check_has() {
    case "$3" in
        *"$2"*) ok "$1" ;;
        *) bad "$1" "contains($2)" "$3" ;;
    esac
}

GOT_UNAME=$(uname -m 2>/dev/null || echo unknown)
if [ -n "$WANT_UNAME" ]; then
    check_eq "arch matches $WANT_UNAME" "$WANT_UNAME" "$GOT_UNAME"
fi

# Права на все перенесённые из Windows/tar файлы (убираем зависимость от umask/MSYS tar).
chmod +x /src/z2k.sh /src/z2k_cleanup.sh /src/files/*.sh /src/webpanel/cgi/*.sh \
    /src/tests/*.sh /src/z2k-detect/builds/z2k-detect-linux-* 2>/dev/null || :

SYS_PATH="$PATH"
SYS_GREP=$(command -v grep)
SYS_IPT=$(command -v iptables)
SYS_IP6T=$(command -v ip6tables)
SYS_IPSET=$(command -v ipset)

# helper: извлечь определение функции f() { ... } из файла
extract_fn() {
    awk -v f="$1" '
        $0 == f "()" || $0 == f "() {" { p=1 }
        p { print }
        p && /^}$/ { exit }
    ' "$2"
}

# Разворачиваем дерево /opt/zapret2 для Профиля 1
setup_router_tree() {
    rm -rf /opt/zapret2 /opt/etc/init.d /opt/sbin /opt/bin /opt/var/log \
           /tmp/z2k-log /tmp/z2k-job-* /tmp/z2k-gv-* /tmp/z2k-gvsub* /var/run/z2k-gvsub* /state
    mkdir -p /opt/zapret2/lib /opt/zapret2/lua /opt/zapret2/lists \
             /opt/zapret2/webpanel/cgi /opt/zapret2/extra_strats/TCP/YT \
             /opt/zapret2/extra_strats/TCP/YT_GV /opt/zapret2/extra_strats/TCP/RKN \
             /opt/zapret2/extra_strats/UDP/YT /opt/zapret2/extra_strats/UDP/Discord \
             /opt/etc/init.d /opt/sbin /opt/bin /opt/var/log /tmp/z2k-log /var/run /state

    cp /src/lib/*.sh /opt/zapret2/lib/
    cp /src/files/*.sh /opt/zapret2/
    cp /src/files/lua/*.lua /opt/zapret2/lua/
    cp /src/z2k.sh /opt/zapret2/z2k.sh
    cp /src/webpanel/cgi/*.sh /opt/zapret2/webpanel/cgi/
    chmod +x /opt/zapret2/z2k.sh /opt/zapret2/*.sh /opt/zapret2/webpanel/cgi/*.sh

    printf '#!/bin/sh\necho restart >> /state/s99_restarts\nexit 0\n' > /opt/etc/init.d/S99zapret2
    chmod +x /opt/etc/init.d/S99zapret2

    echo "youtube.com" > /opt/zapret2/extra_strats/TCP/YT/List.txt
    echo "googlevideo.com" > /opt/zapret2/extra_strats/TCP/YT_GV/List.txt
    echo "youtube.com" > /opt/zapret2/extra_strats/UDP/YT/List.txt
    echo "rutracker.org" > /opt/zapret2/extra_strats/TCP/RKN/List.txt
    echo "discord.com" > /opt/zapret2/extra_strats/UDP/Discord/List.txt
    echo "whitelisted.example.com" > /opt/zapret2/lists/whitelist.txt

    printf '%s\n' '--filter-tcp=443 --filter-l7=tls --lua-desync=circular:fails=3:time=60:key=rkn_tcp --lua-desync=fake:strategy=1' \
        > /opt/zapret2/extra_strats/TCP/RKN/Strategy.txt
    printf '%s\n' '--filter-tcp=443 --filter-l7=tls --lua-desync=circular:fails=3:time=60:key=yt_tcp --lua-desync=fake:strategy=1' \
        > /opt/zapret2/extra_strats/TCP/YT/Strategy.txt
    printf '%s\n' '--filter-tcp=443 --filter-l7=tls --lua-desync=circular:fails=3:time=60:key=gv_tcp --lua-desync=fake:strategy=1' \
        > /opt/zapret2/extra_strats/TCP/YT_GV/Strategy.txt
    printf '%s\n' '--filter-udp=443 --filter-l7=quic --lua-desync=circular:fails=3:time=60:udp_in=1:udp_out=5:key=quic --lua-desync=fake:strategy=1' \
        > /opt/zapret2/extra_strats/UDP/YT/Strategy.txt
}

# =========================================================================
# ПРОФИЛЬ 1: Dual-stack Keenetic (PPE-обёртка + реальный iptables/ip6tables ядра)
# =========================================================================
printf '\n=== [Profile 1] Dual-stack Keenetic (%s) ===\n' "$GOT_UNAME"
setup_router_tree

mkdir -p /stub1
IPT_BACKEND="kernel"
if ! "$SYS_IPT" -w -t mangle -S >/dev/null 2>&1 || ! "$SYS_IP6T" -w -t mangle -S >/dev/null 2>&1; then
    IPT_BACKEND="ledger"
fi

# PPE + grep обёртки для проприетарного таргета Keenetic `-j PPE`; всё остальное
# идёт напрямую в реальные SYS_IPT / SYS_IP6T на нативной архитектуре либо
# в stateful ledger при запуске под qemu-user (где netfilter netlink недоступен).
cat > /stub1/grep <<EOF
#!/bin/sh
if [ "\${1:-}" = "-qx" ] && [ "\${2:-}" = "PPE" ]; then
    case "\${3:-}" in
        /proc/net/ip_tables_targets|/proc/net/ip6_tables_targets) exit 0 ;;
    esac
fi
exec "$SYS_GREP" "\$@"
EOF

cat > /stub1/iptables <<EOF
#!/bin/sh
_is_ppe=0
case "\$*" in
    *--connskip*|*"-j PPE"*) _is_ppe=1 ;;
esac
if [ "\$_is_ppe" = "0" ] && [ "$IPT_BACKEND" = "kernel" ]; then
    exec "$SYS_IPT" "\$@"
fi

tbl=filter
while [ \$# -gt 0 ]; do
    case "\$1" in
        -w) shift ;;
        -t) tbl="\$2"; shift 2 ;;
        *) break ;;
    esac
done
op="\${1:-}"; [ \$# -gt 0 ] && shift
ch="\${1:-}"; [ \$# -gt 0 ] && shift
case "\$op" in
    -I)
        case "\${1:-}" in
            ''|*[!0-9]*) ;;
            *) shift ;;
        esac
        ;;
esac
rule="\$*"
entry="\$tbl \$ch"
[ -n "\$rule" ] && entry="\$tbl \$ch \$rule"

if [ "\$_is_ppe" = "1" ]; then
    db="\${PPE_STATE_FILE:-/state/ppe4}"
    [ -f "\$db" ] || : > "\$db"
    case "\$op" in
        -C) "$SYS_GREP" -qxF "\$entry" "\$db"; exit \$? ;;
        -I|-A)
            "$SYS_GREP" -qxF "\$entry" "\$db" || printf '%s\n' "\$entry" >> "\$db"
            exit 0
            ;;
        -D)
            line_num=\$("$SYS_GREP" -nxF "\$entry" "\$db" | head -n 1 | cut -d: -f1)
            [ -n "\$line_num" ] || exit 1
            sed -i "\${line_num}d" "\$db"
            exit 0
            ;;
        *) exit 0 ;;
    esac
fi

cdb="\${IPT_CHAIN_DB:-/state/ipt4_chains}"
rdb="\${IPT_RULE_DB:-/state/ipt4_rules}"
[ -f "\$cdb" ] || : > "\$cdb"
[ -f "\$rdb" ] || : > "\$rdb"
case "\$op" in
    -N)
        "$SYS_GREP" -qxF "\$tbl \$ch" "\$cdb" && exit 1
        printf '%s %s\n' "\$tbl" "\$ch" >> "\$cdb"
        exit 0
        ;;
    -F)
        awk -v t="\$tbl" -v c="\$ch" '!(\$1 == t && \$2 == c)' "\$rdb" > "\${rdb}.tmp" && mv "\${rdb}.tmp" "\$rdb"
        exit 0
        ;;
    -X)
        "$SYS_GREP" -qxF "\$tbl \$ch" "\$cdb" || exit 1
        awk -v t="\$tbl" -v c="\$ch" '!(\$1 == t && \$2 == c)' "\$cdb" > "\${cdb}.tmp" && mv "\${cdb}.tmp" "\$cdb"
        exit 0
        ;;
    -C) "$SYS_GREP" -qxF "\$entry" "\$rdb" ;;
    -I|-A)
        "$SYS_GREP" -qxF "\$entry" "\$rdb" || printf '%s\n' "\$entry" >> "\$rdb"
        exit 0
        ;;
    -D)
        line_num=\$("$SYS_GREP" -nxF "\$entry" "\$rdb" | head -n 1 | cut -d: -f1)
        [ -n "\$line_num" ] || exit 1
        sed -i "\${line_num}d" "\$rdb"
        exit 0
        ;;
    -S)
        if [ -n "\$ch" ]; then
            case "\$ch" in
                INPUT|OUTPUT|FORWARD|PREROUTING|POSTROUTING) ;;
                *) "$SYS_GREP" -qxF "\$tbl \$ch" "\$cdb" || exit 1 ;;
            esac
            awk -v t="\$tbl" -v c="\$ch" '\$1 == t && \$2 == c { sub("^" t " ", "-A "); print }' "\$rdb"
        else
            awk -v t="\$tbl" '\$1 == t { sub("^" t " ", "-A "); print }' "\$rdb"
        fi
        exit 0
        ;;
    *) exit 0 ;;
esac
EOF

cat > /stub1/ip6tables <<EOF
#!/bin/sh
_is_ppe=0
case "\$*" in
    *--connskip*|*"-j PPE"*) _is_ppe=1 ;;
esac
if [ "\$_is_ppe" = "0" ] && [ "$IPT_BACKEND" = "kernel" ]; then
    exec "$SYS_IP6T" "\$@"
fi
PPE_STATE_FILE=/state/ppe6
IPT_CHAIN_DB=/state/ipt6_chains
IPT_RULE_DB=/state/ipt6_rules
export PPE_STATE_FILE IPT_CHAIN_DB IPT_RULE_DB
exec /stub1/iptables "\$@"
EOF

# Заглушка z2k-detect для проверки запуска из S99 (аргументы, GODEBUG, HUP, stop)
cat > /opt/sbin/z2k-detect <<'EOF'
#!/bin/sh
if [ "${1:-}" = "gvsub" ]; then
    printf '%s\n' "$@" > /state/gvsub_args
    printf '%s\n' "${GODEBUG:-}" > /state/gvsub_godebug
    _sp=""
    trap 'echo HUP >> /state/gvsub_sigs' HUP
    trap 'kill $_sp 2>/dev/null || :; exit 0' TERM INT
    while :; do
        sleep 30 &
        _sp=$!
        wait "$_sp" 2>/dev/null || :
    done
else
    echo "  gvsub [-queue N]           DNS cache service"
fi
EOF
chmod +x /stub1/grep /stub1/iptables /stub1/ip6tables /opt/sbin/z2k-detect

# 1.1 Проверка z2k-ppe-deoffload.sh (connskip 30 -> 60 + game-port очистка + idempotency + remove)
cat > /state/ppe4 <<'EOF'
mangle PREROUTING -p tcp -m multiport --dports 80,443,2053,2083,2087,2096,5222,8443 -m connskip --connskip 30 -j PPE
mangle FORWARD -p udp -m multiport --dports 1024:2407,2409:65535 -m connskip --connskip 30 -j PPE
EOF
cp /state/ppe4 /state/ppe6
printf 'Z2K_PPE_DEOFFLOAD_QUIC=1\n' > /opt/zapret2/config
rm -f /opt/zapret2/.z2k-ppe-legacy-purged /tmp/.z2k-ppe-connskip30-purged

PPE_RC=0
(
    set +u
    PATH="/stub1:$SYS_PATH"
    export PATH
    . /opt/zapret2/z2k-ppe-deoffload.sh
    z2k_ppe_ensure_rules
) || PPE_RC=$?
check_eq "PPE ensure_rules returns 0" "0" "$PPE_RC"
check_eq "PPE v4 installed 4 rules (TCP+QUIC x PRE+FWD)" "4" "$(wc -l < /state/ppe4 | tr -d ' ')"
check_eq "PPE v6 installed 4 rules (TCP+QUIC x PRE+FWD)" "4" "$(wc -l < /state/ppe6 | tr -d ' ')"
check_eq "PPE v4 purged legacy connskip 30" "0" "$(grep -c -- '--connskip 30' /state/ppe4 || true)"
check_eq "PPE v4 uses connskip 60" "4" "$(grep -c -- '--connskip 60' /state/ppe4 || true)"

(
    set +u
    PATH="/stub1:$SYS_PATH"
    export PATH
    . /opt/zapret2/z2k-ppe-deoffload.sh
    z2k_ppe_ensure_rules
)
check_eq "PPE ensure_rules idempotent (still 4 v4 rules)" "4" "$(wc -l < /state/ppe4 | tr -d ' ')"

(
    set +u
    PATH="/stub1:$SYS_PATH"
    export PATH
    . /opt/zapret2/z2k-ppe-deoffload.sh
    z2k_ppe_remove_rules
)
check_eq "PPE remove_rules cleans v4 completely" "0" "$(wc -l < /state/ppe4 | tr -d ' ')"
check_eq "PPE remove_rules cleans v6 completely" "0" "$(wc -l < /state/ppe6 | tr -d ' ')"
rm -f /opt/zapret2/.z2k-ppe-legacy-purged /tmp/.z2k-ppe-connskip30-purged

# 1.2 Проверка S99zapret2.new на РЕАЛЬНОМ iptables/ip6tables ядра
{
    for _fn in iptablesw ip6tablesw z2k_preflight_v6_gate \
               z2k_gvsub_ip_sentinels z2k_gvsub_ensure_ipfile z2k_gvsub_enabled \
               z2k_gvsub_dns_rule z2k_gvsub_have_ip6tables z2k_gvsub_fw_start \
               z2k_gvsub_legacy_purge z2k_gvsub_fw_stop z2k_gvsub_ensure_observed_owner \
               z2k_gvsub_start z2k_gvsub_stop; do
        extract_fn "$_fn" /src/files/S99zapret2.new
    done
} > /state/s99_gvsub.sh

# Предсоздаём осиротевшие legacy-цепочки на v4 и v6 (kernel на x86_64, ledger под qemu-user)
for _cmd in iptables ip6tables; do
    PATH="/stub1:$SYS_PATH" "$_cmd" -w -t filter -N Z2K_GVSUB_Q 2>/dev/null || :
    PATH="/stub1:$SYS_PATH" "$_cmd" -w -t filter -C FORWARD -j Z2K_GVSUB_Q 2>/dev/null \
        || PATH="/stub1:$SYS_PATH" "$_cmd" -w -t filter -I FORWARD 1 -j Z2K_GVSUB_Q
    for _tbl in nat mangle; do
        PATH="/stub1:$SYS_PATH" "$_cmd" -w -t "$_tbl" -N Z2K_GVSUB 2>/dev/null || :
        PATH="/stub1:$SYS_PATH" "$_cmd" -w -t "$_tbl" -C PREROUTING -j Z2K_GVSUB 2>/dev/null \
            || PATH="/stub1:$SYS_PATH" "$_cmd" -w -t "$_tbl" -I PREROUTING 1 -j Z2K_GVSUB
    done
done

S99_P1=$(
    PATH="/stub1:$SYS_PATH"
    export PATH
    ZAPRET2_DIR=/opt/zapret2
    ZAPRET_BASE=/opt/zapret2
    FWTYPE=iptables
    DISABLE_IPV6=0
    Z2K_GV_SERVER_REPLY2=1
    Z2K_GVSUB_BIN=/opt/sbin/z2k-detect
    Z2K_GVSUB_QUEUE=210
    Z2K_GVSUB_CHAIN=Z2K_GVSUB
    Z2K_GVSUB_PID=/var/run/z2k-gvsub.pid
    Z2K_GVSUB_LOG=/tmp/z2k-log/gvsub.log
    Z2K_GVSUB_STATUS=/tmp/z2k-gvsub.json
    Z2K_GVSUB_IPS=/tmp/z2k-gv-ips.txt
    Z2K_GVSUB_OBSERVED=/tmp/z2k-gv-observed.tsv
    z2k_insmod_fw() { :; }
    . /state/s99_gvsub.sh
    z2k_gvsub_enabled || { echo "ENABLED_FAIL"; exit 1; }
    z2k_gvsub_fw_start
    z2k_gvsub_start
    z2k_gvsub_fw_start
    echo "PID_EXISTS=$([ -s "$Z2K_GVSUB_PID" ] && echo 1 || echo 0)"
    z2k_gvsub_stop
    echo "PID_CLEANED=$([ ! -e "$Z2K_GVSUB_PID" ] && echo 1 || echo 0)"
)
check_has "S99 gvsub start/stop succeeded ($IPT_BACKEND)" "PID_EXISTS=1" "$S99_P1"
check_has "S99 gvsub stop removed PID file" "PID_CLEANED=1" "$S99_P1"
check_eq "S99 gvsub passes GODEBUG=asyncpreemptoff=1" "asyncpreemptoff=1" "$(cat /state/gvsub_godebug 2>/dev/null)"
check_eq "S99 gvsub sent SIGHUP on fw reload" "HUP" "$(cat /state/gvsub_sigs 2>/dev/null | head -n 1)"
if grep -qx -- '-no-ipv6' /state/gvsub_args 2>/dev/null; then
    bad "S99 dual-stack omits -no-ipv6" "absent" "present"
else
    ok "S99 dual-stack omits -no-ipv6"
fi

# Проверяем итоговое состояние таблиц после fw_start
V4_OUT_Q=$( PATH="/stub1:$SYS_PATH" iptables -w -t mangle -S OUTPUT | grep -c -- '--queue-num 210 --queue-bypass' || true )
V4_FWD_Q=$( PATH="/stub1:$SYS_PATH" iptables -w -t mangle -S FORWARD | grep -c -- '--queue-num 210 --queue-bypass' || true )
V6_OUT_Q=$( PATH="/stub1:$SYS_PATH" ip6tables -w -t mangle -S OUTPUT | grep -c -- '--queue-num 210 --queue-bypass' || true )
V6_FWD_Q=$( PATH="/stub1:$SYS_PATH" ip6tables -w -t mangle -S FORWARD | grep -c -- '--queue-num 210 --queue-bypass' || true )
check_eq "$IPT_BACKEND iptables mangle OUTPUT has 3 gvsub rules (idempotent)" "3" "$V4_OUT_Q"
check_eq "$IPT_BACKEND iptables mangle FORWARD has 3 gvsub rules (idempotent)" "3" "$V4_FWD_Q"
check_eq "$IPT_BACKEND ip6tables mangle OUTPUT has 3 gvsub rules (idempotent)" "3" "$V6_OUT_Q"
check_eq "$IPT_BACKEND ip6tables mangle FORWARD has 3 gvsub rules (idempotent)" "3" "$V6_FWD_Q"

if PATH="/stub1:$SYS_PATH" iptables -w -t filter -S Z2K_GVSUB_Q >/dev/null 2>&1 \
   || PATH="/stub1:$SYS_PATH" iptables -w -t nat -S Z2K_GVSUB >/dev/null 2>&1 \
   || PATH="/stub1:$SYS_PATH" ip6tables -w -t nat -S Z2K_GVSUB >/dev/null 2>&1; then
    bad "$IPT_BACKEND purged legacy Z2K_GVSUB chains" "absent" "still present"
else
    ok "$IPT_BACKEND purged legacy Z2K_GVSUB chains (v4+v6)"
fi

# Проверка z2k_preflight_v6_gate против ip6tables -t nat
V6_GATE_CHECK=$(
    PATH="/stub1:$SYS_PATH"
    export PATH
    . /state/s99_gvsub.sh
    DISABLE_IPV6=0
    ip6tables -w -t nat -F POSTROUTING 2>/dev/null || :
    NFQWS2_OPT="--lua-desync=z2k_preflight:pos=none:sni=www.google.com:v6"
    z2k_preflight_v6_gate >/dev/null
    echo "NO_NAT=$NFQWS2_OPT"
    ip6tables -w -t nat -A POSTROUTING -o eth0 -j MASQUERADE
    z2k_preflight_v6_gate >/dev/null
    echo "WITH_NAT=$NFQWS2_OPT"
    ip6tables -w -t nat -D POSTROUTING -o eth0 -j MASQUERADE 2>/dev/null || :
)
check_has "preflight_v6_gate keeps :v6 without IPv6 NAT" "NO_NAT=--lua-desync=z2k_preflight:pos=none:sni=www.google.com:v6" "$V6_GATE_CHECK"
check_has "preflight_v6_gate strips :v6 when IPv6 NAT present" "WITH_NAT=--lua-desync=z2k_preflight:pos=none:sni=www.google.com" "$V6_GATE_CHECK"

# Полная остановка правил
(
    PATH="/stub1:$SYS_PATH"
    export PATH
    ZAPRET2_DIR=/opt/zapret2
    ZAPRET_BASE=/opt/zapret2
    DISABLE_IPV6=0
    Z2K_GVSUB_QUEUE=210
    Z2K_GVSUB_CHAIN=Z2K_GVSUB
    . /state/s99_gvsub.sh
    z2k_gvsub_fw_stop
)
V4_LEFT=$(( $( PATH="/stub1:$SYS_PATH" iptables -w -t mangle -S OUTPUT | grep -c -- '--queue-num 210' || true ) + $( PATH="/stub1:$SYS_PATH" iptables -w -t mangle -S FORWARD | grep -c -- '--queue-num 210' || true ) ))
V6_LEFT=$(( $( PATH="/stub1:$SYS_PATH" ip6tables -w -t mangle -S OUTPUT | grep -c -- '--queue-num 210' || true ) + $( PATH="/stub1:$SYS_PATH" ip6tables -w -t mangle -S FORWARD | grep -c -- '--queue-num 210' || true ) ))
check_eq "$IPT_BACKEND iptables gvsub fw_stop leaves 0 rules" "0" "$V4_LEFT"
check_eq "$IPT_BACKEND ip6tables gvsub fw_stop leaves 0 rules" "0" "$V6_LEFT"

# 1.3 Генерация config_official.sh + z2k-diag.sh + live webpanel/cgi/api.sh
cat > /opt/zapret2/config <<'EOF'
ENABLED=1
FWTYPE=iptables
Z2K_YT_AUTOPILOT=auto
Z2K_GV_SERVER_REPLY2=1
Z2K_GV_PREFLIGHT_MODE=auto
Z2K_YT_QUIC_OFF=0
Z2K_QUIC_OFF=0
Z2K_CATEGORY_YOUTUBE=1
Z2K_CATEGORY_RKN=1
Z2K_CATEGORY_DISCORD_VOICE=1
EOF

(
    ZAPRET2_DIR=/opt/zapret2
    CONFIG_DIR=/opt/etc/zapret2
    LISTS_DIR=/opt/zapret2/lists
    export ZAPRET2_DIR CONFIG_DIR LISTS_DIR
    . /opt/zapret2/lib/utils.sh
    . /opt/zapret2/lib/config_official.sh
    create_official_config /opt/zapret2/config >/dev/null 2>&1
)
CFG_TXT=$(cat /opt/zapret2/config)
check_has "create_official_config includes z2k_autopilot_quic" "--lua-desync=z2k_autopilot_quic" "$CFG_TXT"
check_has "create_official_config includes z2k_autopilot_tcp_fastfail" "--lua-desync=z2k_autopilot_tcp_fastfail" "$CFG_TXT"
check_has "create_official_config includes z2k_preflight" "--lua-desync=z2k_preflight" "$CFG_TXT"
check_has "create_official_config includes z2k_autopilot_stall_guard" "--lua-desync=z2k_autopilot_stall_guard" "$CFG_TXT"

cat > /tmp/z2k-gv-policy.dat <<'EOF'
type=header	version=1	updated=1795470000	stale=0	usable_v4=3	usable_v6=1	baseline_rtt_ms=15	ggc_rtt_ms=42	global_quic_blocked=0	preflight_sni=rr1---sn.googlevideo.com	resyn_delay_ms=120	preflight_giveup_ms=900	ggc_stall_guard_ms=2500
type=ip	kind=isp	ip=1.2.3.4	verdict=good_ggc	quic_ok=1
type=ip	kind=google	ip=173.194.1.1	verdict=bad_bypassable	quic_ok=0
EOF
printf '173.194.1.1\trr1---sn.googlevideo.com\t1795470001\n' > /tmp/z2k-gv-observed.tsv
printf '{"status":"ok","ips":2}\n' > /tmp/z2k-gvsub.json

DIAG_FULL=$(sh /opt/zapret2/z2k-diag.sh 2>&1)
check_eq "z2k-diag.sh full exits 0" "0" "$?"
check_has "z2k-diag.sh prints autopilot section" "=== Автопилот видео YouTube ===" "$DIAG_FULL"
check_has "z2k-diag.sh shows Safety Fuse АКТИВЕН" "Safety Fuse       : АКТИВЕН" "$DIAG_FULL"
check_has "z2k-diag.sh shows all 3 autopilot Lua steps in config" "в конфиге         : quic=да fastfail=да stall_guard=да" "$DIAG_FULL"

DIAG_SHORT=$(sh /opt/zapret2/z2k-diag.sh --short 2>&1)
check_eq "z2k-diag.sh --short exits 0" "0" "$?"
check_has "z2k-diag.sh --short outputs z2k=" "z2k=" "$DIAG_SHORT"

DIAG_JSON=$(sh /opt/zapret2/z2k-diag.sh --json 2>&1)
check_eq "z2k-diag.sh --json exits 0" "0" "$?"
if printf '%s' "$DIAG_JSON" | python3 -c "import sys,json; d=json.load(sys.stdin); assert 'version' in d and 'arch' in d" 2>/dev/null; then
    ok "z2k-diag.sh --json emits valid JSON"
else
    bad "z2k-diag.sh --json emits valid JSON" "valid JSON" "$DIAG_JSON"
fi

API_GET=$(REQUEST_METHOD=GET PATH_INFO=/status HTTP_HOST=192.168.1.1:8088 HTTP_X_Z2K_PANEL=1 \
    sh /opt/zapret2/webpanel/cgi/api.sh)
API_BODY=$(printf '%s\n' "$API_GET" | sed -n '/^\r*$/,$p' | tail -n +2)
if printf '%s' "$API_BODY" | python3 -c "
import sys, json
d = json.load(sys.stdin)
assert d['ok'] is True
assert d['toggles']['yt_autopilot'] == 'auto'
assert d['autopilot']['policy_present'] is True
assert d['autopilot']['safety_fuse_ok'] is True
assert d['autopilot']['usable_v4'] == 3
assert d['autopilot']['ips_total'] == 2
" 2>/dev/null; then
    ok "api.sh GET /status returns valid autopilot JSON"
else
    bad "api.sh GET /status returns valid autopilot JSON" "valid autopilot object" "$API_BODY"
fi

# Живой POST /toggle/yt-autopilot -> 0 -> auto через api.sh + ожидание асинхронной джобы
_toggle_and_wait() {
    _val="$1"
    _raw=$(printf 'value=%s\n' "$_val" | CONTENT_LENGTH=$((6 + ${#_val})) REQUEST_METHOD=POST \
        PATH_INFO=/toggle/yt-autopilot HTTP_HOST=192.168.1.1:8088 HTTP_X_Z2K_PANEL=1 \
        sh /opt/zapret2/webpanel/cgi/api.sh)
    _body=$(printf '%s\n' "$_raw" | sed -n '/^\r*$/,$p' | tail -n +2)
    _jid=$(printf '%s' "$_body" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('job',''))" 2>/dev/null)
    [ -n "$_jid" ] || return 1
    _w=0
    while [ "$_w" -lt 15 ]; do
        if [ -f "/tmp/z2k-job-${_jid}.exit" ]; then
            _rc=$(cat "/tmp/z2k-job-${_jid}.exit" 2>/dev/null)
            [ "$_rc" = "0" ] && return 0 || return 1
        fi
        sleep 1
        _w=$((_w + 1))
    done
    return 1
}

if _toggle_and_wait "0"; then
    ok "api.sh POST /toggle/yt-autopilot value=0 completes job exit=0"
else
    bad "api.sh POST /toggle/yt-autopilot value=0" "exit=0" "failed"
fi
check_eq "config updated to Z2K_YT_AUTOPILOT='0'" "0" \
    "$(sed -n 's/^Z2K_YT_AUTOPILOT=//p' /opt/zapret2/config | tail -n 1 | tr -d "\"' ")"

if _toggle_and_wait "auto"; then
    ok "api.sh POST /toggle/yt-autopilot value=auto completes job exit=0"
else
    bad "api.sh POST /toggle/yt-autopilot value=auto" "exit=0" "failed"
fi
API_AFTER=$(REQUEST_METHOD=GET PATH_INFO=/status HTTP_HOST=192.168.1.1:8088 HTTP_X_Z2K_PANEL=1 \
    sh /opt/zapret2/webpanel/cgi/api.sh | sed -n '/^\r*$/,$p' | tail -n +2)
if printf '%s' "$API_AFTER" | python3 -c "
import sys, json
d = json.load(sys.stdin)
assert d['toggles']['yt_autopilot'] == 'auto'
assert d['autopilot']['gvsub_enabled'] is True
" 2>/dev/null; then
    ok "api.sh GET /status after toggle=auto restores yt_autopilot=auto & gvsub_enabled=true"
else
    bad "api.sh GET /status after toggle=auto" "restored" "$API_AFTER"
fi

# =========================================================================
# ПРОФИЛЬ 2: Урезанный роутер (без ip6tables, без -j PPE, DISABLE_IPV6=0 и 1)
# =========================================================================
printf '\n=== [Profile 2] Stripped router (no ip6tables, no PPE, DISABLE_IPV6=0/1) ===\n'
mkdir -p /stripped_bin
OLD_IFS="$IFS"; IFS=:
for _d in $SYS_PATH; do
    [ -d "$_d" ] || continue
    for _f in "$_d"/*; do
        [ -e "$_f" ] || continue
        _b="${_f##*/}"
        case "$_b" in *ip6tables*) continue ;; esac
        [ -e "/stripped_bin/$_b" ] || ln -s "$_f" "/stripped_bin/$_b" 2>/dev/null || :
    done
done
IFS="$OLD_IFS"

rm -f /opt/zapret2/.z2k-ppe-legacy-purged /tmp/.z2k-ppe-connskip30-purged
PPE_NOPPE_RC=0
PPE_NOPPE_ERR=$(
    set +u
    PATH="/stripped_bin"
    export PATH
    . /opt/zapret2/z2k-ppe-deoffload.sh
    z2k_ppe_ensure_rules 2>&1
) || PPE_NOPPE_RC=$?
if [ "$PPE_NOPPE_RC" != "0" ]; then
    ok "PPE ensure_rules returns non-zero cleanly when kernel lacks -j PPE"
else
    bad "PPE ensure_rules without -j PPE" "non-zero" "0"
fi
check_eq "PPE ensure_rules produces empty stderr/stdout without -j PPE" "" "$PPE_NOPPE_ERR"
PPE_RM_RC=0
(
    set +u
    PATH="/stripped_bin"
    export PATH
    . /opt/zapret2/z2k-ppe-deoffload.sh
    z2k_ppe_remove_rules
) 2>/state/ppe_rm_err || PPE_RM_RC=$?
check_eq "PPE remove_rules exits 0 without ip6tables" "0" "$PPE_RM_RC"

# Тест DISABLE_IPV6=0 при отсутствии ip6tables в PATH
S99_NO6_ERR=""
S99_NO6_RC=0
S99_NO6_ERR=$(
    PATH="/stripped_bin"
    export PATH
    ZAPRET_BASE=/opt/zapret2
    FWTYPE=iptables
    DISABLE_IPV6=0
    Z2K_GV_SERVER_REPLY2=1
    Z2K_GVSUB_BIN=/opt/sbin/z2k-detect
    Z2K_GVSUB_QUEUE=210
    Z2K_GVSUB_CHAIN=Z2K_GVSUB
    Z2K_GVSUB_PID=/var/run/z2k-gvsub.pid
    z2k_insmod_fw() { :; }
    . /state/s99_gvsub.sh
    z2k_gvsub_fw_start
    z2k_gvsub_fw_stop
) 2>&1 || S99_NO6_RC=$?
check_eq "S99 gvsub_fw_start+stop DISABLE_IPV6=0 without ip6tables exits 0" "0" "$S99_NO6_RC"
case "$S99_NO6_ERR" in
    *"not found"*) bad "S99 without ip6tables emits no 'not found'" "no error" "$S99_NO6_ERR" ;;
    *) ok "S99 without ip6tables emits zero 'not found' errors" ;;
esac

# Тест DISABLE_IPV6=1 (флаг -no-ipv6 + z2k_preflight_v6_gate)
(
    PATH="/stripped_bin"
    export PATH
    ZAPRET2_DIR=/opt/zapret2
    ZAPRET_BASE=/opt/zapret2
    FWTYPE=iptables
    DISABLE_IPV6=1
    Z2K_GV_SERVER_REPLY2=1
    Z2K_GVSUB_BIN=/opt/sbin/z2k-detect
    Z2K_GVSUB_QUEUE=210
    Z2K_GVSUB_CHAIN=Z2K_GVSUB
    Z2K_GVSUB_PID=/var/run/z2k-gvsub.pid
    Z2K_GVSUB_LOG=/tmp/z2k-log/gvsub.log
    Z2K_GVSUB_STATUS=/tmp/z2k-gvsub.json
    Z2K_GVSUB_IPS=/tmp/z2k-gv-ips.txt
    Z2K_GVSUB_OBSERVED=/tmp/z2k-gv-observed.tsv
    z2k_insmod_fw() { :; }
    rm -f /state/gvsub_args /state/gvsub_godebug
    . /state/s99_gvsub.sh
    z2k_gvsub_start >/dev/null
    z2k_gvsub_stop
)
check_eq "S99 DISABLE_IPV6=1 passes -no-ipv6 to z2k-detect gvsub" "-no-ipv6" "$(grep -x -- '-no-ipv6' /state/gvsub_args || true)"
check_eq "S99 DISABLE_IPV6=1 still passes GODEBUG=asyncpreemptoff=1" "asyncpreemptoff=1" "$(cat /state/gvsub_godebug 2>/dev/null)"

V6_DIS_OUT=$(
    PATH="/stripped_bin"
    export PATH
    . /state/s99_gvsub.sh
    DISABLE_IPV6=1
    NFQWS2_OPT="--lua-desync=z2k_preflight:pos=none:sni=www.google.com:v6"
    z2k_preflight_v6_gate >/dev/null
    printf '%s' "$NFQWS2_OPT"
)
check_eq "preflight_v6_gate strips :v6 when DISABLE_IPV6=1" "--lua-desync=z2k_preflight:pos=none:sni=www.google.com" "$V6_DIS_OUT"

DIAG_NO6=$(PATH="/stripped_bin" sh /opt/zapret2/z2k-diag.sh 2>&1)
check_eq "z2k-diag.sh succeeds without ip6tables" "0" "$?"
check_has "z2k-diag.sh without ip6tables prints autopilot" "=== Автопилот видео YouTube ===" "$DIAG_NO6"

# =========================================================================
# ПРОФИЛЬ 3: test_webpanel_autopilot.sh на BusyBox ash без nfqws2
# =========================================================================
printf '\n=== [Profile 3] test_webpanel_autopilot.sh fallback on BusyBox ash (%s) ===\n' "$GOT_UNAME"
if WP_OUT=$(ash /src/tests/test_webpanel_autopilot.sh 2>&1); then
    ok "test_webpanel_autopilot.sh exits 0 on $GOT_UNAME BusyBox ash"
else
    bad "test_webpanel_autopilot.sh exits 0 on $GOT_UNAME" "0" "non-zero"
    printf '%s\n' "$WP_OUT"
fi
check_has "test_webpanel_autopilot.sh ran flatten+AST branch" "[PASS] flatten+AST:" "$WP_OUT"
check_has "test_webpanel_autopilot.sh ran Lua smoke-check branch" "[PASS] Lua smoke-check" "$WP_OUT"
check_has "test_webpanel_autopilot.sh has SKIPPED: 0" "SKIPPED: 0" "$WP_OUT"
check_has "test_webpanel_autopilot.sh has FAILED: 0" "FAILED: 0" "$WP_OUT"

printf '\n[%s] Router emulation PASSED: %d FAILED: %d\n' "$GOT_UNAME" "$TESTS_PASS" "$TESTS_FAIL"
[ "$TESTS_FAIL" -eq 0 ]
INNER_ROUTER

# ---------------------------------------------------------------------------
# Внутренний сценарий для Блоков B и C (QEMU z2k-detect + матрица Lua)
# ---------------------------------------------------------------------------
cat > "$WORK/src/inner_cross.sh" <<'INNER_CROSS'
#!/bin/sh
set -u

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s: expected=%s actual=%s\n' "$1" "$2" "$3"; }

chmod +x /src/z2k-detect/builds/z2k-detect-linux-* /src/tests/*.sh 2>/dev/null || :

printf '\n=== [Block B] Cross-arch z2k-detect binary execution (QEMU / binfmt) ===\n'
for pair in \
    "amd64:" \
    "386:qemu-i386" \
    "arm:qemu-arm" \
    "arm64:" \
    "mips:qemu-mips" \
    "mipsle:qemu-mipsel" \
    "mips64le:" \
    "riscv64:"
do
    arch="${pair%%:*}"
    q="${pair#*:}"
    bin="/src/z2k-detect/builds/z2k-detect-linux-$arch"
    if [ ! -f "$bin" ]; then
        bad "$arch binary exists" "present" "missing"
        continue
    fi

    # 1) Без аргументов: код 2 + справка с gvsub
    rc=0
    if [ -n "$q" ]; then
        out=$(GODEBUG=asyncpreemptoff=1 "$q" "$bin" 2>&1) || rc=$?
    else
        out=$(GODEBUG=asyncpreemptoff=1 "$bin" 2>&1) || rc=$?
    fi
    case "$rc:$out" in
        2:*"gvsub [-queue N]"*) ok "$arch no-args usage + gvsub advertised" ;;
        *) bad "$arch no-args" "rc=2 with gvsub" "rc=$rc out=$(printf '%s' "$out" | head -c 100)" ;;
    esac

    # 2) gvsub -h: важные флаги автопилота присутствуют
    rc=0
    if [ -n "$q" ]; then
        out=$(GODEBUG=asyncpreemptoff=1 "$q" "$bin" gvsub -h 2>&1) || rc=$?
    else
        out=$(GODEBUG=asyncpreemptoff=1 "$bin" gvsub -h 2>&1) || rc=$?
    fi
    if [ "$rc" = "0" ] || [ "$rc" = "2" ]; then
        missing=""
        for fl in -policy -observed -no-ipv6 -ipfile -status; do
            case "$out" in
                *"$fl"*) ;;
                *) missing="$missing $fl" ;;
            esac
        done
        if [ -z "$missing" ]; then
            ok "$arch gvsub -h flags (-policy -observed -no-ipv6 -ipfile -status)"
        else
            bad "$arch gvsub -h flags" "all flags" "missing:$missing"
        fi
    else
        bad "$arch gvsub -h exit" "0 or 2" "$rc"
    fi

    # 3) gvsub -queue 99999: валидация диапазона очереди (rc=1)
    rc=0
    if [ -n "$q" ]; then
        out=$(GODEBUG=asyncpreemptoff=1 "$q" "$bin" gvsub -queue 99999 2>&1) || rc=$?
    else
        out=$(GODEBUG=asyncpreemptoff=1 "$bin" gvsub -queue 99999 2>&1) || rc=$?
    fi
    case "$rc:$out" in
        1:*"gvsub:"*) ok "$arch gvsub -queue 99999 rejected with rc=1" ;;
        *) bad "$arch gvsub invalid queue" "rc=1 with gvsub:" "rc=$rc out=$out" ;;
    esac
done

# ppc64 (64-bit MSB PowerPC): в Alpine 3.22/binfmt отсутствует qemu-ppc64,
# поэтому проверяем ELF64 big-endian заголовок EM_PPC64 (e_machine=21).
if python3 - /src/z2k-detect/builds/z2k-detect-linux-ppc64 <<'PY_PPC'
import struct, sys
p = sys.argv[1]
with open(p, 'rb') as f:
    hdr = f.read(64)
assert hdr[:4] == b'\x7fELF', hdr[:4]
assert hdr[4] == 2, f"not ELF64: {hdr[4]}"
assert hdr[5] == 2, f"not MSB big-endian: {hdr[5]}"
e_type, e_machine = struct.unpack('>HH', hdr[16:20])
assert e_type == 2, f"not ET_EXEC: {e_type}"
assert e_machine == 21, f"not EM_PPC64: {e_machine}"
PY_PPC
then
    ok "ppc64 ELF64 MSB EM_PPC64 header valid (no qemu-ppc64 in container)"
else
    bad "ppc64 ELF64 MSB header check" "valid EM_PPC64" "invalid"
fi

printf '\n=== [Block C] Multi-Lua matrix (lua5.1 / luajit / lua5.3 / lua5.4) ===\n'
cd /src || exit 1
for L in lua5.1 luajit lua5.3 lua5.4; do
    if ! command -v "$L" >/dev/null 2>&1; then
        bad "$L installed" "present" "missing"
        continue
    fi
    _st="/tmp/st_$L"
    mkdir -p "$_st"
    if Z2K_STATE_DIR_OVERRIDE="$_st" "$L" tests/test_z2k_state_persist.lua >/tmp/lout 2>&1; then
        ok "$L: test_z2k_state_persist.lua"
    else
        bad "$L: test_z2k_state_persist.lua" "0" "fail"
        cat /tmp/lout
    fi
    rm -rf "$_st"

    for T in tests/test_z2k_gv_autopilot.lua tests/test_z2k_gv_autopilot_edge.lua; do
        if "$L" "$T" >/tmp/lout 2>&1; then
            ok "$L: $T"
        else
            bad "$L: $T" "0" "fail"
            cat /tmp/lout
        fi
    done

    if LUA="$L" sh tests/test_lua_guard_mutants.sh >/tmp/lmut 2>&1; then
        ok "$L: test_lua_guard_mutants.sh (all killed)"
    else
        bad "$L: test_lua_guard_mutants.sh" "0" "fail"
        cat /tmp/lmut
    fi
done

printf '\n[Cross+Lua] PASSED: %d FAILED: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
INNER_CROSS

# ---------------------------------------------------------------------------
# Сборка временных образов и запуск всех прогонов
# ---------------------------------------------------------------------------
ensure_binfmt() {
    if ! docker run --rm --platform linux/arm64 "$IMAGE" uname -m >/dev/null 2>&1; then
        printf '>>> Registering multi-arch binfmt_misc handlers...\n'
        docker run --rm --privileged tonistiigi/binfmt --install all >/dev/null 2>&1 || :
    fi
}

TOTAL_FAIL=0

for plat in $ARCHS; do
    arch_id=$(printf '%s' "$plat" | tr '/' '-')
    want_u=""
    case "$plat" in
        linux/amd64)   want_u="x86_64" ;;
        linux/arm64)   want_u="aarch64"; ensure_binfmt ;;
        linux/arm/v7)  want_u="armv7l"; ensure_binfmt ;;
        *)             ensure_binfmt ;;
    esac
    tag="z2k-e2e-router-${arch_id}:${TAG_SFX}"
    printf '>>> Building router image (%s -> %s)...\n' "$plat" "$tag"
    if ! (cd "$WORK/docker" && docker build --platform "$plat" -t "$tag" -f Dockerfile.router . >"$WORK/build.log" 2>&1); then
        echo "[FAIL] docker build failed for $plat"
        cat "$WORK/build.log"
        TOTAL_FAIL=$((TOTAL_FAIL + 1))
        continue
    fi
    BUILT_IMAGES="$BUILT_IMAGES $tag"

    case "$plat" in
        linux/amd64) ;;
        *) ensure_binfmt ;;
    esac
    printf '>>> Running router emulator (%s)...\n' "$plat"
    if ! (cd "$WORK/src" && tar -cf - .) | docker run --rm -i --privileged --network none --platform "$plat" "$tag" ash -c "mkdir /src && tar -xf - -C /src && ash /src/inner_router.sh '$want_u'"; then
        echo "[FAIL] router emulator failed on $plat"
        TOTAL_FAIL=$((TOTAL_FAIL + 1))
    fi
done

ensure_binfmt
cross_tag="z2k-e2e-cross-amd64:${TAG_SFX}"
printf '>>> Building cross-arch + multi-Lua image (%s)...\n' "$cross_tag"
if (cd "$WORK/docker" && docker build --platform linux/amd64 -t "$cross_tag" -f Dockerfile.cross . >"$WORK/build.log" 2>&1); then
    BUILT_IMAGES="$BUILT_IMAGES $cross_tag"
    if ! (cd "$WORK/src" && tar -cf - .) | docker run --rm -i --network none --platform linux/amd64 "$cross_tag" ash -c "mkdir /src && tar -xf - -C /src && ash /src/inner_cross.sh"; then
        echo "[FAIL] cross-arch QEMU or multi-Lua matrix failed"
        TOTAL_FAIL=$((TOTAL_FAIL + 1))
    fi
else
    echo "[FAIL] docker build failed for $cross_tag"
    cat "$WORK/build.log"
    TOTAL_FAIL=$((TOTAL_FAIL + 1))
fi

[ "$TOTAL_FAIL" -eq 0 ]
