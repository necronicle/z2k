#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d)
export fixture
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/lists"
cp "$root/files/lists/meta-ranges.txt" "$fixture/lists/"
cat > "$fixture/bin/curl" <<'STUB'
#!/bin/sh
while [ "$#" -gt 0 ]; do
    case "$1" in
        --data) echo "$2" > "$fixture/request"; shift ;;
        https://*/resolve) relay=yes ;;
    esac
    shift
done
[ "${relay:-}" = yes ] || exit 1
cat "$fixture/response"
STUB
cat > "$fixture/bin/ndmc" <<'STUB'
#!/bin/sh
cmd=$2
case "$cmd" in
    'show running-config') cat "$fixture/records" ;;
    'no ip host '*) awk -v entry="${cmd#no }" '$0!=entry' "$fixture/records" > "$fixture/next"
        mv "$fixture/next" "$fixture/records"; echo "$cmd" >> "$fixture/actions" ;;
    'ip host '*) [ "$cmd" != "$(cat "$fixture/reject")" ] || exit 1
        echo "$cmd" >> "$fixture/records"; echo "$cmd" >> "$fixture/actions" ;;
    *) echo "$cmd" >> "$fixture/actions" ;;
esac
STUB
cat > "$fixture/bin/openssl" <<'STUB'
#!/bin/sh
[ "$1" = s_client ] && [ "$2" = -connect ] &&
    [ "$4" = -servername ] && [ "${3%:443}" = "$5" ] &&
    [ "$6" = -verify_hostname ] && [ "$8" = -verify_return_error ] && [ "$9" = -tls1_2 ] || exit 1
h=$7; ip=$5
printf '%s:443:%s\n' "$h" "$ip" >> "$fixture/probes"
case "$h/$ip" in
    api.instagram.com/57.144.10.2)
        if [ ! -e "$fixture/api-ready" ]; then touch "$fixture/api-ready"; exit 1; fi ;;
    instagram.com/57.144.10.2|graph.instagram.com/57.144.10.[1-7]|i.instagram.com/57.144.10.6|www.instagram.com/57.144.10.7|web.whatsapp.com/57.144.10.[23567]|scontent.xx.fbcdn.net/57.144.10.2) ;;
    *) exit 1 ;;
esac
printf 'Verification: OK\n' >&2
STUB
cat > "$fixture/bin/conntrack" <<'STUB'
#!/bin/sh
echo "$*" >> "$fixture/flushed"
STUB
chmod +x "$fixture/bin/"*
cat > "$fixture/response" <<'JSON'
{"results":{"api.instagram.com":["57.144.10.2"],"graph.instagram.com":["57.144.10.1","57.144.10.8"],"instagram.com":["57.144.10.8"],"web.whatsapp.com":["57.144.10.2","57.144.10.2","57.144.10.3","1.1.1.1"],"scontent.xx.fbcdn.net":["57.144.10.2"]}}
JSON
cat > "$fixture/records" <<'PINS'
ip host instagram.com 57.144.10.8
ip host static.xx.fbcdn.net 57.144.10.9
ip host other.example 57.144.10.8
ip host graph.instagram.com 57.144.10.1
PINS
touch "$fixture/config" "$fixture/actions" "$fixture/reject"
run() {
    Z2K_STUB_PATH="$fixture/bin" ZAPRET2_DIR="$fixture" CONFIG_FILE="$fixture/config" \
        LOG_FILE="$fixture/log" sh "$root/files/z2k-insta-ip-refresh.sh"
}
has() { grep -Fxq "ip host $1 $2" "$fixture/records"; }
run
grep -q '"static.xx.fbcdn.net","scontent.xx.fbcdn.net"' "$fixture/request"
has instagram.com 57.144.10.2
[ ! -s "$fixture/flushed" ]
if has instagram.com 57.144.10.8; then exit 1; fi
has graph.instagram.com 57.144.10.1
has graph.instagram.com 57.144.10.2
has scontent.xx.fbcdn.net 57.144.10.2
has api.instagram.com 57.144.10.2
[ "$(grep -c '^api.instagram.com:443:57.144.10.2$' "$fixture/probes")" = 2 ]
has static.xx.fbcdn.net 57.144.10.9
[ "$(grep -c 'static.xx.fbcdn.net' "$fixture/records")" = 1 ]
[ "$(grep -c '^static.xx.fbcdn.net:443:57.144.10.2$' "$fixture/probes")" = 2 ]
if grep -Fq ':443:1.1.1.1' "$fixture/probes"; then exit 1; fi
if grep -Fq 'no ip host graph.instagram.com 57.144.10.1' "$fixture/actions"; then exit 1; fi
: > "$fixture/actions"
run
[ ! -s "$fixture/actions" ]
# Replace two distinct failures using Instagram donors only.
# A repeated IP must not consume another slot, and a WhatsApp IP cannot donate.
cp "$fixture/response" "$fixture/original-response"
cat > "$fixture/response" <<'JSON'
{"results":{"graph.instagram.com":["57.144.10.1","57.144.10.2","57.144.10.8","57.144.10.8","57.144.10.9"],"web.whatsapp.com":["57.144.10.5"],"i.instagram.com":["57.144.10.6"],"www.instagram.com":["57.144.10.7"],"api.instagram.com":["57.144.10.2"]}}
JSON
: > "$fixture/probes"
run
for suffix in 1 2 6 7; do has graph.instagram.com "57.144.10.$suffix"; done
[ "$(grep -c '^ip host graph.instagram.com ' "$fixture/records")" = 4 ]
[ "$(grep -c '^api.instagram.com:' "$fixture/probes")" = 1 ]
if grep -Fxq 'graph.instagram.com:443:57.144.10.5' "$fixture/probes"; then exit 1; fi
mv "$fixture/original-response" "$fixture/response"
# A failed write must not remove the only existing address.
echo 'ip host instagram.com 57.144.10.2' > "$fixture/reject"
echo 'ip host instagram.com 57.144.10.8' > "$fixture/records"
run
has instagram.com 57.144.10.8
# No verified candidates anywhere: keep the existing pins.
echo '{"results":{"instagram.com":["57.144.10.8"]}}' > "$fixture/response"
: > "$fixture/actions"
run
[ ! -s "$fixture/actions" ]
echo 'PASS: cross-host replacement, partial recovery, incompatible CDN, range checks, retry and no-candidate preservation'
