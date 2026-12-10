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
