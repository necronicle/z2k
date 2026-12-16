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
uuid-netseer-ipaddr-assoc.xz.fbcdn.net
random.cdninstagram.com
scontent-edge1.xx.fbcdn.net
video-edge2.cdninstagram.com
test-gateway.instagram.com
edge.whatsapp.com
i.instagram.com
notinstagram.com
edge.instagram.com.example.org
scontent-edge1.xx.fbcdn.net
scontent--bogus-.fbcdn.net
scontent-edge3.attacker.invalid
INPUT
cat > "$SB/ndm" <<'INPUT'
system name test
ip host instagram.c10r.instagram.com 57.144.248.192
ip host uuid-netseer-ipaddr-assoc.xz.fbcdn.net 57.144.10.1
ip host www.facebook.com 192.0.2.1
ip host g.whatsapp.net 192.0.2.2
ip host www.facebook.com.example.org 192.0.2.3
ip host notinstagram.com 192.0.2.4
ip host other.cdn.example 192.0.2.5
ip host static.whatsapp.net 109.120.146.246
ip host instagram.com 57.144.10.10
ip host i.instagram.com 57.144.10.11
ip host i.instagram.com 57.144.10.12
ip host scontent-retired.xx.fbcdn.net 57.144.244.192
ip host scontent-retired.xx.fbcdn.net 57.144.222.192
ip host video-shared.xx.fbcdn.net 57.144.248.192
ip host video-edge2.cdninstagram.com 57.144.10.15
INPUT
printf '%s\n' 'scontent-retired.xx.fbcdn.net 57.144.244.192' \
    'video-shared.xx.fbcdn.net 57.144.248.192' 'i.instagram.com 57.144.10.11' \
    'video-edge2.cdninstagram.com 57.144.10.15' > "$SB/router/.z2k-meta-media-owned"
printf '%s\n' 'video-shared.xx.fbcdn.net 57.144.248.192' > "$SB/d2k"
export Z2K_D2K_PINS="$SB/d2k"

cat > "$SB/bin/curl" <<'STUB'
#!/bin/sh
if [ "$1" = -q ]; then
    case "$*" in
        *:443:57.144.10.11\ *) exit 28 ;;
        *instagram.com:443:57.144.*)
            if [ -f "$SB/many" ]; then
                case "$*" in *" instagram.com:443:"*) case "$*" in *:443:57.144.10.8\ *) :;; *) exit 28;; esac;; esac
            fi ;;
    esac
    printf '0.120 0.000 0'
    exit 35
fi
case "$*" in
    *':9443/resolve'*) ;;
    *) exit 1 ;;
esac
while [ "$#" -gt 0 ]; do
    if [ "$1" = --data ]; then shift; body=$1; break; fi
    shift
done
printf '%s\n' "$body" >> "$SB/requests"
[ ! -e "$SB/outage" ] || exit 1
if [ -e "$SB/empty" ]; then printf '{"results":{}}\n'; exit 0; fi
if [ -e "$SB/malformed" ]; then printf '{"results":{"i.instagram.com":[bad,"57.144.10.77"]}}\n'; exit 0; fi
if [ -e "$SB/many" ]; then
    printf '%s\n' '{"results":{"instagram.com":["1.2.3.4","57.144.10.1","57.144.10.1","57.144.10.2","57.144.10.3","57.144.10.4","57.144.10.5","57.144.10.6","57.144.10.7","57.144.10.8","57.144.10.9"],"scontent-1.xx.fbcdn.net":["57.144.10.11"]}}'
    exit 0
fi
ready=0
[ ! -e "$SB/retry" ] || ready=1
printf '%s\n' "$body" | awk -F'"' -v ready="$ready" '
    BEGIN {printf "{\"results\":{"}
    { for(i=4;i<=NF;i+=2) {
        printf "%s\"%s\":[",sep,$i;sep=","
        if($i ~ /^scontent-[0-9]/) printf "\"57.144.10.2\",\"57.144.10.3\","
        if($i=="i.instagram.com") printf "\"57.144.222.192\",\"1.2.3.4\",\"57.144.700.1\",\"057.144.1.1\","
        if(($i!="video-edge2.cdninstagram.com" && $i!="instagram.com") || ready) printf "\"57.144.248.192\""
        printf "]"
    } }
    END{print "}}"}'
STUB
cat > "$SB/bin/openssl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$SB/tls"
exit 1
STUB
cat > "$SB/bin/ndmc" <<'STUB'
#!/bin/sh
printf '%s\n' "$2" >> "$SB/ndm-commands"
case "$2" in
    'show running-config') cat "$SB/ndm" ;;
    'ip host '*)
        if [ -f "$SB/reject" ] && [ "$2" = "$(cat "$SB/reject")" ]; then exit 1; fi
        printf '%s\n' "$2" >> "$SB/ndm" ;;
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

builtins='instagram.com www.instagram.com graph.instagram.com api.instagram.com i.instagram.com static.cdninstagram.com scontent.cdninstagram.com static.xx.fbcdn.net scontent.xx.fbcdn.net'
actual=$(sed -n '1p' "$SB/requests" | awk -F'"' '{for(i=4;i<=NF;i+=2) {printf "%s%s",sep,$i;sep=" "}}')
[ "$actual" = "$builtins scontent-edge1.xx.fbcdn.net video-edge2.cdninstagram.com scontent-fra9-1.cdninstagram.com scontent-arn2-1.cdninstagram.com scontent-hel3-1.cdninstagram.com" ]
printf '[PASS] Fixed and observed names plus regional reserves reached the VPS\n'

! grep -Eq 'netseer|192[.]0[.]2[.]1$' "$SB/ndm" || exit 1
grep -Fxq 'ip host g.whatsapp.net 192.0.2.2' "$SB/ndm"
[ "$(grep -c '192[.]0[.]2[.][345]$' "$SB/ndm")" = 3 ]
pending="$SB/router/.z2k-meta-dns-pending"
owned="$SB/router/.z2k-meta-media-owned"
status="$SB/router/.z2k-meta-dns-status"
grep -Fxq 'ip host instagram.com 57.144.10.10' "$SB/ndm"
! grep -Fxq 'ip host i.instagram.com 57.144.248.192' "$SB/ndm" || exit 1
grep -Fxq 'ip host i.instagram.com 57.144.222.192' "$SB/ndm"
! grep -Fxq 'ip host i.instagram.com 57.144.10.12' "$SB/ndm" || exit 1
! grep -Fxq 'ip host i.instagram.com 57.144.10.11' "$SB/ndm" || exit 1
awk '/^ip host i.instagram.com 57.144.222.192$/{added=1} /^no ip host i.instagram.com 57.144.10.11$/{if(!added)exit 1; removed=1} END{if(!removed)exit 1}' "$SB/ndm-commands"
grep -Fxq 'ip host static.whatsapp.net 109.120.146.246' "$SB/ndm"
! grep -Eq '(static|mmg|pps)\.whatsapp\.net 57\.144\.|1\.2\.3\.4|57\.144\.700\.1|057\.144\.1\.1' "$SB/ndm" || exit 1
[ ! -e "$SB/tls" ]
printf '[PASS] Empty Instagram apex did not block the API; relay pins survived and invalid IPs were rejected\n'

! grep -Eq 'ip host (test-gateway|instagram[.]c10r)[.]instagram[.]com ' "$SB/ndm" || exit 1
grep -Fxq 'video-edge2.cdninstagram.com 57.144.10.15' "$owned"
if grep -q 'ip host edge.whatsapp.com ' "$SB/ndm"; then exit 1; fi
! grep -Fxq 'ip host scontent-retired.xx.fbcdn.net 57.144.244.192' "$SB/ndm" || exit 1
! grep -Fxq 'ip host scontent-retired.xx.fbcdn.net 57.144.222.192' "$SB/ndm" || exit 1
grep -Fxq 'ip host video-shared.xx.fbcdn.net 57.144.248.192' "$SB/ndm"
[ "$(tr '\n' ' ' < "$pending")" = 'instagram.com video-edge2.cdninstagram.com ' ]
grep -Fxq 'result=partial' "$status"
grep -Fxq 'ip host video-edge2.cdninstagram.com 57.144.10.15' "$SB/ndm"

cp "$pending" "$SB/expected-pending"
printf 'stale.whatsapp.net\n' > "$pending"
cp "$SB/requests" "$SB/prior-requests"
sh "$REFRESH" retry
cmp "$SB/prior-requests" "$SB/requests"
[ ! -e "$pending" ]
cp "$SB/expected-pending" "$pending"
printf '%s\n' instagram.c10r.instagram.com video-edge2.cdninstagram.com instagram.com >> "$pending"
touch "$SB/retry"
sh "$REFRESH" retry
[ "$(tail -1 "$SB/requests")" = '{"hosts":["instagram.com","video-edge2.cdninstagram.com","scontent-fra9-1.cdninstagram.com","scontent-arn2-1.cdninstagram.com","scontent-hel3-1.cdninstagram.com"]}' ]
[ ! -e "$pending" ]
grep -Fxq 'ip host instagram.com 57.144.248.192' "$SB/ndm"
grep -Fxq 'result=ok' "$status"
grep -Fxq 'ip host video-edge2.cdninstagram.com 57.144.10.15' "$SB/ndm"
printf '[PASS] Retry requested just the missing names\n'

last=$(grep '^last_success=' "$status")
cp "$SB/ndm" "$SB/before"
touch "$SB/empty"
if sh "$REFRESH"; then exit 1; fi
cmp "$SB/before" "$SB/ndm"
grep -Fxq 'result=empty' "$status"
grep -Fxq "$last" "$status"
touch "$SB/outage"
if sh "$REFRESH"; then exit 1; fi
cmp "$SB/before" "$SB/ndm"
grep -Fxq 'result=vps_error' "$status"
grep -Fxq "$last" "$status"
printf '[PASS] Empty response and outage preserved existing pins and last success\n'

# A malformed array must not apply an otherwise valid Meta IPv4.
rm -f "$SB/empty" "$SB/outage"
touch "$SB/malformed"
if sh "$REFRESH"; then exit 1; fi
cmp "$SB/before" "$SB/ndm"
grep -Fxq 'result=vps_error' "$status"
rm -f "$SB/malformed"
# Old observations and retries must not repopulate random CDN names.
noise=abc-netseer-ipaddr-assoc.xz.fbcdn.net
echo "$noise" > "$SB/observed"
echo "ip host $noise 192.0.2.9" >> "$SB/ndm"
echo "$noise 192.0.2.9" >> "$owned"
echo "$noise" > "$pending"
echo 'i.instagram.com' >> "$pending"
sh "$REFRESH" retry
tail -1 "$SB/requests" | grep -Fxq '{"hosts":["i.instagram.com"]}'
grep -Fq "$noise" "$SB/ndm"
sh "$REFRESH"
! grep -Fq "$noise" "$SB/ndm" || exit 1
! grep -Fq "$noise" "$owned" || exit 1
: > "$SB/ndm-commands"
sh "$REFRESH"
! grep -q 'configuration save' "$SB/ndm-commands" || exit 1
printf '[PASS] Noise-only refresh cleaned old records once, retry did not retire names\n'

# Even persisted names and a large response cannot expand the allowlist.
printf '%s\n' scontent-1.xx.fbcdn.net instagram.c10r.instagram.com > "$SB/observed"
touch "$SB/many"
sh "$REFRESH"
[ "$(grep -Fc 'ip host instagram.com ' "$SB/ndm")" = 1 ]
grep -Fxq 'ip host instagram.com 57.144.10.8' "$SB/ndm"
! grep -Eq 'ip host (scontent-1.xx.fbcdn.net|instagram.c10r.instagram.com) |ip host instagram.com 57.144.10.9$' "$SB/ndm" || exit 1
printf '[PASS] One reachable IPv4, with up to eight native candidates\n'

rm -f "$SB/many"
for round in 1 2 3; do
    for index in 1 2 3 4 5; do
        echo "scontent-$index-$round.xx.fbcdn.net"
    done > "$SB/observed"
    sh "$REFRESH"
    [ "$(grep -Ec '^ip host scontent-[0-9]+-[0-9]+[.]xx[.]fbcdn[.]net ' "$SB/ndm")" = 4 ]
    for index in 1 2 3 4; do
        grep -Fxq "ip host scontent-$index-$round.xx.fbcdn.net 57.144.10.2" "$SB/ndm"
    done
done
: > "$SB/ndm-commands"
sh "$REFRESH"
! grep -q 'configuration save' "$SB/ndm-commands" || exit 1
echo 'PASS: three rotations keep only four media names and repeat is idempotent'
