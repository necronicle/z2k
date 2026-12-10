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
# It verifies addresses for 18 hostnames and up to five observed media names.
# Meta edge checks use numeric TLS 1.2 SNI and verify the service certificate.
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
VERIFIED_STATE="$BASE_DIR/.z2k-meta-dns-verified"
PENDING="$BASE_DIR/.z2k-meta-dns-pending"
MEDIA_OWNED="$BASE_DIR/.z2k-meta-media-owned"
OBSERVED="${Z2K_META_HOSTS_FILE:-/tmp/z2k-meta-observe/hosts}"
refresh_lock="${LOG%/*}/z2k-meta-refresh.lock"
probe_dir=
action=${1:-refresh}
case "$action" in refresh|retry) ;; *) exit 2 ;; esac

agh_sync_on_exit() {
    [ -z "$probe_dir" ] || rm -rf "$probe_dir"
    if [ "${Z2K_AGH_LOCK_PARENT:-}" = "$$" ]; then
        ZAPRET2_DIR="$BASE_DIR" sh "$BASE_DIR/z2k-agh-sync.sh" sync || \
            log "AGH sync failed (see agh-sync/last-result)"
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
# owned by Z2K's WhatsApp relay; their direct Meta addresses are checked only.
HOSTS="instagram.com www.instagram.com graph.instagram.com api.instagram.com i.instagram.com instagram.c10r.instagram.com static.cdninstagram.com scontent.cdninstagram.com static.xx.fbcdn.net scontent.xx.fbcdn.net web.whatsapp.com www.whatsapp.com scontent.whatsapp.net graph.whatsapp.com v.whatsapp.com static.whatsapp.net mmg.whatsapp.net pps.whatsapp.net"
BUILTIN_HOSTS=$HOSTS

builtin_host() { case " $BUILTIN_HOSTS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
relay_owned_host() { case "$1" in static.whatsapp.net|mmg.whatsapp.net|pps.whatsapp.net) return 0 ;; *) return 1 ;; esac; }

media_names() {
    awk '/^(scontent-|video-)[a-z0-9.-]*\.(cdninstagram\.com|fbcdn\.net|whatsapp\.net)$/ && length<=253 {
        n=split($0, labels, ".")
        for(i=1;i<=n;i++) if(length(labels[i])>63 || labels[i]!~/^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/) next
        if(!seen[$0]++) print
    }'
}

meta_family() {
    case "$1" in
        instagram.com|*.instagram.com|*.cdninstagram.com) printf instagram ;;
        *.fbcdn.net) printf fbcdn ;;
        *.whatsapp.com|*.whatsapp.net) printf whatsapp ;;
    esac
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

refresh_enabled || exit 0
observed_hosts=
if [ -f "$OBSERVED" ] && [ ! -L "$OBSERVED" ]; then
    observed_hosts=$(head -c 4096 "$OBSERVED" | media_names | head -5 | tr '\n' ' ')
fi
if [ "$action" = retry ]; then
    [ -s "$PENDING" ] || exit 0
    HOSTS=$(while read -r name; do
        if builtin_host "$name" || [ -n "$(printf '%s\n' "$name" | media_names)" ]; then
            printf '%s\n' "$name"
        fi
    done < "$PENDING" | awk '!seen[$0]++' | head -23 | tr '\n' ' ')
    [ -n "$HOSTS" ] || exit 0
else
    HOSTS="$BUILTIN_HOSTS $observed_hosts"
fi

META_RANGES="$BASE_DIR/lists/meta-ranges.txt"
[ -s "$META_RANGES" ] || { log "FAIL: список диапазонов Meta отсутствует"; exit 1; }
probe_dir=$(mktemp -d) || exit 1

update_pending() {
    local file="$1" names tmp
    names=$(awk -v hosts="$HOSTS" '
        NF { done[$1]=1 }
        END {
            n=split(hosts, requested, /[[:space:]]+/)
            for(i=1;i<=n;i++) if(requested[i]!="" && !done[requested[i]]) print requested[i]
        }' "$file") || return 1
    if [ -z "$names" ]; then rm -f "$PENDING"; return $?; fi
    [ "$names" != "$(cat "$PENDING" 2>/dev/null)" ] || return 0
    tmp=$(mktemp "$PENDING.XXXXXX") || return 1
    if printf '%s\n' "$names" > "$tmp" && mv -f "$tmp" "$PENDING"; then return 0; fi
    rm -f "$tmp"
    return 1
}

body=$(printf '%s\n' $HOSTS | awk 'BEGIN{printf "{\"hosts\":["} NF {printf "%s\"%s\"", sep, $1; sep=","} END{printf "]}"}')
response=$(curl -fsS --max-time 15 -H "Content-Type: application/json" --data "$body" "$META_URL" 2>>"$LOG")
if ! printf '%s' "$response" | grep -q '"results"'; then
    # The earlier endpoint remains usable for built-in names if port 9443 fails.
    sig=$(printf '%s' "$body" | openssl dgst -sha256 -hmac "$SECRET" -hex 2>/dev/null | awk '{print $NF}')
    if [ -n "$sig" ]; then
        response=$(curl -fsS --max-time 15 --resolve "$RELAY_HOST:443:$RELAY_IP" -X POST "$RELAY_URL" \
            -H "Content-Type: application/json" -H "X-Z2K-Auth: $sig" --data "$body" 2>>"$LOG")
    fi
fi
: > "$probe_dir/covered"
if ! printf '%s' "$response" | grep -q '"results"'; then
    update_pending "$probe_dir/covered" || log "FAIL: не удалось сохранить список имён для повтора"
    log "FAIL: VPS не вернул адреса Meta"
    exit 1
fi

filter_by_ranges() {
    awk -v rf="$META_RANGES" '
        function ip2n(s, a,i) {
            if (split(s, a, ".") != 4) return -1
            for (i=1; i<=4; i++) if (a[i] !~ /^[0-9]+$/ || a[i]>255) return -1
            return ((a[1]*256+a[2])*256+a[3])*256+a[4]
        }
        BEGIN {
            while ((getline line < rf)>0) {
                if (split(line,p,"/")!=2 || p[2]!~/^[0-9]+$/ || p[2]>32) continue
                v=ip2n(p[1]); if (v<0) continue
                n++; net[n]=v; span[n]=2^(32-p[2])
            }
            close(rf)
        }
        NF==2 {
            v=ip2n($2); if (v<0) next
            for(i=1;i<=n;i++) if (int(v/span[i])==int(net[i]/span[i])) {print $1,$2;break}
        }' "$@"
}

# Read only exact requested names and dotted-decimal tokens from the flat VPS reply.
printf '%s\n' "$response" | awk -v hosts="$HOSTS" '
    BEGIN {n=split(hosts,h,/ +/);for(i=1;i<=n;i++) requested[h[i]]=1}
    { response=response $0 }
    END {
        sub(/^.*"results"[[:space:]]*:[[:space:]]*\{/,"",response)
        entries=split(response,entry,/\],[[:space:]]*/)
        for(j=1;j<=entries;j++) {
            n=split(entry[j],p,"\""); host=p[2]
            if(n<3 || !(host in requested)) continue
            for(i=4;i<=n;i+=2)
                if(p[i] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && !seen[host SUBSEP p[i]]++ && count[host]++<8)
                    print host,p[i]
        }
    }' | filter_by_ranges > "$probe_dir/candidates"

if ! LD_LIBRARY_PATH= ndmc -c "show running-config" > "$probe_dir/before" || [ ! -s "$probe_dir/before" ]; then
    update_pending "$probe_dir/covered" || log "FAIL: не удалось сохранить список имён для повтора"
    log "FAIL: конфигурация NDM недоступна, записи не меняются"
    exit 1
fi
awk '$1=="ip" && $2=="host" {print $3,$4}' "$probe_dir/before" | filter_by_ranges > "$probe_dir/prior-meta"

PROBE_TIMEOUT="${Z2K_IP_PROBE_TIMEOUT:-3}"
case "$PROBE_TIMEOUT" in [1-9]|[1-9][0-9]) ;; *) PROBE_TIMEOUT=3 ;; esac
PROBE_MAX_TRY="${Z2K_IP_PROBE_MAX_TRY:-4}"
case "$PROBE_MAX_TRY" in [1-8]) ;; *) PROBE_MAX_TRY=4 ;; esac

# The wire SNI is the endpoint IPv4. Verification uses the exact service
# name, except for c10r whose certificate covers the canonical service.
probe_ip_alive() {
    local host="$1" ip="$2" probe_pid timer_pid probe_rc=0
    [ "$host" != instagram.c10r.instagram.com ] || host=instagram.com
    set -- openssl s_client -connect "$ip:443" -servername "$ip" \
        -verify_hostname "$host" -verify_return_error -tls1_2 -brief -no_ign_eof
    "$@" </dev/null >"$probe_dir/tls" 2>&1 &
    probe_pid=$!
    (
        sleeper=
        trap '[ -z "$sleeper" ] || kill "$sleeper" 2>/dev/null; exit 0' TERM
        sleep "$PROBE_TIMEOUT" & sleeper=$!
        wait "$sleeper" || exit 0
        kill "$probe_pid" 2>/dev/null || true
    ) &
    timer_pid=$!
    wait "$probe_pid" 2>/dev/null || probe_rc=$?
    kill "$timer_pid" 2>/dev/null || true
    wait "$timer_pid" 2>/dev/null || true
    [ "$probe_rc" -eq 0 ] || return 1
    grep -Fxq 'Verification: OK' "$probe_dir/tls"
}

# D2K retries one failed handshake and uses only checked, same-family donors
# for built-ins. An observed CDN name can keep its own reachable old address.
verify_pair() {
    probe_ip_alive "$1" "$2" || probe_ip_alive "$1" "$2"
}

: > "$probe_dir/direct"
: > "$probe_dir/failed"
for h in $HOSTS; do
    awk -v h="$h" -v max="$PROBE_MAX_TRY" '$1==h && n++<max {print $2}' "$probe_dir/candidates" |
        while read -r ip; do
            if verify_pair "$h" "$ip"; then
                printf '%s %s\n' "$h" "$ip" >> "$probe_dir/direct"
            else
                printf '%s\n' "$h" >> "$probe_dir/failed"
                log "TLS-проверка не прошла: $h $ip"
            fi
        done
done

cp "$probe_dir/direct" "$probe_dir/verified"
for h in $HOSTS; do
    passed=$(awk -v h="$h" '$1==h {n++} END{print n+0}' "$probe_dir/direct")
    missing=$(awk -v h="$h" '$1==h {n++} END{print n+0}' "$probe_dir/failed")
    if [ "$passed" -eq 0 ] && [ "$missing" -eq 0 ]; then missing=1; fi
    if ! builtin_host "$h"; then
        [ "$passed" -eq 0 ] || continue
        missing=1
    fi
    [ "$missing" -gt 0 ] || continue
    family=$(meta_family "$h")
    awk -v h="$h" '$1==h {print $2}' "$probe_dir/prior-meta" > "$probe_dir/alternate"
    if builtin_host "$h"; then
        while read -r sibling ip; do
            [ "$sibling" != "$h" ] && [ "$(meta_family "$sibling")" = "$family" ] || continue
            printf '%s\n' "$ip"
        done < "$probe_dir/direct" >> "$probe_dir/alternate"
    fi
    awk -v h="$h" -v max="$PROBE_MAX_TRY" '
        FILENAME==ARGV[1] {if($1==h) tried[$2]=1;next}
        NF && !tried[$1]++ && n++<max {print $1}
    ' "$probe_dir/candidates" "$probe_dir/alternate" |
        while read -r ip; do
            if verify_pair "$h" "$ip"; then
                printf '%s %s\n' "$h" "$ip" >> "$probe_dir/verified"
                missing=$((missing - 1))
                [ "$missing" -gt 0 ] || break
            fi
        done
done

refresh_enabled || exit 0

changes=0
touched_ips=
d2k_pins="${Z2K_D2K_PINS:-/opt/d2k/state/instagram-ip-hosts.tsv}"
: > "$probe_dir/foreign"
if [ -r "$d2k_pins" ]; then
    awk 'NF==2 {print $1,$2}' "$d2k_pins" > "$probe_dir/foreign"
fi
: > "$probe_dir/owned"
if [ -r "$MEDIA_OWNED" ]; then
    # A damaged state file must not make arbitrary text part of an ndmc command.
    while read -r h ip extra; do
        [ -z "$extra" ] && [ -n "$ip" ] || continue
        [ -n "$(printf '%s\n' "$h" | media_names)" ] || continue
        case "$ip" in *[!0-9.]*) continue ;; esac
        printf '%s %s\n' "$h" "$ip"
    done < "$MEDIA_OWNED" | filter_by_ranges > "$probe_dir/owned"
fi
retire_media=no
for h in $HOSTS; do
    new_ips=$(awk -v h="$h" '$1==h {print $2}' "$probe_dir/verified")
    if [ -z "$new_ips" ]; then
        log "skip $h: нет проверенной замены — прежние записи оставлены"
        continue
    fi
    if relay_owned_host "$h"; then
        # Verify the resolver results without replacing relay-owned pins.
        printf '%s\n' "$h" >> "$probe_dir/covered"
        continue
    fi

    old_ips=$(awk -v h="$h" '$1=="ip" && $2=="host" && $3==h {print $4}' "$probe_dir/before")
    old_list=$(printf '%s\n' "$old_ips" | tr '\n' ' ')
    new_list=$(printf '%s ' $new_ips)
    added_ok=1
    added=0
    for ip in $new_ips; do
        case " $old_list " in *" $ip "*) continue ;; esac
        if LD_LIBRARY_PATH= ndmc -c "ip host $h $ip" >/dev/null 2>&1; then
            log "  + $h $ip"
            added=1
            changes=$((changes + 1))
            builtin_host "$h" || printf '%s %s\n' "$h" "$ip" >> "$probe_dir/owned"
        else
            log "  FAIL add $h $ip"
            added_ok=0
        fi
    done
    [ "$added_ok" = 1 ] || continue
    if [ "$added" = 0 ] && ! awk -v h="$h" '$1==h {ok=1;exit} END{exit !ok}' "$probe_dir/direct"; then
        # Revalidation of an existing pin is not a replacement for its neighbours.
        continue
    fi
    if [ "$action" = refresh ] && ! builtin_host "$h"; then retire_media=yes; fi
    if [ "$(printf '%s\n' $new_ips | sort -u)" = "$(printf '%s\n' "$old_ips" | sort -u)" ]; then
        log "unchanged $h"
        continue
    fi
    for ip in $old_ips; do
        case " $new_list " in *" $ip "*) continue ;; esac
        if ! builtin_host "$h" && ! grep -Fxq "$h $ip" "$probe_dir/owned"; then continue; fi
        grep -Fxq "$h $ip" "$probe_dir/foreign" && continue
        if LD_LIBRARY_PATH= ndmc -c "no ip host $h $ip" >/dev/null 2>&1; then
            log "  - $h $ip"
            changes=$((changes + 1))
            touched_ips="$touched_ips $ip"
        else
            log "  FAIL remove $h $ip"
        fi
    done
done

if [ "$retire_media" = yes ] && [ -n "$observed_hosts" ]; then
    while read -r h ip; do
        case " $observed_hosts " in *" $h "*) continue ;; esac
        grep -Fxq "$h $ip" "$probe_dir/foreign" && continue
        if LD_LIBRARY_PATH= ndmc -c "no ip host $h $ip" >/dev/null 2>&1; then
            log "  - устаревший CDN $h $ip"
            changes=$((changes + 1))
            touched_ips="$touched_ips $ip"
        fi
    done < "$probe_dir/owned"
fi

if [ "$changes" -gt 0 ]; then
    if LD_LIBRARY_PATH= ndmc -c "system configuration save" >/dev/null 2>&1; then
        log "ndmc config saved"
    else
        log "WARN: ndmc config save failed"
    fi
fi
if ! LD_LIBRARY_PATH= ndmc -c "show running-config" > "$probe_dir/current" || [ ! -s "$probe_dir/current" ]; then
    update_pending "$probe_dir/covered" || log "FAIL: не удалось сохранить список имён для повтора"
    log "FAIL: не удалось подтвердить DNS-записи NDM"
    exit 1
fi
if [ -n "$touched_ips" ]; then
    for ip in $(printf '%s\n' $touched_ips | sort -u); do
        if ! awk -v ip="$ip" '$1=="ip" && $2=="host" && $4==ip {used=1} END {exit !used}' "$probe_dir/current"; then
            conntrack -D -d "$ip" >/dev/null 2>&1 || true
        fi
    done
fi

write_state() {
    local dest="$1" file="$2" tmp
    if [ ! -s "$file" ]; then rm -f "$dest"; return $?; fi
    if cmp -s "$file" "$dest"; then return 0; fi
    tmp=$(mktemp "$dest.XXXXXX") || return 1
    if cat "$file" > "$tmp" && mv -f "$tmp" "$dest"; then return 0; fi
    rm -f "$tmp"
    return 1
}

awk 'FILENAME==ARGV[1] { if(NF==2) owned[$1 SUBSEP $2]=1; next }
    $1=="ip" && $2=="host" && ($3 SUBSEP $4 in owned) && !seen[$3 SUBSEP $4]++ { print $3,$4 }
' "$probe_dir/owned" "$probe_dir/current" > "$probe_dir/owned.next"
write_state "$MEDIA_OWNED" "$probe_dir/owned.next" || log "WARN: не удалось сохранить свои CDN-записи"

awk 'FILENAME==ARGV[1] { if(NF==2) verified[$1 SUBSEP $2]=1; next }
    $1=="ip" && $2=="host" && ($3 SUBSEP $4 in verified) { print $3 }
' "$probe_dir/verified" "$probe_dir/current" >> "$probe_dir/covered"
update_pending "$probe_dir/covered" || { log "FAIL: не удалось сохранить список имён для повтора"; exit 1; }

# A targeted retry must not reset the timestamps of untouched pairs.
now=$(date +%s)
old_verified=/dev/null
[ ! -r "$VERIFIED_STATE" ] || old_verified=$VERIFIED_STATE
awk -v now="$now" -v hosts="$HOSTS" -v retry="$action" '
    BEGIN {n=split(hosts,names,/ +/);for(i=1;i<=n;i++) requested[names[i]]=1}
    FILENAME==ARGV[1] {if(NF==2 && !seen[$1 SUBSEP $2]++) print $1,$2,now; next}
    retry=="retry" && NF==3 && !($1 in requested) {print}
' "$probe_dir/verified" "$old_verified" > "$probe_dir/verified.next" &&
    write_state "$VERIFIED_STATE" "$probe_dir/verified.next" || log "WARN: не удалось сохранить результаты проверки Meta"

log "=== refresh done: $changes record change(s) ==="
exit 0
