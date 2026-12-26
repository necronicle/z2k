#!/bin/sh
# A short-lived DNS override for the thumbnail host only.
set -eu
umask 077
host=i.ytimg.com
url="https://$host/vi/dQw4w9WgXcQ/mqdefault.jpg"
zd=${ZAPRET2_DIR:-/opt/zapret2}
if [ -f "$zd/.z2k-openwrt" ]; then
    . "$zd/lib/openwrt/env.sh"
    . "$zd/lib/openwrt/dns.sh"
    ow_dns_enabled || exit 1
fi
state=${Z2K_YTIMG_STATE_DIR:-/opt/etc/z2k/ytimg}
mode=${1:-check}
if [ "$mode" = check ] && [ -s /tmp/z2k-media/pid ]; then
    pid=$(cat /tmp/z2k-media/pid)
    case "$pid" in ''|*[!0-9]*) ;; *) kill -0 "$pid" 2>/dev/null && exit 0 ;; esac
fi
case "$mode" in check|remove|candidates|apply|restore) ;; *) exit 2 ;; esac
[ "$mode" != remove ] || [ -d "$state" ] || exit 0
mkdir -p "$state"
exec 9>> "$state/lock"
command -v flock >/dev/null 2>&1 || { echo "ytimg: нужен пакет Entware flock" >&2; exit 1; }
if [ "${Z2K_PLATFORM:-}" = openwrt ]; then
    tries=0
    until busybox flock -n 9; do
        [ "$tries" -lt 120 ] || exit 1
        tries=$((tries+1))
        sleep 1
    done
else
    flock -w 120 9 || exit 1
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/z2k-ytimg.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

printf '\377\330\377' > "$work/jpeg-start"
printf '\377\331' > "$work/jpeg-end"

ndm() {
    if [ "${Z2K_PLATFORM:-}" = openwrt ]; then ow_dns_command "$1"
    else LD_LIBRARY_PATH='' ndmc -c "$1"; fi
}
records() {
    ndm 'show running-config' > "$work/config" || return 1
    [ -s "$work/config" ] || return 1
    awk -v h="$host" '$1=="ip" && $2=="host" && tolower($3)==h {print $4}' "$work/config"
}
fetch_thumbnail() {
    fetch_version 1.2 "$@" && fetch_version 1.3 "$@"
}
fetch_version() {
    local version=$1
    shift
    if [ -n "${1:-}" ]; then set -- --resolve "$host:443:$1"; else set --; fi
    status=$(curl -q -4 "--tlsv$version" --tls-max "$version" --noproxy '*' -s --connect-timeout 3 --max-time 7 \
        --max-filesize 262144 "$@" -o "$work/image" -w '%{http_code}' "$url") || return 1
    [ "$status" = 200 ] &&
        head -c 3 "$work/image" | cmp -s - "$work/jpeg-start" &&
        tail -c 2 "$work/image" | cmp -s - "$work/jpeg-end"
}
# Parse only the answer section, never the resolver address printed above Name.
lookup_v4() {
    if ! nslookup -type=A -timeout=2 -retry=1 "$@" > "$work/lookup" 2>&1; then
        # Entware BusyBox sometimes provides only "nslookup HOST [DNS_SERVER]".
        grep -q 'Usage: nslookup' "$work/lookup" || return 1
        if command -v dig >/dev/null 2>&1; then
            local port=53
            case "$1" in -port=*) port=${1#-port=}; shift ;; esac
            if [ -n "${2:-}" ]; then set -- "@$2" "$1"; fi
            dig +short +time=2 +tries=1 -p "$port" "$@" A > "$work/lookup" 2>/dev/null || return 1
            awk '/^[0-9.]+$/ && !seen[$0]++' "$work/lookup"
            return
        fi
        case "$1" in -port=*) return 1 ;; esac
        nslookup "$@" > "$work/lookup" 2>/dev/null || return 1
    fi
    awk '
        /^Name:/ {answer=1}
        answer && /^Address([[:space:]]+[0-9]+)?:/ {
            ip=($1=="Address:" ? $2 : $3)
            if (ip ~ /^[0-9.]+$/ && !seen[ip]++) print ip
        }' "$work/lookup"
}
dns_candidates() {
    for resolver in 1.1.1.1 8.8.8.8; do
        lookup_v4 "$host" "$resolver" | head -n 2
    done
    printf '%s\n' 142.251.154.13 142.251.147.6
}

# Read Keenetic's forwarding configuration, including per-domain upstreams.
# Query the most specific matching zone directly. Every returned address must
# serve the JPEG before we let clients use the ordinary resolver again.
ordinary_dns_works() {
    ndm 'more temp:ndnproxymain.conf' > "$work/dns-config" || return 1
    awk -v host="$host" '
        $1=="dns_server" && $2=="=" {
            zone=tolower($4); sub(/[.]$/, "", zone)
            if ($4=="" || (zone!="" && host!=zone &&
                substr(host,length(host)-length(zone))!="." zone)) next
            if (length(zone)>best) {best=length(zone); count=0}
            if (length(zone)==best) server[++count]=$3
        }
        END {for (i=1;i<=count;i++) print server[i]}
    ' "$work/dns-config" > "$work/upstreams"
    [ -s "$work/upstreams" ] || return 1
    : > "$work/ordinary"
    while IFS= read -r endpoint; do
        case "$endpoint" in
            *.*:*) resolver=${endpoint%:*}; port=${endpoint##*:} ;;
            *) resolver=$endpoint; port=53 ;;
        esac
        case "$port" in ''|*[!0-9]*) return 1 ;; esac
        case "$resolver" in *[!0-9a-fA-F:.]*|'') return 1 ;; esac
        case "$resolver:$port" in 127.*:53|::1:53) return 1 ;; esac
        if [ "$port" = 53 ]; then set -- "$host" "$resolver"
        else set -- "-port=$port" "$host" "$resolver"; fi
        lookup_v4 "$@" > "$work/addresses" || return 1
        [ -s "$work/addresses" ] || return 1
        cat "$work/addresses" >> "$work/ordinary"
    done < "$work/upstreams"
    sort -u "$work/ordinary" > "$work/unique"
    public_v4 < "$work/unique" > "$work/public"
    cmp -s "$work/unique" "$work/public" || return 1
    while IFS= read -r ip; do
        fetch_thumbnail "$ip" || return 1
    done < "$work/public"
}
public_v4() {
    awk -F. 'NF==4 && !seen[$0]++ {
        for (i=1;i<=4;i++) if ($i !~ /^(0|[1-9][0-9]*)$/ || $i>255) next
        if ($1==0 || $1==10 || $1==127 || $1>=224 ||
            ($1==100 && $2>=64 && $2<=127) || ($1==169 && $2==254) ||
            ($1==172 && $2>=16 && $2<=31) || ($1==192 && $2==168) ||
            ($1==198 && ($2==18 || $2==19))) next
        print
    }'
}
remember() {
    printf '%s %s\n' "$1" "$2" > "$state/owner.new"
    mv -f "$state/owner.new" "$state/owner"
}
save() { ndm 'system configuration save' >/dev/null; }

owned=''; expires=0
if [ -s "$state/owner" ]; then
    read -r owned expires < "$state/owner"
    [ -n "$owned" ] && [ "$(printf '%s\n' "$owned" | public_v4)" = "$owned" ] || exit 1
    case "$expires" in ''|*[!0-9]*) exit 1 ;; esac
fi
# Only the media job may commit a pair. Compare the original address under
# the same lock used by periodic recovery. Keep the exact previous address and ownership for rollback.
case "$mode" in
    candidates|apply|restore)
        current=$(records) || exit 1
        snapshot=${owned:--}
        if [ "$current" != "$owned" ]; then
            # Multiple entries and concurrent edits are never collapsed.
            [ -z "$owned" ] && [ -n "$current" ] &&
                [ "$(printf '%s\n' "$current" | public_v4)" = "$current" ] || exit 2
            snapshot=manual:$current
        fi
        if [ "$mode" = candidates ]; then
            echo "$snapshot"
            { printf '%s\n' "$current"; lookup_v4 "$host" || :; dns_candidates; } | public_v4
            exit 0
        fi
        [ "${2:-}" = "$snapshot" ] || exit 2
        candidate=${3:-}
        manual_restore=0
        case "$mode:$candidate" in
            restore:manual:*) candidate=${candidate#manual:}; manual_restore=1 ;;
        esac
        owned=$current
        if [ "$candidate" = - ] && [ "$mode" = restore ]; then
            candidate=''
        else
            [ -n "$candidate" ] && [ "$(printf '%s\n' "$candidate" | public_v4)" = "$candidate" ] || exit 1
        fi
        [ "$candidate" != "$owned" ] || exit 0
        change_pair() {
            if [ -n "$candidate" ]; then
                ndm "ip host $host $candidate" >/dev/null || return 1
                records | grep -Fxq "$candidate" || return 1
            fi
            if [ -n "$owned" ]; then ndm "no ip host $host $owned" >/dev/null || return 1; fi
            actual=$(records) || return 1
            [ "$actual" = "$candidate" ] && save || return 1
            if [ -n "$candidate" ] && [ "$manual_restore" = 0 ]; then remember "$candidate" "$(( $(date +%s) + 21600 ))"
            else rm -f "$state/owner"; fi
        }
        if ! change_pair; then
            if [ -n "$owned" ] && ! records | grep -Fxq "$owned"; then ndm "ip host $host $owned" >/dev/null || exit 1; fi
            if [ -n "$candidate" ]; then ndm "no ip host $host $candidate" >/dev/null || :; fi
            save || exit 1
            exit 1
        fi
        exit 0 ;;
esac
if [ "$mode" = check ]; then
    [ -s "$zd/config" ] || exit 0
    if grep -Eq '^(ENABLED|Z2K_CATEGORY_YOUTUBE)=0$' "$zd/config"; then mode=remove; fi
fi
if [ -z "$owned" ]; then
    [ "$mode" != remove ] || exit 0
    # On a healthy line this is the only network operation.
    if fetch_thumbnail || fetch_thumbnail; then exit 0; fi
fi
current=$(records) || exit 1
if [ -n "$owned" ] && ! printf '%s\n' "$current" | grep -Fxq "$owned"; then
    # The user removed/replaced our entry, or a previous run was interrupted.
    save || exit 1
    rm -f "$state/owner"
    exit 0
fi
if [ -n "$owned" ] && [ "$expires" = 0 ] && [ "$current" = "$owned" ] && [ "$mode" = check ]; then
    # Retry an interrupted add/save before treating the entry as committed.
    save
    expires=$(( $(date +%s) + 21600 ))
    remember "$owned" "$expires"
fi

release_owned() {
    ndm "no ip host $host $owned" >/dev/null || return 1
    current=$(records) || return 1
    if printf '%s\n' "$current" | grep -Fxq "$owned"; then return 1; fi
    save || return 1
    rm -f "$state/owner"
}

if [ -n "$owned" ]; then
    if [ "$current" != "$owned" ] || [ "$mode" = remove ]; then
        release_owned
        exit 0
    fi
    now=$(date +%s)
    healthy=0
    if fetch_thumbnail "$owned" || fetch_thumbnail "$owned"; then
        [ "$now" -ge "$expires" ] || exit 0
        healthy=1
    fi
    if ordinary_dns_works; then
        current=$(records) || exit 1
        [ "$current" = "$owned" ] || exit 0
        release_owned
        echo "$host: обычный DNS снова работает"
        exit 0
    fi
    if [ "$healthy" = 1 ]; then
        current=$(records) || exit 1
        [ "$current" = "$owned" ] || exit 0
        remember "$owned" "$((now + 21600))"
        exit 0
    fi
elif [ -n "$current" ] || [ "$mode" = remove ]; then
    exit 0
fi
chosen=''
dns_candidates | public_v4 > "$work/candidates"
while read -r ip; do
    if fetch_thumbnail "$ip"; then chosen=$ip; break; fi
done < "$work/candidates"

# Keep the existing entry throughout the probes and recheck ownership before
# applying a verified replacement. If none worked, leave state intact.
[ -n "$chosen" ] || exit 0
current=$(records) || exit 1
[ "$current" = "$owned" ] || exit 0
if [ "$chosen" = "$owned" ]; then
    remember "$owned" "$(( $(date +%s) + 21600 ))"
    exit 0
fi
if [ -n "$owned" ]; then
    ndm "no ip host $host $owned" >/dev/null || exit 1
    current=$(records) || exit 1
    [ -z "$current" ] || exit 0
fi
remember "$chosen" 0
ndm "ip host $host $chosen" >/dev/null || exit 1
current=$(records) || exit 1
printf '%s\n' "$current" | grep -Fxq "$chosen" || exit 1
save
remember "$chosen" "$(( $(date +%s) + 21600 ))"
echo "$host: закреплён проверенный IPv4 $chosen"
