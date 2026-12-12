#!/bin/sh
# /opt/zapret2/z2k-insta-ip-refresh.sh — refresh ip host records from a fresh
# DNS lookup on the EU-egress VPS.
#
# Background: Keenetic users get Instagram via ndmc `ip host` static
# overrides (provider DNS pollutes A records). install.sh bakes in a
# snapshot of edge IPs from the install date, but Meta rotates these
# edges constantly — within weeks the cached IPs drift to dead nodes.
# Dead IPs cause TLS-handshake timeouts on background app connections,
# which the autocircular failure detector reads as "strategy not
# bypassing DPI" and rotates a perfectly working strategy needlessly.
#
# Refresh the built-in names and observed Meta names from the VPS.
# Z2K_INSTA_DNS=0 or Z2K_INSTA_IP_REFRESH=0 disables the refresh.

# Called from z2k-update-lists.sh after the geosite refresh, and once
# from install.sh on fresh install (to replace the previously-baked-in
# defaults with live edges).

# Z2K_STUB_PATH — только для тестов: каталог со стабами встаёт перед системным
# PATH (так же, как в S51z2k-warp). В проде переменной нет.
export PATH="${Z2K_STUB_PATH:+$Z2K_STUB_PATH:}/opt/sbin:/opt/bin:/sbin:/usr/sbin:/bin:/usr/bin"

LOG="${LOG_FILE:-/tmp/z2k-log/z2k-insta-refresh.log}"
# CWE-59: root-owned 0700 log dir
# CWE-59: /tmp/z2k-log должен быть чистым root-owned каталогом. symlink /
# не-каталог / чужой владелец = возможная подмена атакующим (с planted
# symlink'ами внутри) → снести и создать заново. busybox `stat -c` нет —
# владельца берём из `ls -ld`.
if [ -L /tmp/z2k-log ] || { [ -e /tmp/z2k-log ] && [ ! -d /tmp/z2k-log ]; } || \
   { [ -d /tmp/z2k-log ] && [ "$(ls -ld /tmp/z2k-log 2>/dev/null | awk '{print $3}')" != root ]; }; then
    rm -rf /tmp/z2k-log 2>/dev/null
fi
mkdir -p /tmp/z2k-log 2>/dev/null && chown root /tmp/z2k-log 2>/dev/null
chmod 700 /tmp/z2k-log 2>/dev/null
CONFIG="${CONFIG_FILE:-/opt/zapret2/config}"
BASE_DIR="${ZAPRET2_DIR:-$(dirname "$CONFIG")}"
STATUS="$BASE_DIR/.z2k-meta-dns-status"
PENDING="$BASE_DIR/.z2k-meta-dns-pending"
OWNED="$BASE_DIR/.z2k-meta-media-owned"
OBSERVED="${Z2K_META_HOSTS_FILE:-/tmp/z2k-meta-observe/hosts}"
DNS_EVENTS="${Z2K_META_DNS_EVENTS_DIR:-/tmp/z2k-meta-dns-observe}"
refresh_lock="${LOG%/*}/z2k-meta-refresh.lock"
work_dir=
result=setup_error
last_success=
ndm_changed=0
action=${1:-refresh}
case "$action" in refresh|retry|observe-dns) ;; *) exit 2 ;; esac

agh_sync_on_exit() {
    if [ "$result" != skipped ]; then
        local status_tmp
        status_tmp=$(mktemp "$STATUS.XXXXXX")
        if [ -n "$status_tmp" ]; then
            if ! printf 'last_success=%s\nattempt=%s\nresult=%s\n' "$last_success" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$result" > "$status_tmp" ||
               ! mv -f "$status_tmp" "$STATUS"; then
                rm -f "$status_tmp"
                log "WARN: не удалось сохранить результат обновления Meta"
            fi
        else
            log "WARN: не удалось сохранить результат обновления Meta"
        fi
    fi
    [ -z "$work_dir" ] || rm -rf "$work_dir"
    if [ "${Z2K_AGH_LOCK_PARENT:-}" = "$$" ]; then
        if [ "$ndm_changed" = 1 ] || [ "$result" = ok ] || [ "$result" = partial ]; then
            ZAPRET2_DIR="$BASE_DIR" sh "$BASE_DIR/z2k-agh-sync.sh" sync ||
                log "AGH sync failed (see agh-sync/last-result)"
        fi
        rm -rf "$_agh_state/lock"
    fi
    rm -f "$refresh_lock/pid"
    rmdir "$refresh_lock" 2>/dev/null || true
}
# Keep the certificate name for TLS and connect directly to the service IP.
RELAY_HOST="85.192.60.175.nip.io"
RELAY_URL="https://${RELAY_HOST}/resolve"
RELAY_IP="109.120.146.246"
META_URL="https://${RELAY_IP}.nip.io:9443/resolve"
# Dedicated /resolve secret, DECOUPLED from the tunnel secret (Mark 2026-06-20).
# Rotating the tunnel credential must not break Instagram IP refresh, and this
# low-value secret — it only gates a public DNS A-record lookup, not the Telegram
# relay — living here in a public shell file must NOT grant tunnel access. The VPS
# validates it via the relay's --resolve-secret. Override via Z2K_RESOLVE_SECRET
# in /opt/zapret2/config to rotate without editing this file.
SECRET=$(awk -F= '/^Z2K_RESOLVE_SECRET=/ {gsub(/[" ]/,"",$2); print $2; exit}' "$CONFIG" 2>/dev/null)
[ -z "$SECRET" ] && SECRET="57745177a4b883471a4ddc6124a1df6fec77e790729e074ed34dc434f7cdb6f2"

# Same 18 hostnames as the D2K resolver. The three mobile endpoints remain
# owned by Z2K's WhatsApp relay; keep requesting their DNS answers.
HOSTS="instagram.com www.instagram.com graph.instagram.com api.instagram.com i.instagram.com instagram.c10r.instagram.com static.cdninstagram.com scontent.cdninstagram.com static.xx.fbcdn.net scontent.xx.fbcdn.net web.whatsapp.com www.whatsapp.com scontent.whatsapp.net graph.whatsapp.com v.whatsapp.com static.whatsapp.net mmg.whatsapp.net pps.whatsapp.net"
BUILTIN_HOSTS=$HOSTS

WA_RELAY_HOSTS="whatsapp.com whatsapp.net g.whatsapp.net static.whatsapp.net mmg.whatsapp.net pps.whatsapp.net dit.whatsapp.net v.whatsapp.net crashlogs.whatsapp.net"
relay_owned_host() { case " $WA_RELAY_HOSTS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

# Recheck persisted observations and retries from older clients as well as live DNS.
observed_names() {
    awk -v fixed="$BUILTIN_HOSTS" '
        BEGIN {n=split(fixed,h," "); for(i=1;i<=n;i++) builtin[h[i]]=1}
        /(^|\.)(instagram\.com|cdninstagram\.com|fbcdn\.net|whatsapp\.(com|net))$/ && length<=253 {
            if (/-netseer-ipaddr-assoc\./ || seen[$0]++) next
            n=split($0, labels, ".")
            for(i=1;i<=n;i++) if(length(labels[i])>63 || labels[i]!~/^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/) next
            if (!($0 in builtin)) {
                media=/^(scontent|video|static)[.-]/
                if (/(^|\.)(fbcdn\.net|cdninstagram\.com)$/ && !media) next
                if (media && ++cdn>4) next
            }
            print
        }'
}

dns_capture_filter() {
    local bridge iface net_dir="${Z2K_META_NET_DIR:-/sys/class/net}"
    for bridge in "$net_dir"/*/bridge; do
        [ -d "$bridge" ] || continue
        iface=${bridge%/bridge}
        ip addr show dev "${iface##*/}" 2>/dev/null | awk '
            $1=="inet" || $1=="inet6" {split($2,addr,"/"); print addr[1]}'
    done | awk '
        /^[0-9a-fA-F:.]+$/ && !seen[$0]++ {printf "%sdst host %s",sep,$0; sep=" or "}'
}

# tcpdump dissects port 53 for UDP and TCP. Keep only eligible A/AAAA
# questions; the address records returned by DNS are never read.
dns_capture_records() {
    awk -v fixed="$BUILTIN_HOSTS" -v path="$DNS_EVENTS" -v session="$1" '
        BEGIN {
            n=split(fixed,h," "); for(i=1;i<=n;i++) builtin[h[i]]=1
        }
        $1~/^[0-9]+[.][0-9]+$/ && match($0,/[[:space:]](A|AAAA)\? /) {
            host=tolower(substr($0,RSTART+RLENGTH))
            sub(/[[:space:]].*$/,"",host)
            sub(/[.]$/,"",host)
            if ((host in builtin) || length(host)>253 || host ~ /-netseer-ipaddr-assoc\./ ||
                host !~ /(^|\.)(instagram\.com|cdninstagram\.com|fbcdn\.net|whatsapp\.(com|net))$/) next
            n=split(host,labels,".")
            for(i=1;i<=n;i++) if(length(labels[i])>63 || labels[i]!~/^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/) next
            if (seq%128==0) {
                if (file!="") close(file)
                file=path "/events." (int(seq/128)%2)
            }
            # First write truncates this slot. Keep the preceding slot readable
            # while writing this one; the single Lua consumer orders by seq.
            print session,++seq,host > file
            fflush(file)
        }'
}

observe_dns() {
    local parent="$1" capture= reader= pause= filter active_filter= run=0 session lock_bin
    local fifo="$DNS_EVENTS/capture.$$"
    case "$parent" in ''|0|*[!0-9]*) return 2 ;; esac
    command -v tcpdump >/dev/null 2>&1 || return 0
    # The main service prepares this root-owned, group-readable directory.
    # The observer starts on the next scheduler tick if the service isn't up.
    [ -d "$DNS_EVENTS" ] && [ ! -L "$DNS_EVENTS" ] || return 0
    if [ "$(id -u)" = 0 ] && [ "$(ls -ldn "$DNS_EVENTS" | awk '{print $3 ":" $1}')" != 0:drwxr-s--- ]; then
        return 1
    fi
    umask 027
    if lock_bin=$(command -v flock); then
        exec 9>"$DNS_EVENTS/observer.lock"
        "$lock_bin" -n 9 || return 0
    fi
    stop_capture() {
        [ -z "$capture" ] || kill "$capture" 2>/dev/null
        [ -z "$reader" ] || wait "$reader" 2>/dev/null
        rm -f "$fifo" "$DNS_EVENTS/session.$$"
        capture=
        reader=
    }
    trap '[ -z "$pause" ] || kill "$pause" 2>/dev/null; stop_capture' EXIT
    trap 'exit 0' INT TERM HUP
    while kill -0 "$parent" 2>/dev/null && refresh_enabled; do
        filter=$(dns_capture_filter)
        if [ "$filter" != "$active_filter" ] ||
           { [ -n "$capture" ] && ! kill -0 "$capture" 2>/dev/null; }; then
            stop_capture
            active_filter=$filter
            if [ -n "$filter" ]; then
                run=$((run+1))
                session="$(date +%s)-$$-$run"
                printf '%s\n' "$session" > "$DNS_EVENTS/session.$$" &&
                    mv -f "$DNS_EVENTS/session.$$" "$DNS_EVENTS/session" || return 1
                mkfifo "$fifo" || return 1
                dns_capture_records "$session" < "$fifo" &
                reader=$!
                tcpdump -i any -Q in -nn -l -tt -s 1024 \
                    "dst port 53 and (udp or tcp) and ($filter)" > "$fifo" 2>/dev/null &
                capture=$!
            fi
        fi
        sleep 30 &
        pause=$!
        wait "$pause"
        pause=
    done
}

# The shared D2K /resolve accepts at most 32 names and 2048 JSON bytes.
request_names() {
    awk '
        BEGIN {bytes=12}
        NF && !seen[$0]++ && count<32 && bytes+length($0)+2+(count>0)<=2048 {
            print
            bytes+=length($0)+2+(count>0)
            count++
        }'
}

log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >>"$LOG"
}

# Rotate log if it grew over 64KB.
if [ -f "$LOG" ] && [ "$(wc -c <"$LOG" 2>/dev/null)" -gt 65536 ]; then
    mv -f "$LOG" "${LOG}.old" 2>/dev/null
fi

# Check the opt-outs again after locking and before changing NDM records.
refresh_enabled() {
    local flag
    [ -f "$CONFIG" ] || return 0
    flag=$(awk -F= '/^Z2K_INSTA_IP_REFRESH=/ {gsub(/[" ]/,"",$2); print $2; exit}' "$CONFIG")
    if [ "$flag" = 0 ]; then
        log "Z2K_INSTA_IP_REFRESH=0 — disabled by user, exit"
        return 1
    fi
    flag=$(awk -F= '/^Z2K_INSTA_DNS=/ {gsub(/[" ]/,"",$2); print $2; exit}' "$CONFIG")
    if [ "$flag" = 0 ]; then
        log "Z2K_INSTA_DNS=0 — static records removed by user via [I], exit"
        return 1
    fi
}
refresh_enabled || exit 0

# 2. ndmc must be present (this is Keenetic-only).
if ! command -v ndmc >/dev/null 2>&1; then
    log "ndmc not found — not on Keenetic, exit"
    exit 0
fi

if [ "$action" = observe-dns ]; then
    observe_dns "${2:-}"
    exit $?
fi

if ! mkdir "$refresh_lock" 2>/dev/null; then
    old_pid=$(cat "$refresh_lock/pid" 2>/dev/null)
    case "$old_pid" in
        ''|*[!0-9]*) exit 1 ;;
        *) kill -0 "$old_pid" 2>/dev/null && exit 1 ;;
    esac
    rm -f "$refresh_lock/pid"
    rmdir "$refresh_lock" 2>/dev/null && mkdir "$refresh_lock" 2>/dev/null || exit 1
fi
printf '%s\n' "$$" > "$refresh_lock/pid"
trap agh_sync_on_exit EXIT
trap 'exit 1' HUP INT TERM
last_success=$(awk -F= '$1=="last_success" && $2~/^[0-9TZ:-]+$/ {print $2; exit}' "$STATUS" 2>/dev/null)
log "=== refresh start: $action ==="
# Share the synchronizer lock across ndmc updates, including the exit sync.
_agh_state="${Z2K_AGH_STATE_DIR:-${ZAPRET2_DIR:-$(dirname "$CONFIG")}/agh-sync}"
if [ -r "${ZAPRET2_DIR:-$(dirname "$CONFIG")}/z2k-agh-sync.sh" ]; then
    mkdir -p "$_agh_state" || exit 1
    if ! mkdir "$_agh_state/lock" 2>/dev/null; then
        _agh_oldpid=$(cat "$_agh_state/lock/pid" 2>/dev/null)
        case "$_agh_oldpid" in ''|*[!0-9]*) log "AGH lock busy"; exit 1;; esac
        kill -0 "$_agh_oldpid" 2>/dev/null && { log "AGH lock busy"; exit 1; }
        rm -f "$_agh_state/lock/pid"
        rmdir "$_agh_state/lock" 2>/dev/null && mkdir "$_agh_state/lock" || exit 1
    fi
    printf '%s\n' "$$" > "$_agh_state/lock/pid"
    Z2K_AGH_LOCK_PARENT=$$
    export Z2K_AGH_LOCK_PARENT
fi

refresh_enabled || { result=skipped; exit 0; }
if [ "$action" = retry ]; then
    [ -s "$PENDING" ] || { result=skipped; exit 0; }
    HOSTS=$(observed_names < "$PENDING" | request_names)
    [ -n "$HOSTS" ] || { result=skipped; exit 0; }
else
    observed_hosts=
    if [ -f "$OBSERVED" ] && [ ! -L "$OBSERVED" ]; then
        # Keep the complete window for expiry even if request packing
        # skips a still-observed name that does not fit the request.
        observed_hosts=$(head -c 4096 "$OBSERVED" | observed_names |
            awk -v fixed="$BUILTIN_HOSTS" '
                BEGIN {n=split(fixed,h," "); for(i=1;i<=n;i++) builtin[h[i]]=1}
                !($1 in builtin)')
    fi
    HOSTS=$(
        {
            printf '%s\n' $BUILTIN_HOSTS
            printf '%s\n' "$observed_hosts"
        } | request_names
    )
fi

META_RANGES="$BASE_DIR/lists/meta-ranges.txt"
[ -s "$META_RANGES" ] || { log "FAIL: список диапазонов Meta отсутствует"; exit 1; }
work_dir=$(mktemp -d) || exit 1

write_state() {
    local dest="$1" file="$2" tmp
    if [ ! -s "$file" ]; then rm -f "$dest"; return $?; fi
    if cmp -s "$file" "$dest"; then return 0; fi
    tmp=$(mktemp "$dest.XXXXXX") || return 1
    if cat "$file" > "$tmp" && mv -f "$tmp" "$dest"; then return 0; fi
    rm -f "$tmp"
    return 1
}

update_pending() {
    printf '%s\n' "$HOSTS" | awk '
        FILENAME==ARGV[1] {if (NF==2) covered[$1]=1; next}
        NF && !($1 in covered)
    ' "$work_dir/addresses" - > "$work_dir/pending" &&
        write_state "$PENDING" "$work_dir/pending"
}

body=$(printf '%s\n' "$HOSTS" | awk 'BEGIN{printf "{\"hosts\":["} NF {printf "%s\"%s\"", sep, $1; sep=","} END{printf "]}"}')
meta_host="${RELAY_IP}.nip.io"
response=$(curl -fsS --max-time 15 --resolve "$meta_host:9443:$RELAY_IP" \
    -H "Content-Type: application/json" --data "$body" "$META_URL" 2>>"$LOG") || response=
if [ -z "$response" ]; then
    # The authenticated Z2K resolver remains a fallback for the shared VPS service.
    sig=$(printf '%s' "$body" | openssl dgst -sha256 -hmac "$SECRET" -hex 2>/dev/null | awk '{print $NF}')
    if [ -n "$sig" ]; then
        response=$(curl -fsS --max-time 15 --resolve "$RELAY_HOST:443:$RELAY_IP" \
            -H "Content-Type: application/json" -H "X-Z2K-Auth: $sig" --data "$body" "$RELAY_URL" 2>>"$LOG") || response=
    fi
fi

filter_by_ranges() {
    awk -v rf="$META_RANGES" -v source="$1" -v fixed="$BUILTIN_HOSTS" '
        function ip2n(s, a,i) {
            if (split(s, a, ".") != 4) return -1
            for (i=1; i<=4; i++) if (a[i] !~ /^(0|[1-9][0-9]?[0-9]?)$/ || a[i]>255) return -1
            return ((a[1]*256+a[2])*256+a[3])*256+a[4]
        }
        BEGIN {
            m=split(fixed,h," "); for(i=1;i<=m;i++) builtin[h[i]]=1
            while ((getline line < rf)>0) {
                if (split(line,p,"/")!=2 || p[2]!~/^[0-9]+$/ || p[2]>32) continue
                v=ip2n(p[1]); if (v<0) continue
                n++; net[n]=v; span[n]=2^(32-p[2])
            }
            close(rf)
        }
        NF==2 {
            v=ip2n($2); if (v<0 || seen[$1 SUBSEP $2]++) next
            if (source=="owned") {print $1,$2; next}
            for(i=1;i<=n;i++) if (int(v/span[i])==int(net[i]/span[i])) {
                limit=(!($1 in builtin) && $1 ~ /^(scontent|video|static)[.-]/) ? 2 : 8
                if (count[$1]++<limit) print $1,$2
                break
            }
        }'
}

# Decode the VPS response map. Both endpoints return flat arrays of IPv4
# strings. Reject a malformed envelope before applying any of its entries.
if ! printf '%s\n' "$response" | Z2K_REQUESTED="$HOSTS" awk '
    BEGIN {n=split(ENVIRON["Z2K_REQUESTED"],h,"\n"); for(i=1;i<=n;i++) requested[h[i]]=1}
    {json=json $0}
    END {
        n=split(json,parts,"\"")
        json=""
        for(i=1;i<=n;i++) {
            if(i%2) gsub(/[[:space:]]/,"",parts[i])
            json=json (i==1 ? "" : "\"") parts[i]
        }
        if (!sub(/^\{"results":\{/,"",json) || !sub(/\}\}$/,"",json)) exit 1
        while (json!="") {
            if (!match(json,/^"[a-zA-Z0-9.-]+":(\[("[^"\\]*"(,"[^"\\]*")*)?\]|null)/)) exit 1
            entry=substr(json,1,RLENGTH)
            json=substr(json,RLENGTH+1)
            if (json!="" && (!sub(/^,/,"",json) || json=="")) exit 1
            n=split(entry,fields,"\""); host=fields[2]
            if (!(host in requested)) continue
            if (fields[3]==":null" || fields[3]==":[]") continue
            for(i=4;i<=n;i+=2)
                if (fields[i] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) print host,fields[i]
        }
    }' > "$work_dir/parsed"; then
    : > "$work_dir/addresses"
    update_pending || log "FAIL: не удалось сохранить список имён для повтора"
    result=vps_error
    log "FAIL: VPS не вернул пригодный ответ Meta"
    exit 1
fi
filter_by_ranges answer < "$work_dir/parsed" > "$work_dir/addresses"
update_pending || { log "FAIL: не удалось сохранить список имён для повтора"; exit 1; }
if [ ! -s "$work_dir/addresses" ]; then
    result=empty
    log "VPS не вернул подходящих IPv4 Meta; прежние записи оставлены"
    exit 1
fi

refresh_enabled || { result=skipped; exit 0; }
read_running() {
    LD_LIBRARY_PATH= ndmc -c "show running-config" > "$1" && [ -s "$1" ]
}
if ! read_running "$work_dir/before"; then
    result=ndm_error
    log "FAIL: конфигурация NDM недоступна, записи не меняются"
    exit 1
fi

d2k_pins="${Z2K_D2K_PINS:-/opt/d2k/state/instagram-ip-hosts.tsv}"
: > "$work_dir/foreign"
if [ -r "$d2k_pins" ]; then
    awk 'NF==2 {print $1,$2}' "$d2k_pins" > "$work_dir/foreign"
fi
# Reconcile manual IPv4 overrides too, but never adopt a foreign pair.
# Validate labels before passing any name from running-config back to ndmc.
awk '
    $1=="ip" && $2=="host" && NF==4 && length($3)<=253 &&
    $3 ~ /(^|\.)(instagram\.com|cdninstagram\.com|facebook\.com|fbcdn\.net|whatsapp\.(com|net))$/ {
        n=split($3,labels,".")
        for(i=1;i<=n;i++) if(length(labels[i])>63 || labels[i]!~/^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/) next
        print $3,$4
    }' "$work_dir/before" > "$work_dir/candidates" || exit 1
filter_by_ranges owned < "$work_dir/candidates" > "$work_dir/existing" || exit 1
awk 'FILENAME==ARGV[1] {foreign[$0]=1; next} !($0 in foreign)' \
    "$work_dir/foreign" "$work_dir/existing" > "$work_dir/managed" || exit 1
: > "$work_dir/owned"
if [ -r "$OWNED" ]; then
    awk 'FILENAME==ARGV[1] {owned[$0]=1; next} $0 in owned' \
        "$OWNED" "$work_dir/managed" > "$work_dir/owned" || exit 1
fi

record_exists() {
    awk -v host="$1" -v ip="$2" '
        $1=="ip" && $2=="host" && $3==host && $4==ip {exists=1; exit}
        END {exit !exists}' "$3"
}

mutate() {
    ndm_changed=1
    LD_LIBRARY_PATH= ndmc -c "$1" >/dev/null 2>&1
}

remove_managed_pin() {
    local name="$1" ip="$2"
    if mutate "no ip host $name $ip"; then
        printf '%s %s\n' "$name" "$ip" >> "$work_dir/removed"
        log "  - $name $ip"
    else
        ndm_error=1
        log "  FAIL remove $name $ip"
    fi
}

ndm_error=0
: > "$work_dir/removed"
# The WhatsApp relay owns these names even when observed via DNS.
for h in $(printf '%s\n' $HOSTS $WA_RELAY_HOSTS | awk '!seen[$0]++'); do
    if relay_owned_host "$h"; then
        [ "$action" = refresh ] || continue
        awk -v h="$h" '$1==h {found=1} END {exit !found}' "$work_dir/managed" || continue
        new_ips=$RELAY_IP
    else
        new_ips=$(awk -v h="$h" '$1==h {print $2}' "$work_dir/addresses")
        [ -n "$new_ips" ] || continue
    fi

    added_ok=1
    wrote=0
    for ip in $new_ips; do
        record_exists "$h" "$ip" "$work_dir/before" && continue
        wrote=1
        if mutate "ip host $h $ip"; then
            relay_owned_host "$h" || printf '%s %s\n' "$h" "$ip" >> "$work_dir/owned"
            log "  + $h $ip"
        else
            added_ok=0
            log "  FAIL add $h $ip"
        fi
    done
    if [ "$wrote" = 0 ]; then
        log "unchanged $h"
    else
        if read_running "$work_dir/after"; then
            for ip in $new_ips; do
                record_exists "$h" "$ip" "$work_dir/after" || added_ok=0
            done
        else
            added_ok=0
        fi
    fi
    if [ "$added_ok" = 0 ]; then
        ndm_error=1
        continue
    fi

    old_ips=$(awk -v h="$h" '$1==h {print $2}' "$work_dir/managed")
    new_list=$(printf '%s ' $new_ips)
    for ip in $old_ips; do
        case " $new_list" in *" $ip "*) continue ;; esac
        remove_managed_pin "$h" "$ip"
    done
done

# Return retired Meta names to normal DNS, even if all observations were noise.
# A failed refresh or a targeted retry cannot expire unrelated names.
if [ "$action" = refresh ] && [ "$ndm_error" = 0 ]; then
    Z2K_RETAINED_NAMES="$observed_hosts" awk -v fixed="$BUILTIN_HOSTS $WA_RELAY_HOSTS" '
        BEGIN {
            n=split(fixed,names," "); for(i=1;i<=n;i++) keep[names[i]]=1
            n=split(ENVIRON["Z2K_RETAINED_NAMES"],names,"\n"); for(i=1;i<=n;i++) keep[names[i]]=1
        }
        NF==2 && !($1 in keep) {print}
    ' "$work_dir/managed" > "$work_dir/retired"
    while read -r h ip; do
        remove_managed_pin "$h" "$ip"
    done < "$work_dir/retired"
fi

if [ "$ndm_changed" = 1 ]; then
    if ! LD_LIBRARY_PATH= ndmc -c "system configuration save" >/dev/null 2>&1; then
        ndm_error=1
        log "FAIL: ndmc config save failed, restoring previous pins"
        while read -r h ip; do
            mutate "ip host $h $ip" || log "  FAIL restore $h $ip"
        done < "$work_dir/removed"
    fi
    if read_running "$work_dir/current"; then
        while read -r h ip; do
            if record_exists "$h" "$ip" "$work_dir/current"; then ndm_error=1; fi
        done < "$work_dir/removed"
        # A manual override can point anywhere. Never flush its unrelated traffic.
        awk 'FILENAME==ARGV[1] {owned[$0]=1; next} $0 in owned {print $2}' \
            "$work_dir/owned" "$work_dir/removed" | sort -u | while read -r ip; do
            if ! awk -v ip="$ip" '$1=="ip" && $2=="host" && $4==ip {used=1} END {exit !used}' "$work_dir/current"; then
                conntrack -D -d "$ip" >/dev/null 2>&1 || true
            fi
        done
    else
        ndm_error=1
        # Retain claims for successfully added pairs until the next read of NDM.
        awk 'NF==2 {print "ip host", $1, $2}' "$work_dir/owned" > "$work_dir/current"
    fi
else
    cp "$work_dir/before" "$work_dir/current"
fi
awk 'FILENAME==ARGV[1] {if(NF==2) owned[$1 SUBSEP $2]=1; next}
    $1=="ip" && $2=="host" && ($3 SUBSEP $4 in owned) && !seen[$3 SUBSEP $4]++ {print $3,$4}
' "$work_dir/owned" "$work_dir/current" > "$work_dir/owned.next"
if ! write_state "$OWNED" "$work_dir/owned.next"; then
    ndm_error=1
    log "FAIL: не удалось сохранить список своих DNS-записей Meta"
fi
if [ "$ndm_error" = 1 ]; then
    result=ndm_error
    exit 1
fi
last_success=$(date -u +%Y-%m-%dT%H:%M:%SZ)
result=ok
[ ! -s "$PENDING" ] || result=partial
log "=== refresh done: $result ==="
exit 0
