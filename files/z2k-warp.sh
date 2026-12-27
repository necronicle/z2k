#!/bin/sh
# /opt/zapret2/z2k-warp.sh — обвязка игрового режима WARP над движком z2k-warpd.
#
# Движок (/opt/sbin/z2k-warpd, наш, Go) владеет туннелем целиком: регистрация,
# транспорты (WireGuard → MASQUE-h2), интерфейс z2ktunN, NAT, liveness,
# реконнект, status.json. Здесь — только то, что честно shell:
#   install   скачать бинарь под арку + зарегистрировать устройство; НИЧЕГО не запускает
#   enable    флаг=1, ipset'ы, S51 start, дождаться ready, маршрут
#   disable   флаг=0, маршрут снять, S51 stop — RSS ноль
#   remove    disable + бинарь удалён; device.json (1 КБ) остаётся, чтобы
#             повторная установка не заводила новое устройство у Cloudflare
#   ipset     перезагрузить оба ipset'а (z2k_warp из списков, z2k_warp_src из devices.txt)
#   selfheal  раз в 25 с из шедулера: демон жив? ready → маршрут, иначе снять (fail open)
#   status    одна строка key=value для панели/меню
#   migrate   списки (как было) + разовая зачистка usque
#
# Коды возврата enable — контракт с панелью и меню:
#   0 — ready (туннель доказанно несёт трафик)
#   2 — включено, туннель поднимается; флаг остаётся, причина — код из status.json
#   1 — нет бинаря / ipset не создать; флаг откатывается
#
# Маршрутизация: только PREROUTING (LAN-клиенты), никогда OUTPUT — собственный
# пакет роутера в TUN ломает reply-path и глушит доступ роутера к CF/GitHub.
# MARK только формой --set-xmark с маской: --set-mark затирает mark-word Keenetic.
#
# Z2K_STUB_PATH — только для тестов (стабы iptables/ip/ipset перед PATH).
export PATH="${Z2K_STUB_PATH:+$Z2K_STUB_PATH:}/opt/sbin:/opt/bin:/opt/usr/sbin:/opt/usr/bin:/sbin:/usr/sbin:/bin:/usr/bin"

ZAPRET2_DIR="${ZAPRET2_DIR:-/opt/zapret2}"

# ОБЩИЕ УТИЛИТЫ — ОБЯЗАТЕЛЬНО, ИНАЧЕ У WARP НЕТ НИ ОДНОГО ЗАПАСНОГО ПУТИ.
#
# Этот скрипт не подключал lib/utils.sh вовсе. Значит `z2k_fetch` в нём не
# существовал, проверка `command -v z2k_fetch` всегда была ложной, и загрузка
# движка сразу уходила на голый `curl` к raw.githubusercontent.com. Ни слоя
# через наш узел, ни jsdelivr, ни gh-proxy — одна попытка и всё.
#
# У человека это выглядело так (06.09.2026): задача шла ровно три минуты,
# `curl: (28) Timed out after 180001 milliseconds`, «engine download failed».
# Ровно один `--max-time 180`, то есть цепочка не отработала ни на шаг.
#
# Тем же махом чинится и проверка суммы: `z2k_sha256_file` здесь тоже
# вызывается через `command -v`, то есть до сих пор молча пропускалась, и
# движок ставился без сверки с манифестом.
if [ -r "$ZAPRET2_DIR/lib/utils.sh" ]; then
    # shellcheck source=/dev/null
    . "$ZAPRET2_DIR/lib/utils.sh" >/dev/null 2>&1
fi
if [ -f "$ZAPRET2_DIR/.z2k-openwrt" ]; then
    . "$ZAPRET2_DIR/lib/openwrt/env.sh"
    . "$ZAPRET2_DIR/lib/openwrt/warp.sh"
fi
CONFIG_FILE="${CONFIG_FILE:-$ZAPRET2_DIR/config}"
WARP_BIN="${WARP_BIN:-/opt/sbin/z2k-warpd}"
WARP_INIT="${WARP_INIT:-/opt/etc/init.d/S51z2k-warp}"
WARP_NDM_HOOK="${WARP_NDM_HOOK:-/opt/etc/ndm/netfilter.d/93-z2k-warp.sh}"
WARP_DEVICE="${WARP_DEVICE:-/opt/etc/z2k-warp/device.json}"
WARP_STATUS="${WARP_STATUS:-/tmp/z2k-warp/status.json}"
WARP_DOMAIN_STATUS="${WARP_DOMAIN_STATUS:-/tmp/z2k-warp/domain-status.json}"
WARP_LOG="${WARP_LOG:-/tmp/z2k-warp/warpd.log}"
# Повтор регистрации из selfheal: не чаще раза в 10 минут, чтобы
# заблокированный API Cloudflare не долбить каждые 25 секунд.
WARP_REG_RETRY="${WARP_REG_RETRY:-600}"
WARP_REG_STAMP="${WARP_REG_STAMP:-/tmp/z2k-warp/register.stamp}"
WARP_LISTS_DIR="${WARP_LISTS_DIR:-$ZAPRET2_DIR/lists/warp}"
WARP_DEVICES_FILE="${WARP_DEVICES_FILE:-$WARP_LISTS_DIR/devices.txt}"
# Исключения: адреса и домены, которые НИКОГДА не идут в WARP, в любом режиме.
# Это не список маршрутизации: он не переключает «весь трафик» в режим списков.
WARP_EXCLUDE_FILE="${WARP_EXCLUDE_FILE:-$WARP_LISTS_DIR/exclude.txt}"
WARP_AWGM_DIR="${WARP_AWGM_DIR:-/opt/etc/awg-manager}"
WARP_IPSET="${WARP_IPSET:-z2k_warp}"
WARP_IPSET_SRC="${WARP_IPSET_SRC:-z2k_warp_src}"
WARP_IPSET_EXCL="${WARP_IPSET_EXCL:-z2k_warp_excl}"   # адреса и подсети из исключений
WARP_IPSET_XDNS="${WARP_IPSET_XDNS:-z2k_warp_xdns}"   # адреса доменов-исключений (пишет warpd)
# IPv6 (см. раздел IPv6): адреса из списков, MAC выбранных устройств, исключения,
# адреса доменов-исключений (пишет warpd), свои сети роутера.
WARP_IPSET6="${WARP_IPSET6:-z2k_warp6}"
WARP_IPSET_SRC6="${WARP_IPSET_SRC6:-z2k_warp_src6}"
WARP_IPSET_EXCL6="${WARP_IPSET_EXCL6:-z2k_warp_excl6}"
WARP_IPSET_XDNS6="${WARP_IPSET_XDNS6:-z2k_warp_xdns6}"
WARP_IPSET_LAN6="${WARP_IPSET_LAN6:-z2k_warp_lan6}"
WARP_FILTER="${WARP_FILTER:-$ZAPRET2_DIR/z2k-warp-list-filter.awk}"
WARP_DOMAINS="${WARP_DOMAINS:-/tmp/z2k-warp/domains.v1}"
WARP_DOMAINS_EXCL="${WARP_DOMAINS_EXCL:-/tmp/z2k-warp/domains-excl.v1}"
WARP_TABLE="${WARP_TABLE:-989}"
WARP_MARK="${WARP_MARK:-0x989}"
WARP_RULE_PREF="${WARP_RULE_PREF:-90}"
WARP_READY_WAIT="${WARP_READY_WAIT:-180}"     # первый поиск узла до 60 с плюс обычный подъём туннеля
WARP_LEGACY_LIST="${WARP_LEGACY_LIST:-$ZAPRET2_DIR/lists/game-warp-ips.txt}"
# Остатки usque-эпохи — только для migrate.
WARP_LEGACY_BIN="${WARP_LEGACY_BIN:-/opt/sbin/z2k-usque}"
WARP_LEGACY_INIT="${WARP_LEGACY_INIT:-/opt/etc/init.d/S51usque}"
WARP_LEGACY_DIR="${WARP_LEGACY_DIR:-/opt/etc/z2k-warp}"
# Регистрация через VPS-релей, если API заблокирован напрямую (как было).
[ -f "$CONFIG_FILE" ] && _warp_cfg_proxy=$(grep -m1 '^Z2K_WARP_VPS_PROXY=' "$CONFIG_FILE" 2>/dev/null | cut -d= -f2- | tr -d '"')
WARP_VPS_PROXY="${WARP_VPS_PROXY:-${_warp_cfg_proxy:-http://z2kwarp:z2kW4rpR3g2026@109.120.146.246:8119}}"
# Only the former stock endpoint moves; custom proxies keep their settings.
case "$WARP_VPS_PROXY" in
    http://z2kwarp:z2kW4rpR3g2026@213.176.74.63:8119|http://z2kwarp:z2kW4rpR3g2026@85.192.60.175:8119) WARP_VPS_PROXY="http://z2kwarp:z2kW4rpR3g2026@109.120.146.246:8119" ;;
esac

# КОРНИ TLS ДЛЯ API CLOUDFLARE. Движок — Go, а Go проверяет сертификат по
# СИСТЕМНОМУ хранилищу: на Keenetic это то, что положила прошивка, плюс то, что
# оставил opkg. Сертификат api.cloudflareclient.com выпущен Let's Encrypt по
# цепочке YE1 → Root YE → ISRG Root X2, и на прошивках без X2 регистрация
# падала навсегда, напрямую и через релей одинаково (релей только пробрасывает
# соединение, TLS идёт до Cloudflare):
#     tls: failed to verify certificate: x509: certificate signed by unknown authority
# Диагностика 2026-10-18: двое суток, ни одной успешной регистрации. Корни мы
# уже возим сами (etc/z2k-roots.pem, ставится каждой установке ради туннеля
# Телеграма) — их просто не видел движок WARP.
#
# SSL_CERT_FILE в Go ЗАМЕНЯЕТ список системных файлов, но не каталогов; поэтому
# каталоги перечисляем явно — прошивки и Entware — и доверия становится только
# больше. Каждая переменная ставится, лишь если путь существует: пустой
# SSL_CERT_FILE обнулил бы пул там, где сейчас всё работает. Экспорт здесь
# покрывает всё, что зовёт движок через этот скрипт: регистрацию, лицензию и
# подъём демона через init (он ставит то же самое и сам — его зовут и мимо нас).
z2k_warp_trust_roots() {
    local _roots="${Z2K_ROOTS_PEM:-$ZAPRET2_DIR/etc/z2k-roots.pem}" _d _dirs=""
    [ -f "$_roots" ] && export SSL_CERT_FILE="$_roots"
    for _d in /etc/ssl/certs /opt/etc/ssl/certs /etc/pki/tls/certs; do
        [ -d "$_d" ] && _dirs="${_dirs:+$_dirs:}$_d"
    done
    [ -n "$_dirs" ] && export SSL_CERT_DIR="$_dirs"
    return 0
}
z2k_warp_trust_roots

_wlog() { echo "[z2k-warp] $*" >&2; }
warp_flag() {
    awk -F= '$1=="GAME_WARP_ENABLED" { value=$2 } END { gsub(/["\047[:space:]]/,"",value); print value }' "$CONFIG_FILE" 2>/dev/null
}
warp_set_flag() {
    command -v set_flag >/dev/null 2>&1 && set_flag GAME_WARP_ENABLED "$1" "$CONFIG_FILE"
}
# Поля status.json / device.json — без jq: ключ → значение.
_json_str() { sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$1" 2>/dev/null | head -1; }
_json_raw() { sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\([a-z0-9.-]*\).*/\1/p" "$1" 2>/dev/null | head -1; }
warp_iface()   { _json_str "$WARP_DEVICE" iface; }

# MASQUE-ЭНДПОИНТ ИЗ ОБХОДА НЕ ИСКЛЮЧАЕТСЯ — И ЭТО ИЗМЕРЕНО, А НЕ ЗАБЫТО.
#
# В r-79.4 он добавлялся в nozapret «чтобы наш собственный handshake не ломал
# десинк». Результат на роутере владельца, по три прогона в каждом состоянии:
#   без nozapret (как в r-79.1/79.2): сквозная проба 9 из 9
#   с   nozapret (как в r-79.4):      сквозная проба 0 из 9
# TLS-сессия в обоих случаях УСТАНАВЛИВАЕТСЯ, но без десинка ТСПУ душит её
# сразу после — туннель «поднят» и не несёт ничего. Ровно это и сломало тех,
# у кого WARP работал. Десинк MASQUE-сессии нужен; ничего не исключаем.
warp_ready()   { [ "$(_json_raw "$WARP_STATUS" ready)" = "true" ]; }
warp_daemon_running() { [ -x "$WARP_INIT" ] && sh "$WARP_INIT" status >/dev/null 2>&1; }

# ---- WARP lists --------------------------------------------------------------
# Two kinds of list live here, and the difference matters:
#
#   $WARP_LISTS_DIR/*.txt        — the user's own. Created and edited from the
#                                  panel, preserved across reinstall, ALWAYS
#                                  loaded. Nothing but the user writes here.
#   $WARP_LISTS_DIR/games/*.txt  — upstream per-game lists, refreshed wholesale
#                                  by z2k-update-lists.sh. Read-only in the
#                                  panel, and loaded ONLY when switched on.
#
# Which game lists are on is recorded in $WARP_ENABLED_FILE, one name per line.
# Absent or empty means none — and that is the state of a fresh install. Storing
# it in a file rather than by renaming .txt out of the way is deliberate: the
# upstream refresh recreates those files, and would silently switch back on
# whatever the user had switched off.
WARP_GAMES_DIR="${WARP_GAMES_DIR:-$WARP_LISTS_DIR/games}"
WARP_ENABLED_FILE="${WARP_ENABLED_FILE:-$WARP_LISTS_DIR/.enabled}"
# Свои списки, наоборот, включены по умолчанию; выключенные человеком
# перечислены в .disabled (см. warp_list_toggle в webpanel/cgi/actions.sh).
WARP_USER_OFF_FILE="${WARP_USER_OFF_FILE:-$WARP_LISTS_DIR/.disabled}"

warp_lists_migrate() {
    [ -d "$WARP_LISTS_DIR" ] || mkdir -p "$WARP_LISTS_DIR" || {
        _wlog "cannot create $WARP_LISTS_DIR"; return 1; }
    mkdir -p "$WARP_GAMES_DIR" 2>/dev/null

    # One-shot purge of the legacy aggregate. It was 14297 entries covering 15%
    # of IPv4 — private space and the user's own LAN included — and it is what
    # made "switch WARP on" mean "lose the internet". It is deleted outright
    # rather than left switched off: a list that is visible but does nothing
    # generates more confusion than its absence. Its 3-way-merge companions go
    # with it; nothing merges any more.
    if [ ! -f "$WARP_LISTS_DIR/.legacy-aggregate-purged" ]; then
        rm -f "$WARP_LISTS_DIR/game-warp-ips.txt" \
              "$WARP_LISTS_DIR/.game-warp-ips.base" \
              "$WARP_LISTS_DIR/.game-warp-ips.upstream" \
              "$WARP_LISTS_DIR/.game-warp-ips.removed" \
              "$WARP_LISTS_DIR/.game-warp-ips.san" 2>/dev/null
        rm -f "$WARP_LEGACY_LIST" 2>/dev/null
        touch "$WARP_LISTS_DIR/.legacy-aggregate-purged" 2>/dev/null || true
        _wlog "legacy aggregate list removed — pick per-game lists in the panel"
    fi

    chmod 644 "$WARP_LISTS_DIR"/*.txt 2>/dev/null
    return 0
}

# Echo the files to load: every user list not switched off, plus each enabled
# game list that actually exists. A name in .enabled with no file behind it
# (upstream dropped it, or the refresh has not run yet) is simply skipped.
warp_active_lists() {
    local f n
    for f in "$WARP_LISTS_DIR"/*.txt; do
        # devices.txt — список УСТРОЙСТВ (источников), он грузится в z2k_warp_src
        # отдельно; сюда, в адреса назначения, ему нельзя.
        [ "$f" = "$WARP_DEVICES_FILE" ] && continue
        # exclude.txt — исключения, а не адреса для туннеля.
        [ "$f" = "$WARP_EXCLUDE_FILE" ] && continue
        [ -f "$f" ] || continue
        if [ -f "$WARP_USER_OFF_FILE" ] && grep -qxF "$(basename "$f" .txt)" "$WARP_USER_OFF_FILE" 2>/dev/null; then
            continue
        fi
        printf '%s\n' "$f"
    done
    [ -f "$WARP_ENABLED_FILE" ] || return 0
    while IFS= read -r n; do
        n=$(printf '%s' "$n" | tr -d ' \t\r')
        [ -n "$n" ] || continue
        case "$n" in
            '#'*|.*|-*) continue ;;
            *[!A-Za-z0-9._-]*) continue ;;
        esac
        [ -f "$WARP_GAMES_DIR/$n.txt" ] && printf '%s\n' "$WARP_GAMES_DIR/$n.txt"
    done < "$WARP_ENABLED_FILE"
    return 0
}

_warp_ipset_count_members() {
    LC_ALL=C ipset list "$1" 2>/dev/null | awk '/^Members:/{m=1;next} m&&NF{n++} END{print n+0}'
}

warp_ipset_count() {
    # Status passes the source set as well, so one request reads both headers.
    local source="${1:-}" headers names counts='? ?' entries devices
    if [ -n "$source" ]; then
        set --
    else
        set -- "$WARP_IPSET"
    fi
    if headers=$(LC_ALL=C ipset list -t "$@" 2>/dev/null); then
        if [ -z "$headers" ] && [ -n "$source" ]; then
            # An empty reply may mean that the kernel has no sets at all.
            if names=$(LC_ALL=C ipset list -n 2>/dev/null) && [ -z "$names" ]; then
                counts='0 0'
            fi
        else
            counts=$(printf '%s\n' "$headers" | LC_ALL=C awk -v dest="$WARP_IPSET" -v source="$source" '
                function get_count(set) {
                    if (set in count) return count[set]
                    if (source != "" && has_headers && !(set in seen)) return 0
                    return "?"
                }
                /^Name: .+/ { name=substr($0, 7); seen[name]=1; has_headers=1 }
                /^Number of entries:[[:space:]]/ && NF==4 && $4 ~ /^[0-9]+$/ && name != "" { count[name]=$4 }
                END { print get_count(dest), get_count(source) }
            ')
        fi
    fi
    entries=${counts% *}
    case "$entries" in ''|'?') entries=$(_warp_ipset_count_members "$WARP_IPSET") ;; esac
    if [ -n "$source" ]; then
        devices=${counts#* }
        case "$devices" in ''|'?') devices=$(_warp_ipset_count_members "$source") ;; esac
        printf '%s %s\n' "$entries" "$devices"
    else
        printf '%s\n' "$entries"
    fi
}

warp_ipset_load() {
    [ -r "$WARP_FILTER" ] || { _wlog "missing WARP destination filter $WARP_FILTER"; return 1; }
    warp_lists_migrate
    ipset create "$WARP_IPSET" hash:net family inet 2>/dev/null
    ipset list "$WARP_IPSET" >/dev/null 2>&1 || { _wlog "cannot create ipset $WARP_IPSET"; return 1; }
    # Lists are user-edited now, so validate STRICTLY (mirrors the webpanel
    # save-time filter in actions.sh warp_list_save — keep in sync):
    #   - octets 0-255 with NO leading zeros (ipset parses 010.1.2.3 as OCTAL
    #     8.1.2.3 — silently wrong address; 08.8.8.8 doesn't parse at all),
    #   - first octet >= 1, prefix 1-32 (hash:net rejects cidr 0),
    # because ONE line ipset can't parse aborts the whole restore stream.
    # Defence in depth for that abort: load into a TEMP set and atomically
    # `ipset swap` it in — a failed restore then leaves the LIVE set intact
    # instead of the old flush-first stream that left it empty.
    # An empty/absent set of lists is a VALID state (user deleted everything):
    # the set just becomes empty and the PBR marks match nothing.
    local tmpset="${WARP_IPSET}_new"
    ipset destroy "$tmpset" 2>/dev/null
    ipset create "$tmpset" hash:net family inet 2>/dev/null
    ipset list "$tmpset" >/dev/null 2>&1 || { _wlog "cannot create temp ipset $tmpset"; return 1; }
    if warp_active_lists | while IFS= read -r _wl; do cat "$_wl" 2>/dev/null; done \
        | awk -v mode=ipset -f "$WARP_FILTER" \
        | awk -v set="$tmpset" '{ print "add " set " " $0 " -exist" }' \
        | ipset restore -exist 2>/dev/null; then
        ipset swap "$tmpset" "$WARP_IPSET" 2>/dev/null \
            || { _wlog "ipset swap failed — keeping previous set"; ipset destroy "$tmpset" 2>/dev/null; return 1; }
        ipset destroy "$tmpset" 2>/dev/null
        _wlog "warp ipset loaded: $(warp_ipset_count) entries"
    else
        _wlog "ipset restore failed — keeping previous set ($(warp_ipset_count) entries)"
        ipset destroy "$tmpset" 2>/dev/null
        return 1
    fi
}


# ---- устройства, для которых действуют списки WARP ------------------------------------------------
# devices.txt: IPv4 или MAC по строке. MAC → IP через таблицу соседей либо
# активную запись Keenetic; офлайн-устройство пропускается до selfheal.
warp_devices_ips() {
    [ -s "$WARP_DEVICES_FILE" ] || return 0
    # Таблица соседей — переменной, не временным файлом: каталог для файла
    # (/tmp/z2k-warp) появляется только с первым стартом демона, и до него
    # весь список устройств молча терялся (ловилось CI, не глазами).
    # Одной строкой через «;»: многострочное значение в awk -v — ошибка
    # «newline in string» и у BSD awk, и у mawk.
    local neigh hotspot ndmc_bin="${WARP_NDMC:-ndmc}"
    # Только IPv4: `ip neigh` без -4 отдаёт и fe80::… с тем же MAC, запись
    # перекрывала IPv4, в restore уезжал IPv6 для hash:ip inet — и весь поток
    # отвергался, сет оставался пустым («устройств: 0» при записанном MAC).
    neigh=$(ip -4 neigh show 2>/dev/null | awk '$0 ~ /lladdr/ {for (i=1;i<=NF;i++) if ($i=="lladdr") printf "%s %s;", tolower($(i+1)), $1}')
    [ -x /bin/ndmc ] && [ -z "${WARP_NDMC:-}" ] && ndmc_bin=/bin/ndmc
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
        hotspot=$(ow_warp_neighbors | awk -F '\037' '$5 {printf "%s %s;", $1, $2}')
    elif command -v "$ndmc_bin" >/dev/null 2>&1; then
        # The panel gets its device list from this same Keenetic database.
        # Its active IPv4 survives gaps in the Linux neighbour cache. Never
        # use an offline registration: its old IP may now belong to someone else.
        hotspot=$(LD_LIBRARY_PATH= "$ndmc_bin" -c "show ip hotspot" 2>/dev/null | awk '
        function flush() { if (active && mac != "" && ip != "") printf "%s %s;", tolower(mac), ip }
        {
            sub(/^[ \t]+/, ""); k=$1; sub(/^[^:]*:[ \t]*/, ""); v=$0
            if (k == "mac:") { flush(); mac=v; ip=""; active=0 }
            else if (k == "ip:") ip=v
            else if (k == "active:") active=(v == "yes")
        }
        END { flush() }')
    fi
    awk -v neigh="$neigh" -v hotspot="$hotspot" '
    BEGIN {
        n = split(hotspot, lines, ";"); for (i = 1; i <= n; i++) { split(lines[i], f, " "); if (f[1] != "") mac[f[1]] = f[2] }
        n = split(neigh, lines, ";"); for (i = 1; i <= n; i++) { split(lines[i], f, " "); if (f[1] != "") mac[f[1]] = f[2] }
    }
    # --- z2k warp SOURCE filter (canonical; keep byte-identical in both copies) ---
    # Поле означает УСТРОЙСТВО В ЛОКАЛЬНОЙ СЕТИ, и фильтр обязан это отражать.
    # Раньше принималось всё с первым октетом 1-255 — включая 127.0.0.1 и любой
    # ПУБЛИЧНЫЙ адрес. Цена ошибки не теоретическая: MARK-правило для источников
    # стоит в PREROUTING БЕЗ `-i`, то есть матчится и на lo, и на входе с WAN.
    # Публичный адрес в этом списке метит ВХОДЯЩИЙ трафик от того хоста и уводит
    # ответы ему в туннель — так можно отрезать роутеру, например, его апстрим.
    # Поэтому: только приватные и CGNAT-диапазоны, где LAN-устройство и живёт.
    # Отброшенное не теряется молча — панель возвращает "entries=N dropped=M".
    function ip_ok(s,  o) {
        if (s !~ /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/) return 0
        split(s, o, ".")
        if (o[1] > 255 || o[2] > 255 || o[3] > 255 || o[4] > 255) return 0
        if (o[1] == 10) return 1
        if (o[1] == 172 && o[2] >= 16 && o[2] <= 31) return 1
        if (o[1] == 192 && o[2] == 168) return 1
        if (o[1] == 100 && o[2] >= 64 && o[2] <= 127) return 1
        return 0
    }
    # --- end z2k warp SOURCE filter ---
    {
        sub(/\r$/, ""); gsub(/^[ \t]+|[ \t]+$/, "")
        if ($0 == "" || $0 ~ /^#/) next
        s = tolower($0); gsub(/-/, ":", s)
        if (s ~ /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/) { if ((s in mac) && ip_ok(mac[s])) print mac[s]; next }
        if (ip_ok($0)) print $0
    }' "$WARP_DEVICES_FILE"
}

warp_ipset_src_load() {
    local tmpset="${WARP_IPSET_SRC}_new"
    ipset create "$WARP_IPSET_SRC" hash:ip family inet -exist 2>/dev/null || return 1
    ipset destroy "$tmpset" 2>/dev/null
    ipset create "$tmpset" hash:ip family inet 2>/dev/null || return 1
    if ! warp_devices_ips | awk -v set="$tmpset" '{ print "add " set " " $0 " -exist" }' | ipset restore -exist 2>/dev/null \
        || ! ipset swap "$tmpset" "$WARP_IPSET_SRC" 2>/dev/null; then
        ipset destroy "$tmpset" 2>/dev/null
        return 1
    fi
    ipset destroy "$tmpset" 2>/dev/null
    return 0
}

warp_domains_load() {
    local tmp="${WARP_DOMAINS}.new.$$" count
    [ -r "$WARP_FILTER" ] || { _wlog "missing WARP destination filter $WARP_FILTER"; return 1; }
    mkdir -p "$(dirname "$WARP_DOMAINS")" || return 1
    { printf 'v1\n'; warp_active_lists | while IFS= read -r _wl; do cat "$_wl" 2>/dev/null; done \
        | awk -v mode=domains -f "$WARP_FILTER" | LC_ALL=C sort -u; } > "$tmp" || { rm -f "$tmp"; return 1; }
    count=$(awk 'END { print NR - 1 }' "$tmp")
    if [ "$count" -gt 4096 ]; then
        _wlog "too many WARP domain rules: $count; domain routing disabled, static routes preserved"
        printf 'v1\n' > "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    mv -f "$tmp" "$WARP_DOMAINS"
}

# Наборы исключений. Параметры z2k_warp_xdns обязаны совпадать с теми, с
# которыми его создаёт warpd (domainroute.ExclSet): -exist с другими параметрами
# — ошибка, и первый же старт одного из двух упал бы.
warp_excl_sets_ensure() {
    ipset create "$WARP_IPSET_EXCL" hash:net family inet -exist 2>/dev/null \
        && ipset create "$WARP_IPSET_XDNS" hash:ip family inet timeout 3600 maxelem 8192 -exist 2>/dev/null
}

# exclude.txt: адреса и подсети — в z2k_warp_excl (подмена целиком, как у
# списков); домены — файлом наблюдателю warpd, который кладёт их адреса из
# ответов DNS в z2k_warp_xdns. Фильтр строк тот же, что у списков.
warp_excl_load() {
    local tmpset="${WARP_IPSET_EXCL}_new" tmp="${WARP_DOMAINS_EXCL}.new.$$" count
    [ -r "$WARP_FILTER" ] || { _wlog "missing WARP destination filter $WARP_FILTER"; return 1; }
    warp_excl_sets_ensure || { _wlog "cannot create WARP exclusion sets"; return 1; }
    ipset destroy "$tmpset" 2>/dev/null
    ipset create "$tmpset" hash:net family inet 2>/dev/null || return 1
    if ! { [ ! -f "$WARP_EXCLUDE_FILE" ] || awk -v mode=ipset -f "$WARP_FILTER" "$WARP_EXCLUDE_FILE"; } \
            | awk -v set="$tmpset" '{ print "add " set " " $0 " -exist" }' | ipset restore -exist 2>/dev/null \
        || ! ipset swap "$tmpset" "$WARP_IPSET_EXCL" 2>/dev/null; then
        ipset destroy "$tmpset" 2>/dev/null
        _wlog "cannot load WARP exclusions — keeping previous set"
        return 1
    fi
    ipset destroy "$tmpset" 2>/dev/null
    mkdir -p "$(dirname "$WARP_DOMAINS_EXCL")" || return 1
    { printf 'v1\n'; [ ! -f "$WARP_EXCLUDE_FILE" ] \
        || awk -v mode=domains -f "$WARP_FILTER" "$WARP_EXCLUDE_FILE" | LC_ALL=C sort -u; } > "$tmp" || { rm -f "$tmp"; return 1; }
    count=$(awk 'END { print NR - 1 }' "$tmp")
    if [ "$count" -gt 4096 ]; then
        _wlog "too many WARP exclusion domains: $count; domain exclusions disabled, static ones kept"
        printf 'v1\n' > "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    mv -f "$tmp" "$WARP_DOMAINS_EXCL"
}

# Все три входа используют один z2k_warp_new. Блокировка только вокруг
# swap не спасает: второй restore успевает затереть уже загруженный набор.
# PID в имени вложенного каталога позволяет убрать именно умершего владельца,
# не удалив новый замок в гонке двух уборщиков.
warp_ipset_all() (
    local pending="${WARP_DOMAINS}.reload-pending" lock="${WARP_DOMAINS}.reload-lock"
    local waited=0 owner pid me rest action="${1:-}" generation="${2:-}"
    # $$ в подоболочке принадлежит родителю, который может завершиться раньше.
    read -r me rest < /proc/self/stat || me=$$
    mkdir -p "$(dirname "$pending")" "$WARP_OP_DIR" || exit 1
    # Запрос, пришедший после чтения исходников первым процессом, обязан
    # пережить его успешный swap, даже если ожидание замка истекло.
    touch "$pending.request" || exit 1
    while ! mkdir "$lock" 2>/dev/null; do
        for owner in "$lock"/[0-9]*; do
            [ -d "$owner" ] || continue
            pid=${owner##*/}
            case "$pid" in *[!0-9]*) continue ;; esac
            kill -0 "$pid" 2>/dev/null || rmdir "$owner" 2>/dev/null
        done
        [ "$waited" -lt "$WARP_OP_LOCK_WAIT" ] || exit 1
        sleep 1
        waited=$((waited + 1))
        rmdir "$lock" 2>/dev/null || :
    done
    mkdir "$lock/$me" || exit 1
    # Другой уборщик мог убрать пустой каталог между двумя mkdir.
    set -- "$lock"/[0-9]*
    if [ "$#" != 1 ] || [ "$1" != "$lock/$me" ]; then
        rmdir "$lock/$me" 2>/dev/null
        exit 1
    fi
    local op_locked=0
    trap '[ "$op_locked" = 0 ] || warp_op_unlock; rmdir "$lock/$me" "$lock" 2>/dev/null || :' EXIT
    trap 'exit 1' HUP INT TERM
    # Сначала reload-lock, затем op.lock. Ожидание загрузки не блокирует
    # выключение. Перед применением проверяем, актуален ли ещё запрос.
    warp_op_lock managed "$me" || exit 1
    op_locked=1
    if [ -n "$action" ]; then warp_action_current "$action" "$generation" || exit 3; fi
    # Пустой набор допустим. Повтор нужен только после оборванной загрузки.
    mv -f "$pending.request" "$pending" 2>/dev/null || touch "$pending" || exit 1
    warp_ipset_apply || exit 1
    rm -f "$pending"
)

warp_ipset_apply() {
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then ow_warp_claim || return 1; fi
    warp_ipset_load || return 1
    warp_domains_load || return 1
    warp_excl_load || return 1
    # IPv6-записи списков и исключений. Сбой здесь не мешает IPv4.
    if warp_ip6_ok; then
        { warp_sets6_ensure && warp_ipset6_load && warp_excl6_load; } || _wlog "IPv6: адреса из списков не загружены"
    fi
    warp_policy_sync
}

# The target Keenetic kernel does not support hash:net,net. The observer uses
# one timeout hash:ip set per LAN client; only canonical private/CGNAT names
# are considered ours when restoring or removing policy rules.
warp_dns_client_sets() {
    ipset list -n 2>/dev/null | awk '
        /^z2kd_/ {
            client = substr($0, 6)
            if (split(client, o, ".") != 4) next
            bad=0
            for (i=1;i<=4;i++) if (o[i] !~ /^[0-9]+$/ || length(o[i])>3 || o[i]>255 ||
                                    (length(o[i])>1 && substr(o[i],1,1)=="0")) bad=1
            if (bad) next
            if (!(o[1]==10 || (o[1]==172 && o[2]>=16 && o[2]<=31) ||
                  (o[1]==192 && o[2]==168) || (o[1]==100 && o[2]>=64 && o[2]<=127))) next
            print $0, client
        }'
}

warp_dns_sets_destroy() {
    local failed=0
    warp_dns_client_sets | while read -r set client; do
        ipset destroy "$set" 2>/dev/null || exit 1
    done || failed=1
    warp_dns_client_sets6 | while read -r set; do
        ipset destroy "$set" 2>/dev/null || exit 1
    done || failed=1
    return "$failed"
}

# Fixed standalone names plus actual server pins from AWG Manager. Never infer
# WDTT ownership from the OpkgTun number or include client/egress tunnels.
warp_wdtt_ifaces() {
    [ "${Z2K_PLATFORM:-}" != openwrt ] || return 0
    local managed=""
    if [ -e "$WARP_AWGM_DIR/proxy-instances.json" ] || [ -e "$WARP_AWGM_DIR/wdtt.json" ]; then
        managed=$("$WARP_BIN" wdtt-ifaces --awg-dir "$WARP_AWGM_DIR") || return 1
    fi
    { printf '%s\n' wdtt0 wdttraw0; [ -z "$managed" ] || printf '%s\n' "$managed"; } | LC_ALL=C sort -u
}

# Копии ответов DNS снимаем в обоих семействах. Устройства с IPv6 (macOS, iOS,
# Android) спрашивают DNS роутера по IPv6, и A-записи тоже: замер 14.11 на Mac —
# все запросы к fe80::…:53 роутера, ни одного к 192.168.1.1. Пока копии были
# только в iptables, наблюдатель этих ответов не видел, и домены в списках и
# исключениях WARP у таких устройств не действовали вовсе. Нет ip6tables или
# IPv6 в ядре — работаем как раньше, только по IPv4.
WARP_IP6TABLES="${WARP_IP6TABLES:-ip6tables}"
warp_dns_capture_tools() {
    printf '%s\n' iptables
    "$WARP_IP6TABLES" -w -t filter -S OUTPUT >/dev/null 2>&1 && printf '%s\n' "$WARP_IP6TABLES"
    return 0
}

# Ответы DNS для устройств идут в очередь 189: warpd отпускает ответ, когда
# его адреса уже в наборах. С копией (NFLOG) устройство успевало открыть
# соединение раньше: захват 14.11 — SYN через 3 мс после ответа, адрес в
# наборе позже, и первое соединение к исключению уходило в WARP и висело.
# --queue-bypass: warpd не слушает — ответ идёт дальше, как без правила.
# Дольше 0,5 с warpd ответ не держит (domainroute/hold.go). ACCEPT очереди
# завершает цепочку filter для ответа — как штатный ESTABLISHED ACCEPT NDM.
# Ядро без NFQUEUE — копия NFLOG, как было, без придерживания.
WARP_DNS_QUEUE="NFQUEUE --queue-num 189 --queue-bypass"
WARP_DNS_COPY="NFLOG --nflog-group 189 --nflog-range 4096"

# Снять правило со всеми копиями: -D, пока -C его находит, но не больше 8
# раз — неверный ответ -C (сломанный бинарь, заглушка в тестах) не должен
# вешать selfheal навсегда.
_warp_rule_purge() {
    local ipt="$1" t="$2" ch="$3" i=0
    shift 3
    while [ "$i" -lt 8 ] && "$ipt" -w -t "$t" -C "$ch" "$@" 2>/dev/null; do
        "$ipt" -w -t "$t" -D "$ch" "$@" 2>/dev/null || return 1
        i=$((i + 1))
    done
    [ "$i" -lt 8 ] || ! "$ipt" -w -t "$t" -C "$ch" "$@" 2>/dev/null
}

# Совпадение правила ответа DNS: цепочка, выход, протокол.
warp_dns_match() {
    if [ "$1" = FORWARD ]; then
        printf '%s\n' "-o $2 -p $3 --sport 53 -m conntrack --ctstate ESTABLISHED"
    else
        printf '%s\n' "-o $2 -p $3 --sport 53"
    fi
}

# Discover only our DNS rules (queue or copy), including retired AWG Manager
# pins. Cleanup must remain possible after the manager config is removed or
# becomes unreadable.
warp_dns_capture_outputs() {
    local ch ipt snapshot
    snapshot=$(
        for ipt in $(warp_dns_capture_tools); do
            for ch in OUTPUT FORWARD; do
                "$ipt" -w -t filter -S "$ch" 2>/dev/null || exit 1
            done
        done
    ) || return 1
    printf '%s\n' "$snapshot" | awk '
        /--sport 53 / && ((/-j NFLOG / && /--nflog-group 189( |$)/) || (/-j NFQUEUE / && /--queue-num 189( |$)/)) {
            for (i=1;i<NF;i++) if ($i=="-o" && $(i+1) ~ /^[a-zA-Z][a-zA-Z0-9_.+-]*$/) print $(i+1)
        }' | LC_ALL=C sort -u
}

# На стабильном роутере поштучная проверка каждого выхода порождала
# десятки iptables каждые 30 с. Доверяем лишь полному снимку обеих цепочек
# без старых копий. При любом отличии остаётся обычная проверка через -C.
warp_dns_complete() {
    local output forward
    output=$("$1" -w -t filter -S OUTPUT 2>/dev/null) || return 1
    forward=$("$1" -w -t filter -S FORWARD 2>/dev/null) || return 1
    printf '%s\n' "$output" "$forward" | LC_ALL=C awk -v outputs="$2" -v queue="$WARP_DNS_QUEUE" -v copy="$WARP_DNS_COPY" '
        BEGIN {
            n=split(outputs,dev," ")
            # iptables-nft omits the deprecated range from its snapshot.
            display_copy=copy
            sub(/ --nflog-range [0-9]+$/, "", display_copy)
            for(i=1;i<=n;i++) for(j=1;j<=2;j++) {
                proto=(j==1?"udp":"tcp")
                matchpart=" -o " dev[i] " -p " proto " --sport 53"
                output="-A OUTPUT" matchpart " -j "
                forward="-A FORWARD" matchpart " -m conntrack --ctstate ESTABLISHED -j "
                want[output queue]=want[forward queue]=1
                old[output copy]=old[forward copy]=1
                old[output display_copy]=old[forward display_copy]=1
            }
        }
        /-j NF(LOG|QUEUE) / {
            sub(/-p udp -m udp /,"-p udp ")
            sub(/-p tcp -m tcp /,"-p tcp ")
            if ($0 in old) bad=1
            delete want[$0]
        }
        END {
            for(rule in want) exit 1
            if(!n || bad) exit 1
        }'
}

warp_dns_capture_up() {
    local ch proto out ifaces ipt m defaults="br+ nwg+"
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then defaults=$(ow_warp_lan) || return 1; fi
    ifaces=$(warp_wdtt_ifaces) || return 1
    ifaces=$(printf '%s' "$ifaces" | tr '\n' ' ')
    for out in $(warp_dns_capture_outputs); do
        case " $defaults $ifaces " in
            *" $out "*) ;;
            *) warp_dns_capture_down "$out" || return 1 ;;
        esac
    done
    for ipt in $(warp_dns_capture_tools); do
        warp_dns_complete "$ipt" "$defaults $ifaces" && continue
        for out in $defaults $ifaces; do
            for ch in OUTPUT FORWARD; do
                for proto in udp tcp; do
                    m=$(warp_dns_match "$ch" "$out" "$proto")
                    # shellcheck disable=SC2086 # fixed generated rule arguments
                    if "$ipt" -w -t filter -C "$ch" $m -j $WARP_DNS_QUEUE 2>/dev/null \
                        || "$ipt" -w -t filter -I "$ch" $m -j $WARP_DNS_QUEUE 2>/dev/null; then
                        # Очередь стоит — копия того же ответа не нужна.
                        # shellcheck disable=SC2086 # fixed generated rule arguments
                        _warp_rule_purge "$ipt" filter "$ch" $m -j $WARP_DNS_COPY
                    else
                        "$ipt" -w -t filter -C "$ch" $m -j $WARP_DNS_COPY 2>/dev/null \
                            || "$ipt" -w -t filter -I "$ch" $m -j $WARP_DNS_COPY 2>/dev/null
                    fi
                done
            done
        done
    done
}

warp_dns_capture_down() {
    local ch proto out ifaces ipt m target failed=0
    if [ "$#" -gt 0 ]; then ifaces="$*"; else ifaces=$(warp_dns_capture_outputs) || return 1; fi
    for ipt in $(warp_dns_capture_tools); do
        for out in $ifaces; do
            for ch in OUTPUT FORWARD; do
                for proto in udp tcp; do
                    m=$(warp_dns_match "$ch" "$out" "$proto")
                    for target in "$WARP_DNS_QUEUE" "$WARP_DNS_COPY"; do
                        # shellcheck disable=SC2086 # fixed generated rule arguments
                        _warp_rule_purge "$ipt" filter "$ch" $m -j $target || failed=1
                    done
                done
            done
        done
    done
    return "$failed"
}

# ---- маршрутизация --------------------------------------------------------------
# Снять правила в OUTPUT — ОТДЕЛЬНО И БЕЗУСЛОВНО.
#
# До r-62 мы метили трафик в mangle OUTPUT. Это ЕДИНСТВЕННЫЙ механизм, которым
# мы вообще способны увести пакеты, порождённые самим роутером, — то есть и его
# собственные DNS-запросы, если адрес апстрима попал в набор. Сейчас мы такие
# правила не ставим, но снимали их только в warp_pbr_down, а он вызывается лишь
# при выключении WARP и при НЕ поднявшемся туннеле. На роутере с живым WARP
# реликт не подметался никогда и в диагностику не попадал: print_warp считает
# только PREROUTING.
#
# Поэтому чистим при каждом подъёме: апгрейд с любой старой версии снимает след
# сам, без участия человека.
warp_pbr_clear_output() {
    local set mk
    for set in "$WARP_IPSET dst" "$WARP_IPSET_SRC src"; do
        for mk in "--set-xmark $WARP_MARK/$WARP_MARK" "--set-mark $WARP_MARK"; do
            # shellcheck disable=SC2086
            while iptables -w -t mangle -C OUTPUT -m set --match-set $set -j MARK $mk 2>/dev/null; do
                # shellcheck disable=SC2086
                iptables -w -t mangle -D OUTPUT -m set --match-set $set -j MARK $mk 2>/dev/null || break
                _wlog "снят реликт до-r-62: mangle OUTPUT $set"
            done
        done
    done
}

warp_pbr_up() {
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
        ow_warp_claim && ow_warp_forward up || return 1
    fi
    local iface; iface=$(warp_iface)
    [ -n "$iface" ] || { _wlog "нет имени интерфейса в device.json"; return 1; }
    warp_pbr_clear_output
    ip route replace default dev "$iface" table "$WARP_TABLE" 2>/dev/null || [ "${Z2K_PLATFORM:-}" != openwrt ] || return 1
    ip rule show 2>/dev/null | grep -q "fwmark $WARP_MARK" \
        || ip rule add pref "$WARP_RULE_PREF" fwmark "$WARP_MARK/$WARP_MARK" table "$WARP_TABLE" 2>/dev/null \
        || [ "${Z2K_PLATFORM:-}" != openwrt ] || return 1
    warp_policy_sync
}

# Есть ли в файле выбора хоть одна запись: не пустая строка и не комментарий.
_warp_has_entries() {
    awk '{ sub(/^[ \t]+/, ""); if ($0!="" && $0!~/^#/) found=1 } END { exit !found }' "$1" 2>/dev/null
}

# Destinations that stay direct in the whole-traffic modes: router/LAN,
# private networks and non-unicast.
WARP_LOCAL_DSTS="0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/3"

# Full-device mode is explicit: saved device selection and NO active list.
# An empty/invalid active list must not silently expand to all destinations.
warp_full_device_mode() {
    _warp_has_entries "$WARP_DEVICES_FILE" || return 1
    # A selected but temporarily missing game list remains list mode.
    _warp_has_entries "$WARP_ENABLED_FILE" && return 1
    [ -z "$(warp_active_lists)" ]
}

# ВЕСЬ ТРАФИК СЕТИ. Решение владельца 11.10.2026: включённый WARP без выбранных
# устройств и без включённых списков заворачивает весь интернет-трафик LAN —
# люди просили, а 0.0.0.0/0 в список не положить (hash:net не берёт /0).
#
# Условия те же, что у режима устройства, кроме самих устройств, и решают по
# ВЫБОРУ человека, а не по содержимому ipset. Поэтому выбранный, но ещё не
# скачанный игровой список и включённый пустой свой список остаются режимом
# списков (ничего не заворачиваем): упавшее обновление списков не превращает
# «игры» во «весь интернет».
warp_all_traffic_mode() {
    _warp_has_entries "$WARP_DEVICES_FILE" && return 1
    _warp_has_entries "$WARP_ENABLED_FILE" && return 1
    [ -z "$(warp_active_lists)" ]
}

warp_wdtt_flag() { grep -m1 '^Z2K_WARP_WDTT=' "$CONFIG_FILE" 2>/dev/null | cut -d= -f2 | tr -d '" '; }

# Входы в цепочку для режима «весь трафик» — только локальная сеть: br+ —
# сегменты LAN Keenetic (дом, гости), nwg+ — клиенты его WG-сервера с частными
# адресами, как и в режиме списков. WAN (ppp0, ethN) сюда не входит: иначе
# ответы из интернета маркировались бы и уходили в туннель. Один список и для
# установки, и для снятия (warp_policy_legacy_clear).
warp_all_entries() {
    local subnet iface ifaces
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
        iface=$(ow_warp_lan) || return 1
        printf '%s\n' "-i $iface"
        return 0
    fi
    printf '%s\n' "-i br+"
    for subnet in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10; do
        printf '%s\n' "-i nwg+ -s $subnet"
    done
    # Клиенты WDTT входят только по своему тумблеру Z2K_WARP_WDTT, как и в
    # режиме списков. Для снятия ($1=all) берём все интерфейсы WDTT независимо
    # от тумблера: выключенный между установкой и снятием тумблер не должен
    # оставить вход висеть.
    if [ "$1" = all ] || [ "$(warp_wdtt_flag)" = 1 ]; then
        ifaces=$(warp_wdtt_ifaces 2>/dev/null) || ifaces="wdtt0 wdttraw0"
        for iface in $ifaces; do printf '%s\n' "-i $iface"; done
    fi
}

# СОЕДИНЕНИЕ ДЕРЖИТ МАРШРУТ. Путь решает первый пакет, дальше соединение
# идёт тем же путём. Метка ставилась на каждый пакет, и соединение меняло путь
# на ходу: захват 14.11 — рукопожатие через WARP, адрес лёг в исключения, и
# ClientHello того же соединения ушёл в ppp0 с другим адресом отправителя;
# сервер его не знает, соединение висит. Так же рвались сессии через WARP,
# когда истекал адрес домена в наборе, и прямые — когда адрес в набор попадал.
#
# Через WARP шло то соединение, у которого ответный адрес — адрес туннеля
# (addr_v4 из device.json, от транспорта не зависит; MASQUERADE на z2ktunN).
# ! -i туннеля: ответы из туннеля метить нельзя — их маршрут обратно в LAN.
# Правила стоят первыми, раньше исключений: начатое через WARP соединение к
# только что исключённому адресу доживает через WARP, а не обрывается.
warp_tunnel_addr() {
    local addr; addr=$(_json_str "$WARP_DEVICE" addr_v4)
    case "$addr" in ''|*[!0-9.]*) return 0 ;; esac
    printf '%s\n' "$addr"
}

# Совпадение «пакет соединения, начатого через WARP». Пусто — адреса или
# интерфейса нет, правил не ставим. Адрес — с /32: iptables 1.4.21 печатает
# --ctrepldst без маски, но -C и -D с адресом без маски правила не находят
# (проверено на роутере 14.11). Сравнивая с выводом -S, маску убираем
# (warp_ct_unmask), снимая по выводу -S — возвращаем (warp_ct_mask).
# Адрес бывает и в конце строки — у входа в цепочку без « -j Z2K_WARP».
warp_ct_unmask() {
    sed -e 's#--ctrepldst \([0-9.]*\)/32\( \)#--ctrepldst \1\2#' -e 's#--ctrepldst \([0-9.]*\)/32$#--ctrepldst \1#' \
        -e 's#--ctrepldst \([0-9a-f:]*\)/128\( \)#--ctrepldst \1\2#' -e 's#--ctrepldst \([0-9a-f:]*\)/128$#--ctrepldst \1#'
}
warp_ct_mask() {
    sed -e 's#--ctrepldst \([0-9.]*\)\( \)#--ctrepldst \1/32\2#' -e 's#--ctrepldst \([0-9.]*\)$#--ctrepldst \1/32#' \
        -e 's#--ctrepldst \([0-9a-f:]*:[0-9a-f:]*\)\( \)#--ctrepldst \1/128\2#' -e 's#--ctrepldst \([0-9a-f:]*:[0-9a-f:]*\)$#--ctrepldst \1/128#'
}

warp_sticky_match() {
    local iface addr
    iface=$(warp_iface); addr=$(warp_tunnel_addr)
    [ -n "$iface" ] && [ -n "$addr" ] || return 0
    printf '%s\n' "! -i $iface -m conntrack --ctstate RELATED,ESTABLISHED --ctrepldst $addr/32"
}

warp_sticky_rules() {
    local m; m=$(warp_sticky_match)
    [ -n "$m" ] || return 0
    printf '%s\n' "$m -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
    printf '%s\n' "-m conntrack --ctstate RELATED,ESTABLISHED -j RETURN"
}

# Вход в цепочку для соединений через WARP, у которых пропал свой вход:
# истёк адрес домена в наборе, сняли устройство, выключили список.
warp_sticky_entry_sync() {
    local want r
    want=$(warp_sticky_match)
    iptables -w -t mangle -S PREROUTING 2>/dev/null \
        | sed -n 's/^-A PREROUTING \(.*--ctrepldst .* -j Z2K_WARP\)$/\1/p' | warp_ct_mask \
        | while IFS= read -r r; do
            [ -n "$want" ] && [ "$r" = "$want -j Z2K_WARP" ] && continue
            # shellcheck disable=SC2086 # rule printed by iptables -S
            iptables -w -t mangle -D PREROUTING $r 2>/dev/null
        done
    [ -n "$want" ] || return 0
    # shellcheck disable=SC2086 # fixed generated match arguments
    iptables -w -t mangle -C PREROUTING $want -j Z2K_WARP 2>/dev/null \
        || iptables -w -t mangle -A PREROUTING $want -j Z2K_WARP 2>/dev/null
}

warp_sticky_entry_clear() {
    local r
    iptables -w -t mangle -S PREROUTING 2>/dev/null \
        | sed -n 's/^-A PREROUTING \(.*--ctrepldst .* -j Z2K_WARP\)$/\1/p' | warp_ct_mask \
        | while IFS= read -r r; do
            # shellcheck disable=SC2086 # rule printed by iptables -S
            iptables -w -t mangle -D PREROUTING $r 2>/dev/null
        done
}

# Destination matches (static and DNS-observed) all enter this chain. Device
# selection limits those matches. Without active lists, explicit selections
# use full-device mode instead. Count
# saved selections, not resolved IPs: an offline selected MAC is still selected.
warp_policy_rules() {
    local ifaces iface wdtt_enabled subnet
    [ "$(warp_flag)" = 1 ] || return 0
    warp_sticky_rules
    # Исключения — первыми после правил соединения и во всех режимах: «никогда через WARP» значит никогда,
    # и правило, которое в одном режиме действует, а в другом молча нет, человек
    # не отличит от поломки.
    printf '%s\n' "-m set --match-set $WARP_IPSET_EXCL dst -j RETURN"
    printf '%s\n' "-m set --match-set $WARP_IPSET_XDNS dst -j RETURN"
    if warp_all_traffic_mode; then
        # Entered only from LAN, WG-server clients and (opt-in) WDTT clients —
        # see warp_all_entries; never from WAN. Local destinations stay direct
        # for everyone first, WDTT clients included: they need the home LAN.
        for subnet in $WARP_LOCAL_DSTS; do
            printf '%s\n' "-d $subnet -j RETURN"
        done
        ifaces=$(warp_wdtt_ifaces) || return 1
        wdtt_enabled=$(warp_wdtt_flag)
        for iface in $ifaces; do
            if [ "$wdtt_enabled" = 1 ]; then
                printf '%s\n' "-i $iface -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
            fi
            printf '%s\n' "-i $iface -j RETURN"
        done
        printf '%s\n' "-j MARK --set-xmark $WARP_MARK/$WARP_MARK"
        return 0
    fi
    if warp_full_device_mode; then
        ifaces=$(warp_wdtt_ifaces) || return 1
        for iface in $ifaces; do printf '%s\n' "-i $iface -j RETURN"; done
        # Keep router/LAN, private networks and non-unicast destinations local.
        for subnet in $WARP_LOCAL_DSTS; do
            printf '%s\n' "-d $subnet -j RETURN"
        done
        printf '%s\n' "-m set --match-set $WARP_IPSET_SRC src -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
        return 0
    fi
    # Empty lists must also fence off any DNS cache awaiting observer reload.
    if ! awk 'NR>1 { found=1; exit } END { exit !found }' "$WARP_DOMAINS" 2>/dev/null \
        && ! ipset save "$WARP_IPSET" 2>/dev/null | grep -q '^add '; then
        return 0
    fi
    ifaces=$(warp_wdtt_ifaces) || return 1
    wdtt_enabled=$(warp_wdtt_flag)
    for iface in $ifaces; do
        if [ "$wdtt_enabled" = 1 ]; then
            printf '%s\n' "-i $iface -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
        fi
        printf '%s\n' "-i $iface -j RETURN"
    done
    # Native Keenetic WG/AWG clients enter on nwgN. Keep their private
    # source addresses independent of LAN selection; router-originated VPN
    # transport uses OUTPUT and never enters this destination-gated chain.
    # WDTT ownership rules above take precedence over this policy.
    # Источник раньше интерфейса — в том порядке, в котором правило печатает
    # iptables -S: иначе сверка в warp_policy_chain не сходилась никогда, и
    # цепочку пересобирали на каждой синхронизации (раз в минуту), с окном,
    # когда она пуста.
    for subnet in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10; do
        printf '%s\n' "-s $subnet -i nwg+ -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
    done
    if awk '{ sub(/^[ \t]+/, ""); if ($0!="" && $0!~/^#/) found=1 } END { exit !found }' "$WARP_DEVICES_FILE" 2>/dev/null; then
        printf '%s\n' "-m set --match-set $WARP_IPSET_SRC src -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
    else
        printf '%s\n' "-j MARK --set-xmark $WARP_MARK/$WARP_MARK"
    fi
}

warp_policy_chain() {
    local rules expected current rule
    # Правило со ссылкой на несуществующий набор iptables не примет, а NDM-хук
    # пересобирает цепочку и до загрузки списков (перезагрузка роутера).
    warp_excl_sets_ensure || { _wlog "cannot create WARP exclusion sets"; return 1; }
    rules=$(warp_policy_rules) || {
        iptables -w -t mangle -F Z2K_WARP 2>/dev/null
        _wlog "cannot determine WDTT ingress interfaces"
        return 1
    }
    expected=$(printf '%s\n' '-N Z2K_WARP'; [ -z "$rules" ] || printf '%s\n' "$rules" | sed 's/^/-A Z2K_WARP /' | warp_ct_unmask)
    current=$(iptables -w -t mangle -S Z2K_WARP 2>/dev/null) || iptables -w -t mangle -N Z2K_WARP 2>/dev/null || return 1
    [ "$current" = "$expected" ] && return 0
    # Empty chain means direct routing during a settings change, never a
    # temporary expansion to all clients. Preserve other Keenetic mark bits.
    iptables -w -t mangle -F Z2K_WARP 2>/dev/null || return 1
    [ -n "$rules" ] || return 0
    printf '%s\n' "$rules" | while IFS= read -r rule; do
        # shellcheck disable=SC2086 # generated fixed rule arguments only
        iptables -w -t mangle -A Z2K_WARP $rule 2>/dev/null || exit 1
    done
}

warp_policy_legacy_clear() {
    local ch set mk
    for ch in PREROUTING OUTPUT; do
        for set in "$WARP_IPSET dst" "$WARP_IPSET_SRC src"; do
            for mk in "--set-xmark $WARP_MARK/$WARP_MARK" "--set-mark $WARP_MARK"; do
                # shellcheck disable=SC2086
                while iptables -w -t mangle -C "$ch" -m set --match-set $set -j MARK $mk 2>/dev/null; do
                    # shellcheck disable=SC2086
                    iptables -w -t mangle -D "$ch" -m set --match-set $set -j MARK $mk 2>/dev/null || return 1
                done
            done
        done
    done
    while iptables -w -t mangle -C PREROUTING -i wdtt0 -j MARK --set-xmark "$WARP_MARK/$WARP_MARK" 2>/dev/null; do
        iptables -w -t mangle -D PREROUTING -i wdtt0 -j MARK --set-xmark "$WARP_MARK/$WARP_MARK" 2>/dev/null || return 1
    done
    while iptables -w -t mangle -C PREROUTING -m set --match-set "$WARP_IPSET_SRC" src -j Z2K_WARP 2>/dev/null; do
        iptables -w -t mangle -D PREROUTING -m set --match-set "$WARP_IPSET_SRC" src -j Z2K_WARP 2>/dev/null || return 1
    done
    # Входы режима «весь трафик» снимаются при КАЖДОЙ синхронизации: цепочка
    # режима списков без устройств кончается безусловным -j MARK, и забытый
    # вход с br+ завернул бы через неё весь интернет.
    warp_all_entries all | while IFS= read -r entry; do
        # shellcheck disable=SC2086 # fixed generated match arguments
        while iptables -w -t mangle -C PREROUTING $entry -j Z2K_WARP 2>/dev/null; do
            # shellcheck disable=SC2086
            iptables -w -t mangle -D PREROUTING $entry -j Z2K_WARP 2>/dev/null || exit 1
        done
    done || return 1
    warp_dns_client_sets | while read -r set client; do
        while iptables -w -t mangle -C PREROUTING -s "$client/32" -m set --match-set "$set" dst -j MARK --set-xmark "$WARP_MARK/$WARP_MARK" 2>/dev/null; do
            iptables -w -t mangle -D PREROUTING -s "$client/32" -m set --match-set "$set" dst -j MARK --set-xmark "$WARP_MARK/$WARP_MARK" 2>/dev/null || exit 1
        done
    done
}

# Shared by live list/device updates, the WDTT switch, selfheal and NDM.
# A separate short lock serializes chain replacement without restarting WARP.
warp_policy_sync() (
    local lock waited=0 owner
    lock="$(dirname "$WARP_DOMAINS")/policy.lock"
    mkdir -p "$(dirname "$lock")" || exit 1
    while ! mkdir "$lock" 2>/dev/null; do
        owner=$(cat "$lock/pid" 2>/dev/null)
        if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then
            rm -f "$lock/pid"; rmdir "$lock" 2>/dev/null
            continue
        fi
        [ "$waited" -lt 5 ] || exit 1
        sleep 1; waited=$((waited + 1))
    done
    printf '%s\n' "$$" > "$lock/pid"
    trap 'rm -f "$lock/pid"; rmdir "$lock" 2>/dev/null' EXIT
    trap 'exit 1' HUP INT TERM
    # Remove direct marks before any operation that can fail: otherwise a
    # first upgrade failure could leave a route around the new gate.
    warp_policy_legacy_clear || exit 1
    # Refresh source membership under the same lock as the scope rules.
    # On failure the old set must not keep a deselected client authorized.
    if ! warp_ipset_src_load; then
        iptables -w -t mangle -F Z2K_WARP 2>/dev/null
        _wlog "cannot apply WARP device selection"
        exit 1
    fi
    [ "$(warp_flag)" = 1 ] || exit 0
    warp_policy_chain || exit 1
    [ "$(warp_flag)" = 1 ] || exit 0
    if warp_full_device_mode; then
        iptables -w -t mangle -A PREROUTING -m set --match-set "$WARP_IPSET_SRC" src -j Z2K_WARP 2>/dev/null || exit 1
    fi
    if warp_all_traffic_mode; then
        warp_all_entries | while IFS= read -r entry; do
            # shellcheck disable=SC2086 # fixed generated match arguments
            iptables -w -t mangle -A PREROUTING $entry -j Z2K_WARP 2>/dev/null || exit 1
        done || exit 1
    fi
    iptables -w -t mangle -C PREROUTING -m set --match-set "$WARP_IPSET" dst -j Z2K_WARP 2>/dev/null \
        || iptables -w -t mangle -A PREROUTING -m set --match-set "$WARP_IPSET" dst -j Z2K_WARP 2>/dev/null || exit 1
    warp_sticky_entry_sync || exit 1
    warp_dns_client_sets | while read -r set client; do
        iptables -w -t mangle -C PREROUTING -s "$client/32" -m set --match-set "$set" dst -j Z2K_WARP 2>/dev/null \
            || iptables -w -t mangle -A PREROUTING -s "$client/32" -m set --match-set "$set" dst -j Z2K_WARP 2>/dev/null || exit 1
    done || exit 1
    warp_policy6_sync || _wlog "IPv6: маршрутизация не применена"
)

# ---- IPv6 -------------------------------------------------------------------------
# WARP даёт аккаунту один IPv6-адрес /128 (addr_v6 в device.json). Движок
# ставит его на туннель вместе с NAT66 и сам доказывает пробой, что ступень
# возит IPv6: в status.json адрес (addr6) лежит, только пока проба проходит.
# Маршрутизация та же, что у IPv4: метка в цепочке Z2K_WARP таблицы mangle
# ip6tables, ip -6 rule по метке в таблицу 989 с маршрутом в туннель.
#
# Без этого устройство в сети с IPv6 открывало сайты с адресом IPv6 по IPv6
# напрямую, мимо WARP, во всех режимах (замер 14.11 на Mac: устройство «весь
# трафик через WARP» и домен из списка — оба напрямую по IPv6).
#
# Устройства в IPv6 отбираются по MAC: временные IPv6-адреса меняются. Туннель
# не возит IPv6 (ступень, транспорт) — IPv6 устройств идёт напрямую, как раньше.
ipt6() { "$WARP_IP6TABLES" -w "$@"; }
warp_ip6_ok() { "$WARP_IP6TABLES" -w -t mangle -S PREROUTING >/dev/null 2>&1; }
warp_v6_ready() { warp_ip6_ok && [ -n "$(_json_str "$WARP_STATUS" addr6)" ]; }

# IPv6-адрес на туннеле — из статуса движка, а не из device.json: у ключей
# WireGuard и MASQUE адреса разные, и движок ставит адрес текущего ключа.
# В нижнем регистре — так его печатает ip6tables -S.
warp_tunnel_addr6() {
    local addr; addr=$(_json_str "$WARP_STATUS" addr6)
    case "$addr" in ''|*[!0-9a-fA-F:]*) return 0 ;; *:*) printf '%s\n' "$addr" | tr 'A-F' 'a-f' ;; esac
}

warp_source6_ensure() {
    ipset create "$WARP_IPSET_SRC6" hash:mac -exist 2>/dev/null && return 0
    [ "${Z2K_PLATFORM:-}" = openwrt ] || return 1
    ipset create "$WARP_IPSET_SRC6" hash:ip family inet6 -exist 2>/dev/null
}

warp_source6_load() {
    if [ "${Z2K_PLATFORM:-}" = openwrt ] && ipset list "$WARP_IPSET_SRC6" | grep -q '^Type: hash:ip$'; then
        ow_warp_devices6 | _warp_set_load "$WARP_IPSET_SRC6" hash:ip family inet6
    else
        warp_devices_macs | _warp_set_load "$WARP_IPSET_SRC6" hash:mac
    fi
}

warp_sets6_ensure() {
    ipset create "$WARP_IPSET6" hash:net family inet6 -exist 2>/dev/null \
        && warp_source6_ensure \
        && ipset create "$WARP_IPSET_EXCL6" hash:net family inet6 -exist 2>/dev/null \
        && ipset create "$WARP_IPSET_XDNS6" hash:ip family inet6 timeout 3600 maxelem 8192 -exist 2>/dev/null \
        && ipset create "$WARP_IPSET_LAN6" hash:net family inet6 -exist 2>/dev/null
}

# Набор целиком из stdin (по строке на запись): временный набор и swap, как у
# IPv4 — неразобранная строка не оставляет живой набор пустым.
_warp_set_load() {
    local set="$1" tmp="${1}_new"
    shift
    ipset create "$set" "$@" -exist 2>/dev/null || return 1
    ipset destroy "$tmp" 2>/dev/null
    ipset create "$tmp" "$@" 2>/dev/null || return 1
    if awk -v set="$tmp" 'NF { print "add " set " " $1 " -exist" }' | ipset restore -exist 2>/dev/null \
        && ipset swap "$tmp" "$set" 2>/dev/null; then
        ipset destroy "$tmp" 2>/dev/null
        return 0
    fi
    ipset destroy "$tmp" 2>/dev/null
    return 1
}

warp_ipset6_load() {
    [ -r "$WARP_FILTER" ] || return 1
    warp_active_lists | while IFS= read -r _wl; do cat "$_wl" 2>/dev/null; done \
        | awk -v mode=ipset6 -f "$WARP_FILTER" | _warp_set_load "$WARP_IPSET6" hash:net family inet6
}

warp_excl6_load() {
    [ -r "$WARP_FILTER" ] || return 1
    { [ ! -f "$WARP_EXCLUDE_FILE" ] || awk -v mode=ipset6 -f "$WARP_FILTER" "$WARP_EXCLUDE_FILE"; } \
        | _warp_set_load "$WARP_IPSET_EXCL6" hash:net family inet6
}

# MAC выбранных устройств: строка MAC — как есть, строка IPv4 — MAC по таблице
# соседей или активной записи Keenetic. Офлайн-устройство без MAC пропускается
# до следующей синхронизации (selfheal).
warp_devices_macs() {
    [ -s "$WARP_DEVICES_FILE" ] || return 0
    local pairs ndmc_bin="${WARP_NDMC:-ndmc}"
    pairs=$(ip -4 neigh show 2>/dev/null | awk '$0 ~ /lladdr/ {for (i=1;i<=NF;i++) if ($i=="lladdr") printf "%s %s;", $1, tolower($(i+1))}')
    [ -x /bin/ndmc ] && [ -z "${WARP_NDMC:-}" ] && ndmc_bin=/bin/ndmc
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
        pairs="$pairs$(ow_warp_neighbors | awk -F '\037' '$5 {printf "%s %s;", $2, $1}')"
    elif command -v "$ndmc_bin" >/dev/null 2>&1; then
        pairs="$pairs$(LD_LIBRARY_PATH='' "$ndmc_bin" -c "show ip hotspot" 2>/dev/null | awk '
        function flush() { if (active && mac != "" && ip != "") printf "%s %s;", ip, tolower(mac) }
        {
            sub(/^[ \t]+/, ""); k=$1; sub(/^[^:]*:[ \t]*/, ""); v=$0
            if (k == "mac:") { flush(); mac=v; ip=""; active=0 }
            else if (k == "ip:") ip=v
            else if (k == "active:") active=(v == "yes")
        }
        END { flush() }')"
    fi
    awk -v pairs="$pairs" '
    BEGIN { n = split(pairs, l, ";"); for (i = 1; i <= n; i++) { split(l[i], f, " "); if (f[1] != "") mac[f[1]] = f[2] } }
    {
        sub(/\r$/, ""); gsub(/^[ \t]+|[ \t]+$/, "")
        if ($0 == "" || $0 ~ /^#/) next
        s = tolower($0); gsub(/-/, ":", s)
        if (s ~ /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/) { print s; next }
        if (($0 in mac) && mac[$0] ~ /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/) print mac[$0]
    }' "$WARP_DEVICES_FILE" | LC_ALL=C sort -u
}

# Свои сети роутера в IPv6 — префиксы адресов всех интерфейсов, кроме выходов в
# интернет (у них маршрут по умолчанию), туннеля и lo. Их адресаты идут
# напрямую в любом режиме, как частные сети в IPv4. Префикс выдаёт провайдер,
# он меняется — поэтому набор, а не правило с адресом.
warp_lan6_prefixes() {
    local wan
    wan=$(ip -6 route show table all 2>/dev/null \
        | awk '$1 == "default" { for (i = 2; i < NF; i++) if ($i == "dev") print $(i+1) }' | LC_ALL=C sort -u | tr '\n' ' ')
    ip -6 addr show 2>/dev/null | awk -v wan=" $wan " '
        /^[0-9]+: / { dev = $2; sub(/:$/, "", dev); sub(/@.*/, "", dev); next }
        $1 == "inet6" && / scope global/ {
            if (dev == "lo" || dev ~ /^z2ktun[0-9]+$/ || index(wan, " " dev " ")) next
            print $2
        }'
}

# Правила цепочки Z2K_WARP в IPv6 — те же режимы, что у IPv4
# (warp_policy_rules), со своими наборами.
warp_policy6_rules() {
    local ifaces iface wdtt_enabled m
    m=$(warp_sticky6_match)
    if [ -n "$m" ]; then
        printf '%s\n' "$m -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
        printf '%s\n' "-m conntrack --ctstate RELATED,ESTABLISHED -j RETURN"
    fi
    printf '%s\n' "-m set --match-set $WARP_IPSET_EXCL6 dst -j RETURN"
    printf '%s\n' "-m set --match-set $WARP_IPSET_XDNS6 dst -j RETURN"
    # Не интернет (link-local, ULA, multicast, loopback) и свои сети — напрямую.
    printf '%s\n' "! -d 2000::/3 -j RETURN"
    printf '%s\n' "-m set --match-set $WARP_IPSET_LAN6 dst -j RETURN"
    if warp_all_traffic_mode; then
        ifaces=$(warp_wdtt_ifaces) || return 1
        wdtt_enabled=$(warp_wdtt_flag)
        for iface in $ifaces; do
            [ "$wdtt_enabled" = 1 ] && printf '%s\n' "-i $iface -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
            printf '%s\n' "-i $iface -j RETURN"
        done
        printf '%s\n' "-j MARK --set-xmark $WARP_MARK/$WARP_MARK"
        return 0
    fi
    if warp_full_device_mode; then
        ifaces=$(warp_wdtt_ifaces) || return 1
        for iface in $ifaces; do printf '%s\n' "-i $iface -j RETURN"; done
        printf '%s\n' "-m set --match-set $WARP_IPSET_SRC6 src -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
        return 0
    fi
    if ! awk 'NR>1 { found=1; exit } END { exit !found }' "$WARP_DOMAINS" 2>/dev/null \
        && ! ipset save "$WARP_IPSET6" 2>/dev/null | grep -q '^add '; then
        return 0
    fi
    ifaces=$(warp_wdtt_ifaces) || return 1
    wdtt_enabled=$(warp_wdtt_flag)
    for iface in $ifaces; do
        [ "$wdtt_enabled" = 1 ] && printf '%s\n' "-i $iface -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
        printf '%s\n' "-i $iface -j RETURN"
    done
    # Клиенты WG-сервера Keenetic с частными (ULA) адресами — как в IPv4.
    printf '%s\n' "-s fc00::/7 -i nwg+ -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
    if _warp_has_entries "$WARP_DEVICES_FILE"; then
        printf '%s\n' "-m set --match-set $WARP_IPSET_SRC6 src -j MARK --set-xmark $WARP_MARK/$WARP_MARK"
    else
        printf '%s\n' "-j MARK --set-xmark $WARP_MARK/$WARP_MARK"
    fi
}

warp_sticky6_match() {
    local iface addr
    iface=$(warp_iface); addr=$(warp_tunnel_addr6)
    [ -n "$iface" ] && [ -n "$addr" ] || return 0
    printf '%s\n' "! -i $iface -m conntrack --ctstate RELATED,ESTABLISHED --ctrepldst $addr/128"
}

# Входы в цепочку из PREROUTING. Запись — в порядке, в котором их печатает
# ip6tables -S (источник раньше интерфейса): по ней отличаем свои входы.
warp_policy6_entries() {
    local m iface ifaces
    m=$(warp_sticky6_match)
    [ -z "$m" ] || printf '%s\n' "$m"
    if warp_all_traffic_mode; then
        if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
            iface=$(ow_warp_lan) || return 1
            printf '%s\n' "-i $iface"
        else
            printf '%s\n' "-i br+" "-s fc00::/7 -i nwg+"
        fi
        if [ "$(warp_wdtt_flag)" = 1 ]; then
            ifaces=$(warp_wdtt_ifaces 2>/dev/null) || ifaces="wdtt0 wdttraw0"
            for iface in $ifaces; do printf '%s\n' "-i $iface"; done
        fi
    elif warp_full_device_mode; then
        printf '%s\n' "-m set --match-set $WARP_IPSET_SRC6 src"
    fi
    printf '%s\n' "-m set --match-set $WARP_IPSET6 dst"
}

warp_policy6_chain() {
    local rules expected current rule
    rules=$(warp_policy6_rules) || { ipt6 -t mangle -F Z2K_WARP 2>/dev/null; return 1; }
    expected=$(printf '%s\n' '-N Z2K_WARP'; [ -z "$rules" ] || printf '%s\n' "$rules" | sed 's/^/-A Z2K_WARP /' | warp_ct_unmask)
    current=$(ipt6 -t mangle -S Z2K_WARP 2>/dev/null) || ipt6 -t mangle -N Z2K_WARP 2>/dev/null || return 1
    [ "$current" = "$expected" ] && return 0
    ipt6 -t mangle -F Z2K_WARP 2>/dev/null || return 1
    [ -n "$rules" ] || return 0
    printf '%s\n' "$rules" | while IFS= read -r rule; do
        # shellcheck disable=SC2086 # generated fixed rule arguments only
        ipt6 -t mangle -A Z2K_WARP $rule 2>/dev/null || exit 1
    done
}

# Наши входы в PREROUTING, кроме правил устройств, которые ставит warpd
# (--match-set z2kd6_…): ими он управляет сам.
_warp_entries6_current() {
    ipt6 -t mangle -S PREROUTING 2>/dev/null \
        | sed -n 's/^-A PREROUTING \(.*\) -j Z2K_WARP$/\1/p' | grep -v -- '--match-set z2kd6_'
}

warp_policy6_entries_sync() {
    local want r
    want=$(warp_policy6_entries | warp_ct_unmask)
    _warp_entries6_current | while IFS= read -r r; do
        [ -n "$r" ] || continue
        printf '%s\n' "$want" | grep -qxF -- "$r" && continue
        r=$(printf '%s\n' "$r" | warp_ct_mask)
        # shellcheck disable=SC2086 # rule printed by ip6tables -S
        ipt6 -t mangle -D PREROUTING $r -j Z2K_WARP 2>/dev/null
    done
    warp_policy6_entries | while IFS= read -r r; do
        # shellcheck disable=SC2086 # fixed generated match arguments
        ipt6 -t mangle -C PREROUTING $r -j Z2K_WARP 2>/dev/null \
            || ipt6 -t mangle -A PREROUTING $r -j Z2K_WARP 2>/dev/null || exit 1
    done
}

warp_route6_up() {
    ip -6 route replace default dev "$1" table "$WARP_TABLE" 2>/dev/null || return 1
    ip -6 rule show 2>/dev/null | grep -q "fwmark $WARP_MARK" \
        || ip -6 rule add pref "$WARP_RULE_PREF" fwmark "$WARP_MARK/$WARP_MARK" table "$WARP_TABLE" 2>/dev/null
}

warp_route6_down() {
    if [ "${Z2K_PLATFORM:-}" = openwrt ] && [ ! -f /var/run/z2k-warp.routing ]; then return 0; fi
    local i=0 verify="${1:-}" failed=0
    while [ "$i" -lt 8 ] && ip -6 rule del fwmark "$WARP_MARK/$WARP_MARK" table "$WARP_TABLE" 2>/dev/null; do i=$((i + 1)); done
    if ! ip -6 route flush table "$WARP_TABLE" 2>/dev/null && [ "$verify" = verify ]; then
        [ -z "$(ip -6 route show table "$WARP_TABLE" 2>/dev/null)" ] || failed=1
    fi
    if [ "$verify" = verify ] && ip -6 rule show 2>/dev/null \
        | grep -Eq "fwmark $WARP_MARK(/$WARP_MARK)? (.* )?lookup $WARP_TABLE( |$)"; then
        failed=1
    fi
    return "$failed"
}

# IPv6 напрямую: метки сняты, маршрут снят. Цепочка остаётся пустой: в неё
# прыгают правила устройств, которые ставит warpd, и пустая цепочка — это
# «никуда не уводить», а не ошибка вставки.
warp_policy6_down() {
    local failed=0 r
    warp_route6_down "${1:-}" || failed=1
    if ! warp_ip6_ok; then
        # IPv6 filter can exist without a mangle table. Only an existing
        # WARP mangle chain makes an unavailable PREROUTING a cleanup error.
        ipt6 -t mangle -S Z2K_WARP >/dev/null 2>&1 && failed=1
        return "$failed"
    fi
    if ! ipt6 -t mangle -F Z2K_WARP 2>/dev/null && ipt6 -t mangle -S Z2K_WARP >/dev/null 2>&1; then
        failed=1
    fi
    _warp_entries6_current | while IFS= read -r r; do
        [ -n "$r" ] || continue
        r=$(printf '%s\n' "$r" | warp_ct_mask)
        # shellcheck disable=SC2086 # rule printed by ip6tables -S
        ipt6 -t mangle -D PREROUTING $r -j Z2K_WARP 2>/dev/null || exit 1
    done || failed=1
    return "$failed"
}

# Правила устройств от warpd — только при выключении: без них цепочка не
# нужна, и наборы z2kd6_ можно уничтожить.
warp_policy6_clear() {
    local r rules failed=0
    warp_policy6_down verify || failed=1
    warp_ip6_ok || return "$failed"
    rules=$(ipt6 -t mangle -S PREROUTING 2>/dev/null) || return 1
    printf '%s\n' "$rules" | sed -n 's/^-A PREROUTING \(.* -j Z2K_WARP\)$/\1/p' \
        | while IFS= read -r r; do
            r=$(printf '%s\n' "$r" | warp_ct_mask)
            # shellcheck disable=SC2086 # rule printed by ip6tables -S
            ipt6 -t mangle -D PREROUTING $r 2>/dev/null || exit 1
        done || failed=1
    if ! ipt6 -t mangle -X Z2K_WARP 2>/dev/null && ipt6 -t mangle -S Z2K_WARP >/dev/null 2>&1; then
        failed=1
    fi
    return "$failed"
}

warp_policy6_sync() {
    local iface
    warp_ip6_ok || return 0
    warp_sets6_ensure || { warp_policy6_down; _wlog "IPv6: наборы не созданы"; return 1; }
    ipt6 -t mangle -S Z2K_WARP >/dev/null 2>&1 || ipt6 -t mangle -N Z2K_WARP 2>/dev/null
    iface=$(warp_iface)
    if [ -z "$iface" ] || ! warp_v6_ready || [ "$(warp_flag)" != 1 ]; then
        warp_policy6_down
        return 0
    fi
    if ! warp_source6_load; then
        warp_policy6_down
        _wlog "IPv6: выбор устройств не применён"
        return 1
    fi
    warp_lan6_prefixes | _warp_set_load "$WARP_IPSET_LAN6" hash:net family inet6 \
        || { warp_policy6_down; _wlog "IPv6: свои сети не определены"; return 1; }
    warp_policy6_chain || { warp_policy6_down; return 1; }
    warp_policy6_entries_sync || return 1
    warp_route6_up "$iface"
}

warp_dns_client_sets6() {
    ipset list -n 2>/dev/null | awk '/^z2kd6_[0-9.]+$/'
}

# A patch can replace the NDM hook without causing a firewall rebuild. The
# daemon's own rule repair only runs on start, so selfheal must apply the newly
# delivered hook when FORWARD lost either direction during an earlier rebuild.
warp_forward_ensure() {
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then ow_warp_forward up; return $?; fi
    local iface; iface=$(warp_iface)
    [ -n "$iface" ] && [ -f "$WARP_NDM_HOOK" ] || return 0
    iptables -w -t filter -C FORWARD -o "$iface" -m mark --mark "$WARP_MARK/$WARP_MARK" -j ACCEPT 2>/dev/null \
        && iptables -w -t filter -C FORWARD -i "$iface" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null \
        && return 0
    Z2K_WARP_PARENT_LOCK="${WARP_OP_LOCK_OWNER:-}" type=iptables table=filter sh "$WARP_NDM_HOOK" >/dev/null 2>&1
}

warp_pbr_down() {
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
        ow_warp_forward down || return 1
        [ -f /var/run/z2k-warp.routing ] || return 0
    fi
    local set client failed=0
    # Empty the gate first, including observer rules that race teardown.
    iptables -w -t mangle -F Z2K_WARP 2>/dev/null \
        || { ! iptables -w -t mangle -S Z2K_WARP >/dev/null 2>&1 || failed=1; }
    warp_policy_legacy_clear || failed=1
    warp_sticky_entry_clear || failed=1
    while iptables -w -t mangle -C PREROUTING -m set --match-set "$WARP_IPSET" dst -j Z2K_WARP 2>/dev/null; do
        iptables -w -t mangle -D PREROUTING -m set --match-set "$WARP_IPSET" dst -j Z2K_WARP 2>/dev/null || { failed=1; break; }
    done
    warp_dns_client_sets | while read -r set client; do
        while iptables -w -t mangle -C PREROUTING -s "$client/32" -m set --match-set "$set" dst -j Z2K_WARP 2>/dev/null; do
            iptables -w -t mangle -D PREROUTING -s "$client/32" -m set --match-set "$set" dst -j Z2K_WARP 2>/dev/null || exit 1
        done
    done || failed=1
    if ! ip rule del fwmark "$WARP_MARK/$WARP_MARK" table "$WARP_TABLE" 2>/dev/null; then
        ip rule del fwmark "$WARP_MARK" table "$WARP_TABLE" 2>/dev/null \
            || { if ip rule show 2>/dev/null | grep -q "fwmark $WARP_MARK.*lookup $WARP_TABLE"; then failed=1; fi; }
    else
        ip rule del fwmark "$WARP_MARK" table "$WARP_TABLE" 2>/dev/null || :
    fi
    ip route flush table "$WARP_TABLE" 2>/dev/null \
        || { [ -z "$(ip route show table "$WARP_TABLE" 2>/dev/null)" ] || failed=1; }
    warp_policy6_down || failed=1
    return "$failed"
}

# ---- установка / удаление -------------------------------------------------------
warp_arch() {
    local a
    # ПОКРЫТИЕ ТО ЖЕ, ЧТО У ОСТАЛЬНОГО ПРОЕКТА (06.09.2026).
    #
    # Раньше здесь опознавались пять арок из девяти, под которые собирается
    # клиент туннеля, и на остальных функция возвращала пустоту. Установка
    # отвечала `unsupported architecture` — строкой, из которой человек не
    # может понять, что дело не в его роутере, а в том, что сборки под него
    # просто нет. Разница была случайной: движок на Go и кросс-компилируется
    # всюду, где и всё остальное.
    a=$(grep -hoE 'mipselsf|mipsel|mips64el|mips64le|mips64|mips|aarch64|armv7|armv5|x86_64|i[36]86|ppc64|powerpc64|riscv64' \
            /opt/etc/opkg.conf /opt/etc/opkg/*.conf 2>/dev/null | head -1)
    [ -n "$a" ] || a=$(uname -m)
    case "$a" in
        aarch64|arm64)          printf 'arm64' ;;
        mips64el|mips64le)      printf 'mips64el' ;;
        mipselsf|mipsel)        printf 'mipsel' ;;
        mips)                   grep -qiE 'system type.*MediaTek' /proc/cpuinfo 2>/dev/null && printf 'mipsel' || printf 'mips' ;;
        armv7*)                 printf 'arm' ;;
        x86_64)                 printf 'amd64' ;;
        i[3456]86|x86)          printf 'x86' ;;
        ppc64|powerpc64)        printf 'ppc64' ;;
        riscv64)                printf 'riscv64' ;;
        *)                      printf '' ;;
    esac
}

# Ожидаемый sha256 бинаря из UPDATES.json (files_sha256) — тот же гейт, что у
# всех деливераблов; нет записи — качаем без сверки, но проверяем ELF и запуск.
warp_expected_sha() {
    local upd="$ZAPRET2_DIR/UPDATES.json"
    [ -f "$upd" ] || return 0
    sed -n "s/.*\"z2k-warpd\/builds\/z2k-warpd-linux-$1\"[[:space:]]*:[[:space:]]*\"\([0-9a-f]*\)\".*/\1/p" "$upd" | head -1
}

warp_fetch_engine() {
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
        ow_warp_prepare
        return $?
    fi
    local arch; arch=$(warp_arch)
    [ -n "$arch" ] || { _wlog "unsupported architecture"; return 1; }
    # WARP_FETCH_STUB — тесты: вместо скачивания копируется готовый файл.
    local tmp="$WARP_BIN.new.$$" want have
    rm -f "$tmp"
    if [ -n "$WARP_FETCH_STUB" ]; then
        cp "$WARP_FETCH_STUB" "$tmp"
    else
        want=$(warp_expected_sha "$arch")
        if [ -x "$WARP_BIN" ] && [ -n "$want" ] && command -v z2k_sha256_file >/dev/null 2>&1; then
            have=$(z2k_sha256_file "$WARP_BIN" 2>/dev/null)
            [ "$have" = "$want" ] && { _wlog "движок уже актуален ($arch)"; return 0; }
        fi
        local url="${GITHUB_RAW:-https://raw.githubusercontent.com/necronicle/z2k/z2k-enhanced}/z2k-warpd/builds/z2k-warpd-linux-$arch"
        # Прогресс — в stderr: это лог job'а в панели. Скачивание ~7 МБ на плохой
        # связи идёт минуты, и молчание выглядело как зависшая установка.
        _wlog "скачиваю движок ($arch, ~7 МБ) — на медленной связи до 3 минут..."
        if command -v z2k_fetch >/dev/null 2>&1; then
            z2k_fetch "$url" "$tmp" 2>/dev/null || curl -sSL --max-time 180 "$url" -o "$tmp"
        else
            curl -sSL --max-time 180 "$url" -o "$tmp"
        fi
        rm -f "$tmp.etag" 2>/dev/null
        [ -s "$tmp" ] && _wlog "скачано: $(wc -c < "$tmp" | tr -d ' ') байт, проверяю..."
        if [ -n "$want" ] && command -v z2k_sha256_file >/dev/null 2>&1; then
            have=$(z2k_sha256_file "$tmp" 2>/dev/null)
            [ "$have" = "$want" ] || { _wlog "sha256 mismatch for engine ($arch)"; rm -f "$tmp"; return 1; }
        fi
    fi
    [ -s "$tmp" ] || { _wlog "engine download failed"; rm -f "$tmp"; return 1; }
    if [ -z "$WARP_FETCH_STUB" ]; then
        head -c 4 "$tmp" 2>/dev/null | grep -q ELF || { _wlog "engine is not an ELF"; rm -f "$tmp"; return 1; }
    fi
    chmod 755 "$tmp"
    "$tmp" version >/dev/null 2>&1 || { _wlog "engine does not run on this architecture"; rm -f "$tmp"; return 1; }
    mkdir -p "$(dirname "$WARP_BIN")" 2>/dev/null
    mv -f "$tmp" "$WARP_BIN" || { rm -f "$tmp"; return 1; }
    _wlog "движок установлен: $WARP_BIN"
    return 0
}

# Регистрация устройства у Cloudflare: напрямую, если доступно, затем через
# VPS-релей. Есть device.json — движок его
# проверяет, новое устройство не заводится.
#
# Вынесено из warp_install ОТДЕЛЬНОЙ функцией, потому что регистрация нужна не
# только под кнопкой «Установить». Без device.json движок падает на старте, а
# selfheal умел только перезапускать процесс — и перезапускал труп каждые 25 с
# бесконечно (поле 2026-08-28: карусель шла сутки, в логе сорок «fatal:
# device.json ... no such file» подряд).
warp_register() {
    local out
    if [ -s "$WARP_DEVICE" ]; then
        _wlog "ключ устройства уже есть — проверяю у Cloudflare (новое устройство не создаётся)..."
    else
        _wlog "регистрирую устройство у Cloudflare (до минуты)..."
    fi
    if out=$("$WARP_BIN" register --device "$WARP_DEVICE" 2>&1); then
        _wlog "$out"; return 0
    fi
    _wlog "напрямую не вышло ($out) — пробую через релей..."
    if [ -n "$WARP_VPS_PROXY" ] && out=$("$WARP_BIN" register --device "$WARP_DEVICE" --proxy "$WARP_VPS_PROXY" 2>&1); then
        _wlog "через релей: $out"; return 0
    fi
    _wlog "${out:-register_blocked}"
    return 1
}

# Пора ли пробовать регистрацию снова. Метка ставится ДО попытки: исход не
# важен, важно не ходить к заблокированному API чаще, чем раз в WARP_REG_RETRY.
warp_register_due() {
    local now last
    now=$(date +%s 2>/dev/null) || return 1
    last=$(cat "$WARP_REG_STAMP" 2>/dev/null)
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    [ "$((now - last))" -ge "$WARP_REG_RETRY" ]
}

warp_install() {
    warp_lists_migrate
    warp_fetch_engine || return 1
    # Ничего не запускается: только движок на диск и ключ устройства.
    warp_register
}

# ---- состояние ротации ---------------------------------------------------------
# Пути нужны только для одноразовой уборки ниже: подбор плеча удалён.
WARP_STATE="${WARP_STATE:-$ZAPRET2_DIR/extra_strats/cache/autocircular/state.tsv}"
WARP_STATE_FALLBACK="${WARP_STATE_FALLBACK:-/tmp/z2k-autocircular-state.tsv}"
WARP_TUNE_KEY="${WARP_TUNE_KEY:-rkn_tcp}"
WARP_TUNE_HOST="${WARP_TUNE_HOST:-cloudflareclient.com|4}"

# warp_unpin_legacy — снять закрепление, оставленное УДАЛЁННЫМ подборщиком плеча.
#
# ПОДБОР ПЛЕЧА УДАЛЁН. Он крутил плечо десинка ротации ради туннеля WARP:
# закреплял rkn_tcp/cloudflareclient.com|4 на очередном номере в режиме
# «manual», перезапускал движок и смотрел, встанет ли MASQUE. Побочных эффектов
# у этого оказалось больше, чем пользы: запись в «manual» ротатор не трогает
# никогда, поэтому брошенный на полпути подбор оставлял хост навсегда на
# случайном плече (замер на роутере владельца 2026-08-27: одиннадцатое), а сам
# перебор рвал лестницу транспортов движку.
#
# Уборка одноразовая и по уликам: снимаем ТОЛЬКО нашу запись и ТОЛЬКО если она
# «manual». Чужие ручные закрепления и любые «auto» не трогаем.
warp_unpin_legacy() {
    local f tmp
    for f in "$WARP_STATE" "$WARP_STATE_FALLBACK"; do
        [ -n "$f" ] && [ -f "$f" ] || continue
        awk -F'\t' -v k="$WARP_TUNE_KEY" -v h="$WARP_TUNE_HOST" \
            '($1 == k && $2 == h && $5 == "manual") { next } { print }' \
            "$f" > "$f.z2k-unpin.$$" 2>/dev/null || { rm -f "$f.z2k-unpin.$$"; continue; }
        if cmp -s "$f" "$f.z2k-unpin.$$"; then
            rm -f "$f.z2k-unpin.$$"
        else
            chmod 644 "$f.z2k-unpin.$$" 2>/dev/null
            mv -f "$f.z2k-unpin.$$" "$f" 2>/dev/null || rm -f "$f.z2k-unpin.$$"
            _wlog "снято закрепление плеча, оставленное удалённым подборщиком ($h)"
        fi
    done
    return 0
}

# ---- Действия с туннелем ------------------------------------------------------
# Ручной запрос занимает op.lock, сохраняет настройку и только потом
# публикует номер принятой операции. Фон запоминает этот номер и сверяет
# его под тем же замком после сетевых запросов и ожидания reload-lock.
WARP_OP_DIR="${WARP_OP_DIR:-$(dirname "$WARP_STATUS")}"
WARP_OP_FILE="$WARP_OP_DIR/op"
WARP_OP_REQUEST="$WARP_OP_DIR/op.request"
WARP_OP_LOCK="$WARP_OP_DIR/op.lock"
WARP_OP_LOCK_WAIT="${WARP_OP_LOCK_WAIT:-5}"
WARP_DISABLE_PENDING="$WARP_OP_DIR/disable-pending"

warp_op_snapshot() { cat "$WARP_OP_FILE" 2>/dev/null || :; }
warp_op_requested() { [ "$(cat "$WARP_OP_REQUEST" 2>/dev/null)" = "$WARP_OP_ID" ]; }

warp_op_process_id() {
    local pid="$1" stat
    if [ -r "/proc/$pid/stat" ] && read -r stat < "/proc/$pid/stat"; then
        # Поле 22 — время старта. Имя процесса в скобках может содержать пробелы.
        set -- ${stat##*) }
        printf '%s.%s\n' "$pid" "${20}"
    else
        printf '%s\n' "$pid"
    fi
}

warp_op_write() {
    printf '%s\n' "$WARP_OP_ID" > "$1.$$" && mv -f "$1.$$" "$1"
}

warp_op_active() {
    local id pid
    id=$(warp_op_snapshot)
    pid=${id%%.*}
    [ -n "$pid" ] && [ "$pid" != "$$" ] && [ -f "$WARP_OP_DIR/active.$id" ] \
        && kill -0 "$pid" 2>/dev/null && [ "$(warp_op_process_id "$pid")" = "$id" ]
}

warp_op_lock() {
    local waited=0 owner holder mode="$1" me="${2:-$$}"
    mkdir -p "$WARP_OP_DIR" || return 1
    while ! mkdir "$WARP_OP_LOCK" 2>/dev/null; do
        for owner in "$WARP_OP_LOCK"/[0-9]*; do
            [ -d "$owner" ] || continue
            kill -0 "${owner##*/}" 2>/dev/null || rmdir "$owner" 2>/dev/null
        done
        if [ -f "$WARP_OP_LOCK/pid" ]; then
            # Замок, оставленный старой версией после обновления скрипта.
            holder=$(cat "$WARP_OP_LOCK/pid" 2>/dev/null)
            if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
                rm -f "$WARP_OP_LOCK/pid"
            elif [ "$waited" -ge "$WARP_OP_LOCK_WAIT" ] && [ "$mode" = manual ] && warp_op_requested; then
                _wlog "предыдущее действие с WARP не отвечает (pid $holder) — прерываю"
                [ -z "$holder" ] || kill "$holder" 2>/dev/null
                rm -f "$WARP_OP_LOCK/pid"
            fi
            rmdir "$WARP_OP_LOCK" 2>/dev/null && continue
        fi
        [ "$waited" -lt "$WARP_OP_LOCK_WAIT" ] || return 1
        sleep 1; waited=$((waited + 1))
        rmdir "$WARP_OP_LOCK" 2>/dev/null || :
    done
    WARP_OP_LOCK_OWNER="$WARP_OP_LOCK/$me"
    mkdir "$WARP_OP_LOCK_OWNER" || return 1
    # Если уборщик вклинился между двумя mkdir, пропускаем только владельца
    # единственного каталога PID. Снимать каталог другого процесса нельзя.
    set -- "$WARP_OP_LOCK"/[0-9]*
    if [ "$#" != 1 ] || [ "$1" != "$WARP_OP_LOCK_OWNER" ]; then
        rmdir "$WARP_OP_LOCK_OWNER" 2>/dev/null
        return 1
    fi
}

warp_op_unlock() {
    rmdir "$WARP_OP_LOCK_OWNER" "$WARP_OP_LOCK" 2>/dev/null
}

warp_op_superseded() {
    _wlog "прервано: запущено другое действие с WARP"
    return 3
}

warp_manual_lock() {
    WARP_OP_ID=$(warp_op_process_id "$$")
    mkdir -p "$WARP_OP_DIR" && warp_op_write "$WARP_OP_REQUEST" || return 1
    if ! warp_op_lock manual; then
        warp_op_requested || { warp_op_superseded; return 3; }
        _wlog "другое действие с WARP ещё выполняется"
        return 1
    fi
    if ! warp_op_requested; then
        warp_op_unlock
        warp_op_superseded
        return 3
    fi
}

warp_action_current() {
    [ "$(warp_op_snapshot)" = "$2" ] && [ "$(warp_flag)" = 1 ] || return 1
    case "$1" in
        automatic|selfheal) ! warp_op_active ;;
        *) return 0 ;;
    esac
}

warp_enable_failed() {
    if [ "$1" = automatic ]; then
        logger -t z2k-warp "Automatic restore failed: $2" 2>/dev/null || :
    else
        _wlog "$2"
        [ "$1" != enable ] || warp_set_flag 0
    fi
    warp_op_unlock
    return 1
}

warp_enable() {
    if [ "${1:-}" = "--if-idle" ] || [ "${Z2K_WARP_IF_IDLE:-0}" = 1 ]; then
        [ "$(warp_flag)" = 1 ] && ! warp_op_active || return 0
        warp_op_lock managed || return 1
        if [ "$(warp_flag)" != 1 ] || warp_op_active; then
            warp_op_unlock
            return 0
        fi
        warp_enable_current automatic "$(warp_op_snapshot)"
        return $?
    fi
    warp_manual_lock || return $?
    if [ "${Z2K_PLATFORM:-}" = openwrt ] && ! ow_warp_claim; then
        warp_op_unlock
        return 1
    fi
    if ! warp_set_flag 1 || ! warp_mark_active; then
        warp_op_unlock
        return 1
    fi
    rm -f "$WARP_DISABLE_PENDING"
    warp_manual_enable_current enable
}

warp_mark_active() {
    touch "$WARP_OP_DIR/active.$WARP_OP_ID" || return 1
    warp_op_write "$WARP_OP_FILE" || { rm -f "$WARP_OP_DIR/active.$WARP_OP_ID"; return 1; }
}

warp_manual_enable_current() {
    local rc=0
    warp_enable_current "$1" "$WARP_OP_ID" || rc=$?
    rm -f "$WARP_OP_DIR/active.$WARP_OP_ID"
    return "$rc"
}

warp_enable_lock() {
    if ! warp_op_lock managed; then
        warp_action_current "$@" || { warp_op_superseded; return 3; }
        return 1
    fi
    warp_action_current "$@" || { warp_op_unlock; warp_op_superseded; return 3; }
}

# На входе держим op.lock. Снимаем его на время ожидания reload-lock и
# готовности туннеля. Restart продолжает с тем же номером операции и флагом.
warp_enable_current() {
    local action="$1" generation="$2" waited=0 reload_rc=0
    warp_unpin_legacy
    [ -x "$WARP_BIN" ] || { warp_enable_failed "$action" "движок не установлен — нажмите «Установить»"; return 1; }
    warp_op_unlock
    warp_ipset_all "$action" "$generation" || reload_rc=$?
    [ "$reload_rc" != 3 ] || { warp_op_superseded; return 3; }
    warp_enable_lock "$action" "$generation" || return $?
    if [ "$reload_rc" != 0 ]; then
        warp_enable_failed "$action" "WARP destination sets or policy unavailable"
        return 1
    fi
    ipset list -n "$WARP_IPSET" >/dev/null 2>&1 || { warp_enable_failed "$action" "cannot create ipset $WARP_IPSET"; return 1; }
    warp_dns_capture_up
    warp_daemon_running || sh "$WARP_INIT" start >/dev/null 2>&1
    warp_op_unlock
    while [ "$waited" -lt "$WARP_READY_WAIT" ]; do
        warp_action_current "$action" "$generation" || { warp_op_superseded; return 3; }
        warp_ready && break
        sleep 2; waited=$((waited + 2))
    done
    warp_enable_lock "$action" "$generation" || return $?
    if warp_ready; then
        if ! warp_pbr_up && [ "${Z2K_PLATFORM:-}" = openwrt ]; then
            warp_pbr_down
            warp_op_unlock
            _wlog "Маршрутизация WARP не запустилась. Проверьте LAN, fw4 и таблицу $WARP_TABLE."
            return 1
        fi
        warp_op_unlock
        _wlog "WARP ready: $(_json_str "$WARP_STATUS" transport) $(_json_str "$WARP_STATUS" endpoint)"
        return 0
    fi
    warp_op_unlock
    _wlog "причина: $(_json_str "$WARP_STATUS" last_error)"
    return 2
}

warp_disable_cleanup() {
    local failed=0 stop_rc=0 routing_owned=0
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
        if [ ! -f /var/run/z2k-warp.resources ]; then
            rm -f "$WARP_DISABLE_PENDING"
            return $?
        fi
        [ ! -f /var/run/z2k-warp.routing ] || routing_owned=1
    fi
    warp_unpin_legacy
    warp_pbr_down || failed=1
    warp_dns_capture_down || failed=1
    if [ -x "$WARP_INIT" ]; then sh "$WARP_INIT" stop >/dev/null 2>&1 || stop_rc=$?; fi
    # OpenWrt uninstall removes the procd entry before cleaning WARP resources.
    if [ "$stop_rc" != 0 ] && { [ "${Z2K_PLATFORM:-}" != openwrt ] || [ "$stop_rc" != 127 ] || warp_daemon_running; }; then
        failed=1
    fi
    # procd's stop hook clears the ownership marker. Keep it until the
    # controller finishes verifying and, if needed, retrying route cleanup.
    if [ "$routing_owned" = 1 ] && [ ! -f /var/run/z2k-warp.routing ]; then
        touch /var/run/z2k-warp.routing || failed=1
    fi
    # The observer may have learned a last answer while stopping.
    warp_pbr_down || failed=1
    warp_policy6_clear || failed=1
    warp_dns_sets_destroy || failed=1
    if [ "$failed" = 1 ]; then
        _wlog "выключение сохранено, очистка WARP будет повторена"
        return 1
    fi
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then rm -f /var/run/z2k-warp.routing; fi
    rm -f "$WARP_DISABLE_PENDING"
}

warp_disable() {
    local rc=0 pending=0
    warp_manual_lock || return $?
    [ ! -f "$WARP_DISABLE_PENDING" ] || pending=1
    if ! touch "$WARP_DISABLE_PENDING"; then
        warp_op_unlock
        return 1
    fi
    if ! warp_set_flag 0; then
        [ "$pending" = 1 ] || rm -f "$WARP_DISABLE_PENDING"
        warp_op_unlock
        return 1
    fi
    warp_op_write "$WARP_OP_FILE" || rc=1
    warp_disable_cleanup || rc=1
    warp_op_unlock
    return "$rc"
}

warp_restart() {
    if [ -n "${Z2K_WARP_TRANSPORT_ORDER:-}" ]; then
        # Задание CGI могло стартовать уже после более свежего выбора.
        # Не объявляем его последней ручной операцией до проверки номера.
        WARP_OP_ID=$(warp_op_process_id "$$")
        warp_op_lock managed || return 1
        if [ "$(head -n 1 "$WARP_TRANSPORT_ORDERS" 2>/dev/null)" != "$Z2K_WARP_TRANSPORT_ORDER" ]; then
            warp_op_unlock
            warp_op_superseded
            return 3
        fi
    else
        warp_manual_lock || return $?
    fi
    if [ "$(warp_flag)" != 1 ]; then
        warp_op_unlock
        return 0
    fi
    if ! warp_mark_active; then
        warp_op_unlock
        return 1
    fi
    warp_pbr_down
    if [ -x "$WARP_INIT" ] && ! sh "$WARP_INIT" stop >/dev/null 2>&1; then
        rm -f "$WARP_OP_DIR/active.$WARP_OP_ID"
        warp_op_unlock
        _wlog "движок WARP не остановился"
        return 1
    fi
    warp_manual_enable_current restart
}

# Ключ WARP+ со stdin — в движок тоже через stdin (z2k-warpd license): в
# аргументах он был бы виден в списке процессов. Сначала напрямую; при сетевом
# отказе (код 1) — через релей, как регистрация. Отказ Cloudflare (код 3) через
# релей не повторяем: ответ будет тем же.
warp_license() {
    local key out rc
    [ -x "$WARP_BIN" ] || { _wlog "движок не установлен — нажмите «Установить»"; return 4; }
    key=$(cat)
    out=$(printf '%s' "$key" | "$WARP_BIN" license --device "$WARP_DEVICE" 2>&1); rc=$?
    if [ "$rc" = "1" ] && [ -n "$WARP_VPS_PROXY" ]; then
        _wlog "напрямую Cloudflare не ответил — пробую через релей..."
        out=$(printf '%s' "$key" | "$WARP_BIN" license --device "$WARP_DEVICE" --proxy "$WARP_VPS_PROXY" 2>&1); rc=$?
    fi
    printf '%s\n' "$out"
    return "$rc"
}

warp_remove() {
    warp_disable || return $?
    rm -f "$WARP_BIN" "$WARP_BIN".new.* 2>/dev/null
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
        ow_warp_unbind_cache
        [ -f /var/run/z2k-warp.resources ] || return 0
        iptables -w -t mangle -X Z2K_WARP 2>/dev/null || :
    fi
    ipset destroy "$WARP_IPSET" 2>/dev/null
    ipset destroy "$WARP_IPSET_SRC" 2>/dev/null
    ipset destroy "$WARP_IPSET_EXCL" 2>/dev/null
    ipset destroy "$WARP_IPSET_XDNS" 2>/dev/null
    for _s6 in "$WARP_IPSET6" "$WARP_IPSET_SRC6" "$WARP_IPSET_EXCL6" "$WARP_IPSET_XDNS6" "$WARP_IPSET_LAN6"; do
        ipset destroy "$_s6" 2>/dev/null
    done
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then rm -f /var/run/z2k-warp.resources; fi
    _wlog "движок удалён; ключ устройства сохранён в $WARP_DEVICE"
    return 0
}

# ---- самолечение: маршрут по факту, а не по надежде -----------------------------
warp_reload_needed() {
    [ ! -s "$WARP_DOMAINS" ] || [ ! -s "$WARP_DOMAINS_EXCL" ] \
        || [ -f "${WARP_DOMAINS}.reload-pending" ] || [ -f "${WARP_DOMAINS}.reload-pending.request" ] \
        || ! ipset list -n "$WARP_IPSET" >/dev/null 2>&1
}

# S51/procd могут стартовать на пустом /tmp. Если Go уже завершил наблюдатель
# из-за отсутствующего файла, после успешной подготовки правил нужен запуск
# нового процесса. Остальные ошибки наблюдателя остаются в его ведении.
warp_observer_missing_rules() {
    [ "$(_json_raw "$WARP_DOMAIN_STATUS" active)" = false ] || return 1
    case "$(_json_str "$WARP_DOMAIN_STATUS" error)" in
        "open $WARP_DOMAINS: no such file or directory") return 0 ;;
        *) return 1 ;;
    esac
}

warp_selfheal() {
    local generation reload_failed=0 rc=0
    if [ "$(warp_flag)" != 1 ] && [ ! -f "$WARP_DISABLE_PENDING" ]; then return 0; fi
    warp_op_lock managed || return 1
    if [ "$(warp_flag)" != 1 ]; then
        if [ -f "$WARP_DISABLE_PENDING" ]; then warp_disable_cleanup || rc=1; fi
        warp_op_unlock
        return "$rc"
    fi
    if [ ! -x "$WARP_BIN" ] || warp_op_active; then
        warp_op_unlock
        return 0
    fi
    generation=$(warp_op_snapshot)
    if [ ! -s "$WARP_DEVICE" ]; then
        if ! warp_register_due; then warp_op_unlock; return 0; fi
        mkdir -p "$(dirname "$WARP_REG_STAMP")" 2>/dev/null
        date +%s > "$WARP_REG_STAMP" 2>/dev/null
        warp_op_unlock
        # Во время запроса к Cloudflare выключение может пройти целиком.
        { _wlog "нет ключа устройства — пробую зарегистрировать"; warp_register; } >>"$WARP_LOG" 2>&1 || return 0
        warp_op_lock managed || return 1
        if ! warp_action_current selfheal "$generation"; then warp_op_unlock; return 0; fi
    fi
    if warp_reload_needed; then
        warp_op_unlock
        warp_ipset_all selfheal "$generation" || reload_failed=1
        warp_op_lock managed || return 1
        if ! warp_action_current selfheal "$generation"; then warp_op_unlock; return 0; fi
    fi
    warp_selfheal_apply "$reload_failed" || rc=1
    warp_op_unlock
    return "$rc"
}

warp_selfheal_apply() {
    local reload_failed="$1" rc=0 running=0
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then ow_warp_claim || return 1; fi
    warp_daemon_running && running=1
    if [ "$reload_failed" = 0 ] && [ "$running" = 1 ] && warp_observer_missing_rules; then
        warp_pbr_down
        sh "$WARP_INIT" stop >/dev/null 2>&1 || return 1
        rm -f "$WARP_DOMAIN_STATUS"
        running=0
    fi
    warp_dns_capture_up || rc=1
    if [ "$running" = 0 ]; then
        [ "$reload_failed" = 0 ] || return 1
        warp_note_death
        sh "$WARP_INIT" start >/dev/null 2>&1 || return 1
    elif warp_ready; then
        warp_pbr_up || return 1
        warp_forward_ensure || return 1
    else
        warp_pbr_down || return 1
    fi
    [ "$reload_failed" = 0 ] && [ "$rc" = 0 ]
}

# Движок исчез, а в его логе нет ни «stopped», ни «fatal» — оставить след
# ДО перезапуска. SIGKILL не даёт процессу написать ни строки (OOM-killer
# именно так и убивает: замер 2026-09-02, anon-rss 98 МБ на роутере с 512 МБ),
# а selfheal поднимал труп молча каждые 25 с — и ни один лог не показывал,
# что движок вообще умирал. status.json после SIGKILL остаётся, pid — оттуда.
warp_note_death() {
    [ -s "$WARP_LOG" ] || return 0
    case "$(tail -n1 "$WARP_LOG" 2>/dev/null)" in
        *" stopped"|*" fatal: "*|*"движок уже запущен"*|*"исчез без остановки"*) return 0 ;;
    esac
    local pid why
    pid=$(_json_raw "$WARP_STATUS" pid)
    why="причина в логах не записана"
    if [ -n "$pid" ]; then
        why=$(dmesg 2>/dev/null | grep "Killed process $pid " | tail -n1 | sed 's/^\[[^]]*\] *//')
        [ -n "$why" ] && why="OOM-killer: $why" || why="причина в логах не записана"
    fi
    printf '%s движок исчез без остановки (pid %s): %s — selfheal перезапускает\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" "${pid:-?}" "$why" >> "$WARP_LOG"
}

warp_status() {
    local installed=0 ready=0
    [ -x "$WARP_BIN" ] && installed=1
    warp_ready && ready=1
    local counts entries devices
    counts=$(warp_ipset_count "$WARP_IPSET_SRC")
    entries=${counts% *}
    devices=${counts#* }
    # mem — RSS движка в КБ из status.json: панель показывает его, чтобы «а
    # почему WARP ест сто мегабайт» не требовало htop. В конце строки: error=
    # может быть пустым, и читатели режут строку по ключам, а не по позиции.
    # plan — тип аккаунта из сводки, которую пишет z2k-warpd license (сети
    # здесь нет: это путь опроса панели); plan_err=1 — ключ сохранён, но к
    # новой записи устройства не привязался; license=1 — ключ сохранён. Сам
    # ключ сюда не попадает никогда.
    local acct plan plan_err=0 lic=0
    acct="$(dirname "$WARP_DEVICE")/account.json"
    plan=$(_json_str "$acct" account_type)
    case "$plan" in *[!a-z_]*) plan="" ;; esac
    [ -n "$(_json_str "$acct" error)" ] && plan_err=1
    [ -s "$(dirname "$WARP_DEVICE")/license" ] && lic=1
    local domain_active=0 domain_rules domain_pairs domain_error
    [ "$(_json_raw "$WARP_DOMAIN_STATUS" active)" = true ] && domain_active=1
    domain_rules=$(_json_raw "$WARP_DOMAIN_STATUS" rules)
    domain_pairs=$(_json_raw "$WARP_DOMAIN_STATUS" pairs)
    domain_error=$(_json_str "$WARP_DOMAIN_STATUS" error)
    [ -f "$WARP_DOMAIN_STATUS" ] || domain_error=unavailable
    domain_error=$(printf '%s' "$domain_error" | tr ' \t\r\n' '_' | cut -c1-120)
    local last_error
    last_error=$(_json_str "$WARP_STATUS" last_error)
    last_error=$(printf '%s' "$last_error" | tr ' \t\r\n' '_' | cut -c1-120)
    # scope — что сейчас заворачивается: off, all (весь трафик сети),
    # devices (весь трафик выбранных устройств), lists (адреса из списков).
    local scope=lists
    if [ "${GAME_WARP_ENABLED_OVERRIDE:-$(warp_flag)}" != 1 ]; then scope=off
    elif warp_all_traffic_mode; then scope=all
    elif warp_full_device_mode; then scope=devices
    fi
    # ipv6=1 — туннель возит IPv6 и IPv6 устройств уходит в него.
    local ipv6=0
    warp_v6_ready && ipv6=1
    printf 'installed=%s enabled=%s ready=%s transport=%s endpoint=%s iface=%s addr=%s entries=%s devices=%s error=%s mem=%s plan=%s plan_err=%s license=%s domain_active=%s domain_rules=%s domain_pairs=%s domain_error=%s edge_colo=%s edge_country=%s edge_rtt_ms=%s edge_checked_at=%s edge_selection=%s scope=%s ipv6=%s\n' \
        "$installed" "${GAME_WARP_ENABLED_OVERRIDE:-$(warp_flag)}" "$ready" \
        "$(_json_str "$WARP_STATUS" transport)" "$(_json_str "$WARP_STATUS" endpoint)" \
        "$(_json_str "$WARP_STATUS" iface)" "$(_json_str "$WARP_STATUS" addr)" \
        "${entries:-0}" "${devices:-0}" "$last_error" \
        "$(_json_raw "$WARP_STATUS" mem_kb)" "$plan" "$plan_err" "$lic" \
        "$domain_active" "${domain_rules:-0}" "${domain_pairs:-0}" "$domain_error" \
        "$(_json_str "$WARP_STATUS" edge_colo)" "$(_json_str "$WARP_STATUS" edge_country)" \
        "$(_json_raw "$WARP_STATUS" edge_rtt_ms)" "$(_json_raw "$WARP_STATUS" edge_checked_at)" \
        "$(_json_str "$WARP_STATUS" edge_selection)" "$scope" "$ipv6"
}

# Зачистка usque-эпохи — по уликам, а не по имени, и пакет — один раз.
#
# Три класса следов:
#   1. Наши по имени: /opt/sbin/z2k-usque, session.conf/iface/addr в НАШЕМ
#      каталоге, стампы /opt/zapret2/.z2k-warp-*. Их не создаёт никто, кроме
#      старого z2k → сносим всегда, это идемпотентно.
#   2. Пакет usque-keenetic (S51usque, /opt/etc/usque). Его мог поставить и
#      старый z2k, и сам юзер — для своих целей. Сносим ТОЛЬКО при уликах,
#      что его принёс z2k: старый init снимал с S51usque бит исполнения
#      («z2k owns the tunnel now»), либо рядом лежат следы класса 1 (эпоха
#      r-61.x, когда пакет был движком напрямую). Чужой живой пакет — S51usque
#      с +x и без наших следов — не трогаем.
# Маркера нет намеренно: улики исчезают вместе с зачисткой (снятый бит — с
# S51usque, наши файлы — с собой), так что повторные прогоны чужой пакет не
# тронут по построению, а не по памяти.
warp_migrate_usque() {
    local ours=0
    [ -e "$WARP_LEGACY_BIN" ] && ours=1
    [ -e "$WARP_LEGACY_DIR/session.conf" ] || [ -e "$WARP_LEGACY_DIR/iface" ] && ours=1
    ls "$ZAPRET2_DIR"/.z2k-warp-* >/dev/null 2>&1 && ours=1
    [ -d "$ZAPRET2_DIR/warp" ] && ours=1
    # NDM-интерфейс старого туннеля (OpkgTunN с 172.16.x.x, `ip global`) живёт
    # в конфигурации Keenetic и переживает любую зачистку файлов. Имя наш
    # старый init записывал в iface — по нему и снимаем, чужие OpkgTunN не
    # трогаем. Сначала NDM, потом файл: иначе улика уйдёт раньше интерфейса.
    local legacy_if
    legacy_if=$(tr -d ' \n' < "$WARP_LEGACY_DIR/iface" 2>/dev/null)
    case "$legacy_if" in
        opkgtun[0-9]*)
            if command -v ndmc >/dev/null 2>&1; then
                LD_LIBRARY_PATH= ndmc -c "no interface $(echo "$legacy_if" | sed 's/^opkg/Opkg/; s/tun/Tun/')" >/dev/null 2>&1
                LD_LIBRARY_PATH= ndmc -c "system configuration save" >/dev/null 2>&1
                _wlog "NDM-интерфейс прежнего туннеля снят: $legacy_if"
            fi
            ;;
    esac
    # Класс 1 — всегда.
    if [ -e "$WARP_LEGACY_BIN" ]; then
        # Не killall: его может не быть (ссылка busybox потеряна).
        local _lp _lc
        for _lp in /proc/[0-9]*; do
            _lc=
            read -r _lc 2>/dev/null < "$_lp/comm" || continue
            [ "$_lc" = z2k-usque ] && kill "${_lp#/proc/}" 2>/dev/null
        done
    fi
    rm -f "$WARP_LEGACY_BIN" 2>/dev/null
    rm -f "$WARP_LEGACY_DIR/session.conf" "$WARP_LEGACY_DIR/session.conf.prev" "$WARP_LEGACY_DIR/session.alt.conf" \
          "$WARP_LEGACY_DIR/iface" "$WARP_LEGACY_DIR/addr" 2>/dev/null
    rm -f "$ZAPRET2_DIR"/.z2k-warp-* 2>/dev/null
    rm -rf "$ZAPRET2_DIR/warp" 2>/dev/null
    # Класс 2 — только по уликам.
    if [ -e "$WARP_LEGACY_INIT" ] && [ ! -x "$WARP_LEGACY_INIT" ]; then
        ours=1    # бит снимал наш старый init
    fi
    [ "$ours" = "1" ] || return 0
    rm -f "$WARP_LEGACY_INIT" 2>/dev/null
    if command -v opkg >/dev/null 2>&1 && opkg list-installed 2>/dev/null | grep -q '^usque'; then
        opkg remove usque-keenetic >/dev/null 2>&1 || opkg remove usque >/dev/null 2>&1
    fi
    _wlog "остатки прежнего WARP (usque) убраны"
    return 0
}

# Sourced by tests to exercise the functions with stubs — skip the dispatch.
[ -n "$Z2K_WARP_SOURCE_ONLY" ] && return 0

case "$1" in
    install)  warp_install ;;
    enable)   shift; warp_enable "$@" ;;
    disable)  warp_disable ;;
    restart)  warp_restart ;;
    license)  warp_license ;;
    remove)   warp_remove ;;
    ipset)    warp_ipset_all ;;
    selfheal) warp_selfheal ;;
    wdtt-ifaces) warp_wdtt_ifaces ;;
    wdtt-sync|policy-sync) warp_policy_sync ;;
    status)   warp_status ;;
    migrate)  warp_lists_migrate; warp_migrate_usque ;;
    *) echo "usage: $0 {install|enable|disable|restart|license|remove|ipset|selfheal|wdtt-sync|policy-sync|status|migrate}" >&2; exit 1 ;;
esac
