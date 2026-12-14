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
ip host i.instagram.com 57.144.248.192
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
        if($i ~ /^scontent-[0-9]/) printf "\"57.144.10.2\",\"57.144.10.3\","
        if($i=="i.instagram.com") printf "\"1.2.3.4\",\"57.144.700.1\",\"057.144.1.1\",\"57.144.222.192\","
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

builtins='instagram.com www.instagram.com graph.instagram.com api.instagram.com i.instagram.com instagram.c10r.instagram.com static.cdninstagram.com scontent.cdninstagram.com static.xx.fbcdn.net scontent.xx.fbcdn.net'
actual=$(sed -n '1p' "$SB/requests" | awk -F'"' '{for(i=4;i<=NF;i+=2) {printf "%s%s",sep,$i;sep=" "}}')
[ "$actual" = "$builtins scontent-edge1.xx.fbcdn.net video-edge2.cdninstagram.com test-gateway.instagram.com" ]
printf '[PASS] All 10 built-ins and valid observed names reached the VPS\n'

! grep -Eq 'netseer|192[.]0[.]2[.]1$' "$SB/ndm" || exit 1
grep -Fxq 'ip host g.whatsapp.net 192.0.2.2' "$SB/ndm"
[ "$(grep -c '192[.]0[.]2[.][345]$' "$SB/ndm")" = 3 ]
pending="$SB/router/.z2k-meta-dns-pending"
owned="$SB/router/.z2k-meta-media-owned"
status="$SB/router/.z2k-meta-dns-status"
grep -Fxq 'ip host instagram.com 57.144.10.10' "$SB/ndm"
grep -Fxq 'ip host i.instagram.com 57.144.222.192' "$SB/ndm"
[ "$(grep -Fc 'ip host i.instagram.com ' "$SB/ndm")" = 1 ]
grep -Fxq 'i.instagram.com 57.144.222.192' "$owned"
! grep -Fxq 'i.instagram.com 57.144.248.192' "$owned" || exit 1
! grep -Fxq 'ip host i.instagram.com 57.144.10.12' "$SB/ndm" || exit 1
! grep -Fxq 'ip host i.instagram.com 57.144.10.11' "$SB/ndm" || exit 1
awk '/^ip host i.instagram.com 57.144.222.192$/{added=1} /^no ip host i.instagram.com 57.144.10.11$/{if(!added)exit 1; removed=1} END{if(!removed)exit 1}' "$SB/ndm-commands"
grep -Fxq 'ip host static.whatsapp.net 109.120.146.246' "$SB/ndm"
! grep -Eq '(static|mmg|pps)\.whatsapp\.net 57\.144\.|1\.2\.3\.4|57\.144\.700\.1|057\.144\.1\.1' "$SB/ndm" || exit 1
[ ! -e "$SB/tls" ]
printf '[PASS] Empty Instagram apex did not block the API; relay pins survived and invalid IPs were rejected\n'

grep -Fxq 'ip host test-gateway.instagram.com 57.144.248.192' "$SB/ndm"
grep -Fxq 'test-gateway.instagram.com 57.144.248.192' "$owned"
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

# Twenty-two short observations fill the name limit; long ones hit the byte limit.
awk 'BEGIN {for(i=1;i<=25;i++) print "service-" i ".instagram.com"}' > "$SB/observed"
if sh "$REFRESH"; then exit 1; fi
tail -1 "$SB/requests" | awk -F'"' 'NF==67 && length<=2048 {ok=1} END{exit !ok}'
awk 'BEGIN {
    for(i=1;i<=56;i++) label=label "a"
    for(i=1;i<=14;i++) print i "." label "." label "." label "." label ".instagram.com"
    print "short.meta.instagram.com"
}' > "$SB/observed"
if sh "$REFRESH"; then exit 1; fi
tail -1 "$SB/requests" | awk -F'"' 'NF<67 && length<=2048 && /"short.meta.instagram.com"/ {ok=1} END{exit !ok}'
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

# A client can ask DNS before it has a usable IP for a TLS/QUIC hello.
lua_bin=
for candidate in lua lua5.3 lua5.4 lua5.1 luajit; do
    if command -v "$candidate" >/dev/null 2>&1; then lua_bin=$candidate; break; fi
done
if [ -z "$lua_bin" ]; then
    printf '[SKIP] DNS observation to VPS (Lua unavailable)\n'
    exit 0
fi
mkdir -p "$SB/net/br0/bridge" "$SB/net/eth0" "$SB/dns-events"
chmod 2750 "$SB/dns-events"
export Z2K_META_DNS_EVENTS_DIR="$SB/dns-events"
cat > "$SB/bin/ip" <<'STUB'
#!/bin/sh
[ "$*" = 'addr show dev br0' ] || exit 1
printf '%s\n' '2: br0: <BROADCAST,UP>' '    inet 192.168.1.1/24 scope global br0' '    inet6 fe80::1/64 scope link'
STUB
cat > "$SB/bin/tcpdump" <<'STUB'
#!/bin/sh
case "$*" in
    *'-Q in'*'dst port 53 and (udp or tcp) and (dst host 192.168.1.1 or dst host fe80::1)'*) ;;
    *) exit 1 ;;
esac
printf '%s\n' \
    '1796901000.123 IP 192.168.1.2.50500 > 192.168.1.1.53: 1234 A? I-Fallback.Instagram.com. (38)' \
    '1796901001.456 IP6 fe80::2.50500 > fe80::1.53: Flags [P.], length 37 1235 AAAA? edge-dns.whatsapp.net. (39)' \
    '1796901002.654 IP 192.168.1.2.50500 > 192.168.1.1.53: 1236 A? nope.badinstagram.com. (39)' \
    '1796901003.654 IP 192.168.1.2.50500 > 192.168.1.1.53: 1237 TXT? wrongtype.instagram.com. (39)' \
    '1796901004.654 IP 192.168.1.2.50500 > 192.168.1.1.53: 1238 A? malformed..fbcdn.net. (39)' \
    '1796901005.654 IP 192.168.1.2.50500 > 192.168.1.1.53: 1239 A? i-fallback.instagram.com. (39)'
exec sleep 60
STUB
chmod +x "$SB/bin/ip" "$SB/bin/tcpdump"
export Z2K_META_NET_DIR="$SB/net"
sh "$REFRESH" observe-dns "$$" &
observer=$!
trap 'kill "$observer" 2>/dev/null || :; wait "$observer" 2>/dev/null || :; rm -rf "$SB"' EXIT
for check in 1 2 3 4 5; do
    if grep -q ' 2 i-fallback.instagram.com$' "$SB/dns-events/events.0" 2>/dev/null; then break; fi
    sleep 1
done
kill "$observer"
wait "$observer"
trap 'rm -rf "$SB"' EXIT
[ "$(wc -l < "$SB/dns-events/events.0" | tr -d ' ')" = 2 ]
(
    cd "$ROOT"
    Z2K_STATE_DIR_OVERRIDE="$SB" Z2K_AUTOCIRCULAR_FALLBACK_OVERRIDE="$SB" "$lua_bin" - <<'LUA'
local timers = {}
function timer_set(name, callback) timers[name] = callback end
function getpid() return 1 end
function circular() return 7 end
dofile("files/lua/z2k-state-persist.lua")
circular(nil, {outgoing=true, l7payload="tls_client_hello", track={hostname="test-gateway.instagram.com"}})
circular(nil, {outgoing=true, l7payload="quic_initial", track={hostname="older.whatsapp.net"}})
timers.z2k_meta_dns()
timers.z2k_meta_hosts()
timers.z2k_meta_hosts = nil
timers.z2k_meta_dns()
assert(not timers.z2k_meta_hosts, "consumed DNS events were replayed")
LUA
)
sh "$REFRESH"
actual=$(tail -1 "$SB/requests" | awk -F'"' '{for(i=4;i<=NF;i+=2) {printf "%s%s",sep,$i;sep=" "}}')
[ "$actual" = "$builtins test-gateway.instagram.com i-fallback.instagram.com" ]
grep -Fxq 'ip host i-fallback.instagram.com 57.144.248.192' "$SB/ndm"
if grep -q 'whatsapp' "$SB/requests"; then exit 1; fi
printf '[PASS] DNS-only Meta names are sent to the VPS and receive their own IPv4\n'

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

awk 'BEGIN {for(i=1;i<=7;i++) print "scontent-" i ".xx.fbcdn.net"}' > "$SB/observed"
echo 'ip host scontent-7.xx.fbcdn.net 192.0.2.7' >> "$SB/ndm"
sh "$REFRESH"
[ "$(grep -c '^ip host scontent-[0-9]' "$SB/ndm")" = 4 ]
[ "$(grep -Ec '^ip host scontent-[1-4][.]xx[.]fbcdn[.]net 57[.]144[.]10[.]2$' "$SB/ndm")" = 4 ]
! grep -Eq '^ip host scontent-[567]' "$SB/ndm" || exit 1
printf '[PASS] Four dynamic CDN names with one address each\n'
