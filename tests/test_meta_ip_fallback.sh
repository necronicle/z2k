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
if [ "$1" = -q ]; then
    echo "$*" >> "$fixture/probes"
    case "$*" in
        *:443:57.144.10.1\ *|*:443:57.144.10.3\ *) exit 28 ;;
        *:443:157.240.205.63\ *) [ -f "$fixture/restored" ] || exit 28 ;;
        *:443:57.144.34.191\ *) printf '0.1 0.0 60'; exit 60 ;;
        *:443:57.144.34.192\ *) [ ! -e "$fixture/lost" ] || exit 28; printf '0.1 0.2 0'; exit 28 ;;
    esac
    printf '0.1 0.0 0'
    exit 35
fi
while [ "$#" -gt 0 ]; do
    case "$1" in
        --data) printf '%s\n' "$2" > "$fixture/request"; shift ;;
        'https://109.120.146.246.nip.io:9443/resolve') exit 28 ;;
        https://*/resolve) relay=yes ;;
        'X-Z2K-Auth: test-signature') signed=yes ;;
    esac
    shift
done
[ "${relay:-}" = yes ] && [ "${signed:-}" = yes ] || exit 1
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
    'system configuration save')
        echo "$cmd" >> "$fixture/actions"
        [ ! -e "$fixture/save-fails" ]
        ;;
    *) echo "$cmd" >> "$fixture/actions" ;;
esac
STUB
cat > "$fixture/bin/openssl" <<'STUB'
#!/bin/sh
[ "$1" = dgst ] || { printf '%s\n' "$*" >> "$fixture/unexpected-openssl"; exit 1; }
cat > "$fixture/signed-body"
printf '\n' >> "$fixture/signed-body"
printf 'signature= test-signature\n'

STUB
cat > "$fixture/bin/conntrack" <<'STUB'
#!/bin/sh
echo "$*" >> "$fixture/flushed"
STUB
chmod +x "$fixture/bin/"*
cat > "$fixture/response" <<'JSON'
{"results":{"instagram.com":["57.144.10.8","57.144.10.8","1.2.3.4"],"i.instagram.com":["57.144.10.2"],"unrequested.instagram.com":["57.144.10.2"]}}
JSON
cat > "$fixture/records" <<'PINS'
ip host instagram.com 57.144.10.1
ip host i.instagram.com 57.144.10.3
ip host other.example 57.144.10.1
PINS
printf '%s\n' 'instagram.com 57.144.10.1' 'i.instagram.com 57.144.10.3' > "$fixture/.z2k-meta-media-owned"
touch "$fixture/config" "$fixture/actions"
printf '%s\n' 'ip host i.instagram.com 57.144.10.2' > "$fixture/reject"
run() {
    Z2K_STUB_PATH="$fixture/bin" ZAPRET2_DIR="$fixture" CONFIG_FILE="$fixture/config" \
        LOG_FILE="$fixture/log" sh "$root/files/z2k-insta-ip-refresh.sh"
}
if run; then exit 1; fi
cmp "$fixture/request" "$fixture/signed-body"
grep -Fxq 'ip host instagram.com 57.144.10.8' "$fixture/records"
grep -Fxq 'ip host i.instagram.com 57.144.10.3' "$fixture/records"
grep -Fxq 'no ip host instagram.com 57.144.10.1' "$fixture/actions"
! grep -Eq 'unrequested|1\.2\.3\.4' "$fixture/actions" || exit 1
! grep -Fxq 'i.instagram.com' "$fixture/.z2k-meta-dns-pending" || exit 1
[ ! -e "$fixture/unexpected-openssl" ]
[ ! -s "$fixture/flushed" ]
grep -Fxq 'result=ndm_error' "$fixture/.z2k-meta-dns-status"
echo 'PASS: authenticated VPS fallback, write failure preserves prior pins, and writes remain independent'

# If NDM does not save a replacement, the last active address is restored.
: > "$fixture/reject"
touch "$fixture/save-fails"
if run; then exit 1; fi
grep -Fxq 'ip host i.instagram.com 57.144.10.3' "$fixture/records"
grep -Fxq 'result=ndm_error' "$fixture/.z2k-meta-dns-status"
echo 'PASS: failed NDM save retains the previous address'
# Retry the original hel3 name on a regional address without pinning the donor.
printf '%s\n' scontent-hel3-1.cdninstagram.com > "$fixture/observed"
export Z2K_META_HOSTS_FILE="$fixture/observed"
rm -f "$fixture/save-fails"
echo 'ip host scontent-hel3-1.cdninstagram.com 157.240.205.63' >> "$fixture/records"
echo 'scontent-hel3-1.cdninstagram.com 157.240.205.63' >> "$fixture/.z2k-meta-media-owned"
cat > "$fixture/response" <<'JSON'
{"results":{"instagram.com":[],"scontent-hel3-1.cdninstagram.com":["157.240.205.63"],"scontent-fra9-1.cdninstagram.com":["57.144.34.191","57.144.34.192"],"static.xx.fbcdn.net":["157.240.0.6"]}}
JSON
run
grep -Fq '"scontent-fra9-1.cdninstagram.com"' "$fixture/request"
grep -Fxq 'ip host scontent-hel3-1.cdninstagram.com 57.144.34.192' "$fixture/records"
! grep -Eq 'fra9|157.240.205.63|57.144.34.191' "$fixture/records" || exit 1
grep -Fq 'scontent-hel3-1.cdninstagram.com:443:57.144.34.192' "$fixture/probes"
[ "$(grep -Fc ':443:157.240.205.63 ' "$fixture/probes")" = 2 ]
: > "$fixture/actions"
touch "$fixture/restored"
run
[ ! -s "$fixture/actions" ]
echo 'PASS: regional replacement survives restored origin without new NDM writes'
rm -f "$fixture/restored"
touch "$fixture/lost"
run
grep -Fxq 'scontent-hel3-1.cdninstagram.com' "$fixture/.z2k-meta-dns-pending"
grep -Fxq 'ip host scontent-hel3-1.cdninstagram.com 57.144.34.192' "$fixture/records"
[ ! -s "$fixture/actions" ]
echo 'PASS: failure of all regional options retains previous pin for retry'
