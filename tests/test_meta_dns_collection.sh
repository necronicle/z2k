#!/bin/sh
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SB=$(mktemp -d "${TMPDIR:-/tmp}/meta-collection.XXXXXX")
trap 'rm -rf "$SB"' EXIT
export SB
mkdir -p "$SB/bin" "$SB/router/lists"
cp "$ROOT/files/lists/meta-ranges.txt" "$SB/router/lists/"
printf 'Z2K_INSTA_DNS=1\n' > "$SB/router/config"
cat > "$SB/observed" <<'INPUT'
scontent-edge1.xx.fbcdn.net
video-edge2.cdninstagram.com
scontent-edge1.xx.fbcdn.net
scontent--bogus-.fbcdn.net
scontent-edge3.attacker.invalid
INPUT
cat > "$SB/ndm" <<'INPUT'
system name test
ip host static.whatsapp.net 109.120.146.246
ip host scontent-retired.xx.fbcdn.net 57.144.244.192
ip host scontent-retired.xx.fbcdn.net 57.144.222.192
ip host video-shared.xx.fbcdn.net 57.144.248.192
INPUT
printf '%s\n' 'scontent-retired.xx.fbcdn.net 57.144.244.192' \
    'video-shared.xx.fbcdn.net 57.144.248.192' > "$SB/router/.z2k-meta-media-owned"
printf '%s\n' 'video-shared.xx.fbcdn.net 57.144.248.192' > "$SB/d2k"
export Z2K_D2K_PINS="$SB/d2k"

cat > "$SB/bin/curl" <<'STUB'
#!/bin/sh
case "$*" in
    *':9443/resolve'*) ;;
    *) exit 1 ;;
esac
while [ "$#" -gt 0 ]; do
    if [ "$1" = --data ]; then shift; body=$1; break; fi
    shift
done
printf '%s\n' "$body" >> "$SB/requests"
ready=0
[ ! -e "$SB/retry" ] || ready=1
printf '%s\n' "$body" | awk -F'"' -v ready="$ready" '
    BEGIN {printf "{\"results\":{"}
    { for(i=4;i<=NF;i+=2) {
        printf "%s\"%s\":[",sep,$i;sep=","
        if($i=="i.instagram.com") printf "\"57.144.222.192\",\"1.2.3.4\","
        if($i!="video-edge2.cdninstagram.com" || ready) printf "\"57.144.248.192\""
        printf "]"
    } }
    END{print "}}"}'
STUB
cat > "$SB/bin/openssl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$SB/tls"
[ "$1" = s_client ] && [ "$2" = -connect ] &&
[ "$4" = -servername ] && [ "${3%:443}" = "$5" ] &&
[ "$6" = -verify_hostname ] && [ "$8" = -verify_return_error ] &&
[ "$9" = -tls1_2 ] || exit 1
printf 'Verification: OK\n' >&2
[ "$5" != 57.144.222.192 ]
STUB
cat > "$SB/bin/ndmc" <<'STUB'
#!/bin/sh
printf '%s\n' "$2" >> "$SB/ndm-commands"
case "$2" in
    'show running-config') cat "$SB/ndm" ;;
    'ip host '*) printf '%s\n' "$2" >> "$SB/ndm" ;;
    'no ip host '*)
        grep -Fvx "${2#no }" "$SB/ndm" > "$SB/ndm.new" || :
        mv "$SB/ndm.new" "$SB/ndm"
        ;;
    'system configuration save') : ;;
    *) exit 1 ;;
esac
STUB
cat > "$SB/bin/conntrack" <<'STUB'
#!/bin/sh
exit 0
STUB
chmod +x "$SB/bin/"*
export ZAPRET2_DIR="$SB/router" CONFIG_FILE="$SB/router/config"
export Z2K_META_HOSTS_FILE="$SB/observed" Z2K_STUB_PATH="$SB/bin" LOG_FILE="$SB/refresh.log"
REFRESH="$ROOT/files/z2k-insta-ip-refresh.sh"
sh "$REFRESH"

builtins='instagram.com www.instagram.com graph.instagram.com api.instagram.com i.instagram.com instagram.c10r.instagram.com static.cdninstagram.com scontent.cdninstagram.com static.xx.fbcdn.net scontent.xx.fbcdn.net web.whatsapp.com www.whatsapp.com scontent.whatsapp.net graph.whatsapp.com v.whatsapp.com static.whatsapp.net mmg.whatsapp.net pps.whatsapp.net'
actual=$(sed -n '1p' "$SB/requests" | awk -F'"' '{for(i=4;i<=NF;i+=2) {printf "%s%s",sep,$i;sep=" "}}')
[ "$actual" = "$builtins scontent-edge1.xx.fbcdn.net video-edge2.cdninstagram.com" ]
printf '[PASS] All 18 D2K hostnames and only valid observed CDN names were requested\n'

state="$SB/router/.z2k-meta-dns-verified"
pending="$SB/router/.z2k-meta-dns-pending"
owned="$SB/router/.z2k-meta-media-owned"
awk -v hosts="$builtins" '
    { covered[$1]=1 }
    END {
        n=split(hosts,h," ")
        for(i=1;i<=n;i++) if (!(h[i] in covered)) exit 1
    }' "$state"
grep -Fxq 'ip host static.whatsapp.net 109.120.146.246' "$SB/ndm"
! grep -Eq '(static|mmg|pps)\.whatsapp\.net 57\.144\.' "$SB/ndm" || exit 1
! grep -Fq '1.2.3.4' "$SB/tls" || exit 1
! grep -Fq 'i.instagram.com 57.144.222.192' "$state" || exit 1
printf '[PASS] Every family gets numeric-SNI and exact certificate checks; mobile relay pins stay owned\n'

grep -Fxq 'ip host scontent-edge1.xx.fbcdn.net 57.144.248.192' "$SB/ndm"
grep -Fxq 'scontent-edge1.xx.fbcdn.net 57.144.248.192' "$owned"
! grep -Fxq 'ip host scontent-retired.xx.fbcdn.net 57.144.244.192' "$SB/ndm" || exit 1
grep -Fxq 'ip host scontent-retired.xx.fbcdn.net 57.144.222.192' "$SB/ndm"
grep -Fxq 'ip host video-shared.xx.fbcdn.net 57.144.248.192' "$SB/ndm"
[ "$(cat "$pending")" = video-edge2.cdninstagram.com ]
printf '[PASS] Added the working CDN name, retired only the owned obsolete pair, and queued only the miss\n'

awk '$1=="i.instagram.com" {$3=1600000000} {print}' "$state" > "$SB/old-stamps"
mv "$SB/old-stamps" "$state"
touch "$SB/retry"
sh "$REFRESH" retry
[ "$(tail -1 "$SB/requests")" = '{"hosts":["video-edge2.cdninstagram.com"]}' ]
[ ! -e "$pending" ]
grep -Fxq 'ip host video-edge2.cdninstagram.com 57.144.248.192' "$SB/ndm"
grep -Fxq 'i.instagram.com 57.144.248.192 1600000000' "$state"
printf '[PASS] Targeted retry installs the missing pair and keeps timestamps of previously verified names\n'
