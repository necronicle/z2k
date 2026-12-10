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
ready=0
[ ! -e "$SB/retry" ] || ready=1
printf '%s\n' "$body" | awk -F'"' -v ready="$ready" '
    BEGIN {printf "{\"results\":{"}
    { for(i=4;i<=NF;i+=2) {
        printf "%s\"%s\":[",sep,$i;sep=","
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

builtins='instagram.com www.instagram.com graph.instagram.com api.instagram.com i.instagram.com instagram.c10r.instagram.com static.cdninstagram.com scontent.cdninstagram.com static.xx.fbcdn.net scontent.xx.fbcdn.net web.whatsapp.com www.whatsapp.com scontent.whatsapp.net graph.whatsapp.com v.whatsapp.com static.whatsapp.net mmg.whatsapp.net pps.whatsapp.net'
actual=$(sed -n '1p' "$SB/requests" | awk -F'"' '{for(i=4;i<=NF;i+=2) {printf "%s%s",sep,$i;sep=" "}}')
[ "$actual" = "$builtins scontent-edge1.xx.fbcdn.net video-edge2.cdninstagram.com test-gateway.instagram.com edge.whatsapp.com" ]
printf '[PASS] All 18 built-ins and valid observed names reached the VPS\n'

pending="$SB/router/.z2k-meta-dns-pending"
owned="$SB/router/.z2k-meta-media-owned"
status="$SB/router/.z2k-meta-dns-status"
grep -Fxq 'ip host instagram.com 57.144.10.10' "$SB/ndm"
grep -Fxq 'ip host i.instagram.com 57.144.222.192' "$SB/ndm"
grep -Fxq 'ip host i.instagram.com 57.144.10.12' "$SB/ndm"
! grep -Fxq 'ip host i.instagram.com 57.144.10.11' "$SB/ndm" || exit 1
awk '/^ip host i.instagram.com 57.144.222.192$/{added=1} /^no ip host i.instagram.com 57.144.10.11$/{if(!added)exit 1; removed=1} END{if(!removed)exit 1}' "$SB/ndm-commands"
grep -Fxq 'ip host static.whatsapp.net 109.120.146.246' "$SB/ndm"
! grep -Eq '(static|mmg|pps)\.whatsapp\.net 57\.144\.|1\.2\.3\.4|57\.144\.700\.1|057\.144\.1\.1' "$SB/ndm" || exit 1
[ ! -e "$SB/tls" ]
printf '[PASS] Empty Instagram apex did not block the API; user and relay pins survived and invalid IPs were rejected\n'

grep -Fxq 'ip host test-gateway.instagram.com 57.144.248.192' "$SB/ndm"
grep -Fxq 'test-gateway.instagram.com 57.144.248.192' "$owned"
grep -Fxq 'ip host edge.whatsapp.com 57.144.248.192' "$SB/ndm"
! grep -Fxq 'ip host scontent-retired.xx.fbcdn.net 57.144.244.192' "$SB/ndm" || exit 1
grep -Fxq 'ip host scontent-retired.xx.fbcdn.net 57.144.222.192' "$SB/ndm"
grep -Fxq 'ip host video-shared.xx.fbcdn.net 57.144.248.192' "$SB/ndm"
[ "$(tr '\n' ' ' < "$pending")" = 'instagram.com video-edge2.cdninstagram.com ' ]
grep -Fxq 'result=partial' "$status"
grep -Fxq 'ip host video-edge2.cdninstagram.com 57.144.10.15' "$SB/ndm"

touch "$SB/retry"
sh "$REFRESH" retry
[ "$(tail -1 "$SB/requests")" = '{"hosts":["instagram.com","video-edge2.cdninstagram.com"]}' ]
[ ! -e "$pending" ]
grep -Fxq 'ip host video-edge2.cdninstagram.com 57.144.248.192' "$SB/ndm"
grep -Fxq 'result=ok' "$status"
! grep -Fxq 'ip host video-edge2.cdninstagram.com 57.144.10.15' "$SB/ndm" || exit 1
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
touch "$SB/empty"

# Fourteen short observations fill the name limit; long ones hit the byte limit.
awk 'BEGIN {for(i=1;i<=20;i++) print "service-" i ".instagram.com"}' > "$SB/observed"
if sh "$REFRESH"; then exit 1; fi
tail -1 "$SB/requests" | awk -F'"' 'NF==67 && length<=2048 {ok=1} END{exit !ok}'
awk 'BEGIN {
    for(i=1;i<=60;i++) label=label "a"
    for(i=1;i<=14;i++) print i "." label "." label "." label "." label ".fbcdn.net"
    print "short.meta.fbcdn.net"
}' > "$SB/observed"
if sh "$REFRESH"; then exit 1; fi
tail -1 "$SB/requests" | awk -F'"' 'NF<67 && length<=2048 && /"short.meta.fbcdn.net"/ {ok=1} END{exit !ok}'
cmp "$SB/before" "$SB/ndm"
printf '[PASS] Request respects both VPS limits and admits later names that fit\n'

# Budget exclusions are not expired observations.
sent=$(tail -1 "$SB/requests")
omitted=$(awk -v sent="$sent" '
    BEGIN {n=split(sent, names, "\""); for(i=4;i<=n;i+=2) requested[names[i]]=1}
    !($0 in requested) {print; exit}
' "$SB/observed")
[ -n "$omitted" ]
printf 'ip host %s 57.144.10.44\n' "$omitted" >> "$SB/ndm"
printf '%s 57.144.10.44\n' "$omitted" >> "$owned"
rm -f "$SB/empty"
sh "$REFRESH"
grep -Fxq "ip host $omitted 57.144.10.44" "$SB/ndm"
printf '[PASS] A still-observed name omitted by the request budget keeps its record\n'
