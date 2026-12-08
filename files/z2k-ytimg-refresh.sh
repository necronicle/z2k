#!/bin/sh
# A short-lived DNS override for the thumbnail host only.
set -eu
umask 077
host=i.ytimg.com
url="https://$host/vi/dQw4w9WgXcQ/mqdefault.jpg"
zd=${ZAPRET2_DIR:-/opt/zapret2}
state=${Z2K_YTIMG_STATE_DIR:-/opt/etc/z2k/ytimg}
mode=${1:-check}
case "$mode" in check|remove) ;; *) exit 2 ;; esac
[ "$mode" != remove ] || [ -d "$state" ] || exit 0
mkdir -p "$state"
exec 9>> "$state/lock"
command -v flock >/dev/null 2>&1 || { echo "ytimg: нужен пакет Entware flock" >&2; exit 1; }
flock -w 120 9 || exit 1
work=$(mktemp -d "${TMPDIR:-/tmp}/z2k-ytimg.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

printf '\377\330\377' > "$work/jpeg-start"
printf '\377\331' > "$work/jpeg-end"

ndm() { LD_LIBRARY_PATH='' ndmc -c "$1"; }
records() {
    ndm 'show running-config' > "$work/config" || return 1
    [ -s "$work/config" ] || return 1
    awk -v h="$host" '$1=="ip" && $2=="host" && tolower($3)==h {print $4}' "$work/config"
}
fetch_thumbnail() {
    if [ -n "${1:-}" ]; then set -- --resolve "$host:443:$1"; else set --; fi
    status=$(curl -q -4 --noproxy '*' -s --connect-timeout 3 --max-time 7 \
        --max-filesize 262144 "$@" -o "$work/image" -w '%{http_code}' "$url") || return 1
    [ "$status" = 200 ] &&
        head -c 3 "$work/image" | cmp -s - "$work/jpeg-start" &&
        tail -c 2 "$work/image" | cmp -s - "$work/jpeg-end"
}
# Parse only the answer section, never the resolver address printed above Name.
dns_candidates() {
    for resolver in 1.1.1.1 8.8.8.8; do
        nslookup -type=A -timeout=2 -retry=1 "$host" "$resolver" 2>/dev/null | awk '
            /^Name:/ {answer=1}
            answer && /^Address([[:space:]]+[0-9]+)?:/ {
                ip=($1=="Address:" ? $2 : $3)
                if (ip ~ /^[0-9.]+$/) {print ip; if (++n==2) exit}
            }'
    done
    printf '%s\n' 142.251.154.13 142.251.147.6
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
if [ -n "$owned" ]; then
    if [ "$expires" = 0 ] && [ "$current" = "$owned" ] && [ "$mode" = check ]; then
        # Retry an interrupted add/save before treating the entry as committed.
        save
        expires=$(( $(date +%s) + 21600 ))
        remember "$owned" "$expires"
    fi
    now=$(date +%s)
    if [ "$current" = "$owned" ] && [ "$mode" = check ] && [ "$now" -lt "$expires" ]; then
        if fetch_thumbnail "$owned" || fetch_thumbnail "$owned"; then exit 0; fi
    fi
    # Test the actual router resolver without its own override. Do not save
    # this transient removal until we've selected the resulting configuration.
    ndm "no ip host $host $owned" >/dev/null || exit 1
    current=$(records) || exit 1
    if printf '%s\n' "$current" | grep -Fxq "$owned"; then exit 1; fi
fi
if [ -n "$current" ] || [ "$mode" = remove ]; then
    if [ -n "$owned" ]; then save || exit 1; rm -f "$state/owner"; fi
    exit 0
fi
chosen=''
if [ -n "$owned" ] && fetch_thumbnail && fetch_thumbnail; then
    echo "$host: обычный DNS снова работает"
elif [ -n "$owned" ] && fetch_thumbnail "$owned" && fetch_thumbnail "$owned"; then
    chosen=$owned
else
    # Try independent DNS answers
    # and the two addresses reported on affected lines. All require HTTPS.
    dns_candidates | public_v4 > "$work/candidates"
    while read -r ip; do
        if fetch_thumbnail "$ip" && fetch_thumbnail "$ip"; then chosen=$ip; break; fi
    done < "$work/candidates"
fi

# A manual entry may have appeared while the network probes were running.
current=$(records) || exit 1
if [ -n "$current" ] || [ -z "$chosen" ]; then
    if [ -n "$owned" ]; then save || exit 1; rm -f "$state/owner"; fi
    exit 0
fi
remember "$chosen" 0
ndm "ip host $host $chosen" >/dev/null || exit 1
current=$(records) || exit 1
printf '%s\n' "$current" | grep -Fxq "$chosen" || exit 1
save
remember "$chosen" "$(( $(date +%s) + 21600 ))"
echo "$host: закреплён проверенный IPv4 $chosen"
