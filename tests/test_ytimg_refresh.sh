#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
box=$(mktemp -d)
trap 'rm -rf "$box"' EXIT
export box ZAPRET2_DIR="$box/zd" Z2K_YTIMG_STATE_DIR="$box/state"
mkdir -p "$box/bin" "$ZAPRET2_DIR"
printf 'ENABLED=1\n' > "$ZAPRET2_DIR/config"
printf 'hostname fixture\n' > "$box/running"
export PATH="$box/bin:$PATH"
cat > "$box/bin/ndmc" <<'MOCK'
#!/bin/sh
case "$2" in
    'show running-config') cat "$box/running" ;;
    'ip host '*) echo "$2" >> "$box/running" ;;
    'no ip host '*) grep -Fxv "${2#no }" "$box/running" > "$box/new"; mv "$box/new" "$box/running" ;;
    'system configuration save') [ ! -f "$box/save-fail" ] || exit 1; cp "$box/running" "$box/saved" ;;
    *) exit 1 ;;
esac
MOCK
cat > "$box/bin/curl" <<'MOCK'
#!/bin/sh
addr=dns
while [ "$#" -gt 0 ]; do
    case "$1" in
        --resolve) shift; addr=${1#i.ytimg.com:443:} ;;
        -o) shift; body=$1 ;;
        https://*) [ "$1" = https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg ] || exit 1 ;;
    esac
    shift
done
echo "$addr" >> "$box/probes"
case "$(cat "$box/$addr" 2>/dev/null)" in
 jpeg) printf '\377\330\377test\377\331' > "$body"; printf '200' ;;
 html) printf '<html>' > "$body"; printf '200' ;;
 partial) printf '\377\330\377test' > "$body"; printf '200' ;;
 *) exit 28 ;;
esac
MOCK
cat > "$box/bin/nslookup" <<'MOCK'
#!/bin/sh
printf 'Server: test\nAddress: 1.1.1.1\nName: i.ytimg.com\nAddress: 192.168.1.1\nAddress: 142.251.147.6\n'
MOCK
printf '#!/bin/sh\nexit 0\n' > "$box/bin/flock"
chmod +x "$box/bin/"*
run() { sh "$root/files/z2k-ytimg-refresh.sh" "$@"; }
owner="$box/state/owner"
echo jpeg > "$box/dns"
run
[ "$(cat "$box/probes")" = dns ] && [ ! -e "$owner" ] || exit 1
echo '[PASS] healthy router makes one ordinary request'
echo html > "$box/dns"; echo partial > "$box/142.251.147.6"
run
[ ! -e "$owner" ] && ! grep -Fxq 192.168.1.1 "$box/probes" || exit 1
echo '[PASS] HTML, partial JPEG and private candidates do not qualify'
echo jpeg > "$box/142.251.147.6"; : > "$box/probes"
run
grep -Fxq 'ip host i.ytimg.com 142.251.147.6' "$box/saved"
[ "$(grep -cx dns "$box/probes")" = 2 ] && [ "$(grep -cx 142.251.147.6 "$box/probes")" = 2 ] || exit 1
echo '[PASS] two failures and two verified JPEGs install one pin'
echo partial > "$box/142.251.147.6"; echo jpeg > "$box/142.251.154.13"
run
grep -Fxq 'ip host i.ytimg.com 142.251.154.13' "$box/saved"
[ "$(grep -c '^ip host' "$box/saved")" = 1 ]
echo '[PASS] failed pin replaced with verified alternative'
echo '142.251.154.13 1' > "$owner"; run
grep -Fxq 'ip host i.ytimg.com 142.251.154.13' "$box/saved"
[ "$(awk '{print $2}' "$owner")" -gt 1 ]
echo '[PASS] expired pin renewed when the ordinary path still fails'
echo '142.251.154.13 1' > "$owner"; echo jpeg > "$box/dns"
run
[ ! -e "$owner" ] && ! grep -q '^ip host' "$box/saved" || exit 1
echo '[PASS] recovered default DNS releases the owned pin'
echo html > "$box/dns"; touch "$box/save-fail"
if run; then exit 1; fi
grep -qx '142.251.154.13 0' "$owner"; rm "$box/save-fail"; run
grep -Fxq 'ip host i.ytimg.com 142.251.154.13' "$box/saved"
echo '[PASS] failed configuration save is retried'
echo 'ip host i.ytimg.com 8.8.8.8' >> "$box/running"
run remove
grep -Fxq 'ip host i.ytimg.com 8.8.8.8' "$box/saved"
[ ! -e "$owner" ] && [ "$(grep -c '^ip host' "$box/saved")" = 1 ] || exit 1
run
[ ! -e "$owner" ]
echo '[PASS] uninstall and subsequent runs preserve a manual entry'

printf 'hostname fixture\n' > "$box/running"
run
[ -s "$owner" ]
echo Z2K_CATEGORY_YOUTUBE=0 >> "$ZAPRET2_DIR/config"
: > "$box/probes"
run
[ ! -e "$owner" ] && [ ! -s "$box/probes" ] && ! grep -q '^ip host' "$box/saved" || exit 1
echo '[PASS] disabling the YouTube category clears only the owned override without probing'
