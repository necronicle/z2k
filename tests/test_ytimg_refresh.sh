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
echo "$2" >> "$box/commands"
case "$2" in
    'more temp:ndnproxymain.conf') cat "$box/upstreams" ;;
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
[ "$2" = -4 ] && [ "$3" = "--tlsv$5" ] && [ "$4" = --tls-max ] || exit 1
echo "$5" >> "$box/versions"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --resolve) shift; addr=${1#i.ytimg.com:443:} ;;
        -o) shift; body=$1 ;;
        https://*) [ "$1" = https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg ] || exit 1 ;;
    esac
    shift
done
echo "$addr" >> "$box/probes"
case "$addr" in
    dns|142.250.1.10)
        if [ -f "$box/manual-edit" ]; then
            cp "$box/manual-edit" "$box/running"
            cp "$box/manual-edit" "$box/saved"
        fi
        if [ -f "$box/interrupt" ]; then
            kill -TERM "$(cat "$box/worker-pid")"
            exit 28
        fi ;;
esac
case "$(cat "$box/$addr" 2>/dev/null)" in
 jpeg) printf '\377\330\377test\377\331' > "$body"; printf '200' ;;
 html) printf '<html>' > "$body"; printf '200' ;;
 partial) printf '\377\330\377test' > "$body"; printf '200' ;;
 *) exit 28 ;;
esac
MOCK
cat > "$box/bin/nslookup" <<'MOCK'
#!/bin/sh
case "$*" in
    *' 192.168.10.2') printf 'Name: i.ytimg.com\nAddress: 142.250.1.10\nAddress: 142.250.1.11\n'; exit 0 ;;
    *' 192.168.10.1') printf 'Name: i.ytimg.com\nAddress: 142.250.1.10\n'; exit 0 ;;
esac
printf 'Server: test\nAddress: 1.1.1.1\nName: i.ytimg.com\nAddress: 192.168.1.1\nAddress: 142.251.147.6\n'
MOCK
printf '#!/bin/sh\nexit 0\n' > "$box/bin/flock"
chmod +x "$box/bin/"*
run() { sh "$root/files/z2k-ytimg-refresh.sh" "$@"; }
owner="$box/state/owner"
echo 'dns_server = 192.168.10.1 .' > "$box/upstreams"
echo jpeg > "$box/dns"
run
[ "$(cat "$box/versions")" = "$(printf '1.2\n1.3')" ] && [ "$(grep -cx dns "$box/probes")" = 2 ] && [ ! -e "$owner" ] || exit 1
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
echo '142.251.154.13 1' > "$owner"
cp "$box/running" "$box/before"; cp "$owner" "$box/before-owner"
: > "$box/commands"; : > "$box/probes"; touch "$box/interrupt"
export worker="$root/files/z2k-ytimg-refresh.sh"
if sh -c 'echo "$$" > "$box/worker-pid"; exec sh "$worker"'; then exit 1; fi
rm "$box/interrupt"
cmp "$box/running" "$box/before"; cmp "$box/saved" "$box/before"; cmp "$owner" "$box/before-owner"
grep -Fxq 142.250.1.10 "$box/probes"
run
cmp "$box/running" "$box/before"; cmp "$box/saved" "$box/before"
if grep -Eq '^(no ip host|ip host|system configuration save)' "$box/commands"; then exit 1; fi
echo '[PASS] interrupted renewal and retry preserve running and saved pin without DNS mutations'
grep -Fxq 'ip host i.ytimg.com 142.251.154.13' "$box/saved"
[ "$(awk '{print $2}' "$owner")" -gt 1 ]
echo '[PASS] expired pin renewed when the ordinary path still fails'
echo '142.251.154.13 1' > "$owner"; echo jpeg > "$box/142.250.1.10"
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

printf 'ENABLED=1\n' > "$ZAPRET2_DIR/config"
echo html > "$box/142.250.1.10"; run
# The pinned path works. A missing upstream must never be substituted with a
# public resolver or an ordinary curl which resolves through the active pin.
echo '142.251.154.13 1' > "$owner"; : > "$box/upstreams"; : > "$box/probes"
run
[ "$(grep -cx 142.251.154.13 "$box/probes")" = 2 ]
grep -Fxq 'ip host i.ytimg.com 142.251.154.13' "$box/running"
echo '[PASS] missing configured upstream leaves working entry in place'
# A more specific zone returns two addresses. The first is healthy; the
# second times out. A healthy default-zone answer must not release the pin.
printf 'dns_server = 192.168.10.1 .\ndns_server = 192.168.10.2 ytimg.com\n' > "$box/upstreams"
echo jpeg > "$box/142.250.1.10"; echo '142.251.154.13 1' > "$owner"
: > "$box/probes"; run
grep -Fxq 142.250.1.11 "$box/probes"
grep -Fxq 'ip host i.ytimg.com 142.251.154.13' "$box/running"
cmp "$box/running" "$box/saved"
echo '[PASS] all addresses of the most specific configured zone must work'
echo 'dns_server = 192.168.10.1 .' > "$box/upstreams"
echo jpeg > "$box/142.250.1.10"
for edit in remove replace; do
    printf 'hostname fixture\nip host i.ytimg.com 142.251.154.13\n' > "$box/running"
    cp "$box/running" "$box/saved"
    echo '142.251.154.13 1' > "$owner"
    echo 'hostname fixture' > "$box/manual-edit"
    if [ "$edit" = replace ]; then echo 'ip host i.ytimg.com 9.9.9.9' >> "$box/manual-edit"; fi
    : > "$box/commands"
    run; run
    cmp "$box/manual-edit" "$box/running"; cmp "$box/manual-edit" "$box/saved"
    [ ! -e "$owner" ]
    if grep -Eq '^(no ip host|ip host)' "$box/commands"; then exit 1; fi
done
echo '[PASS] manual removal and replacement during renewal survive the next run'

if run apply - 142.251.154.13; then exit 1; fi
cmp "$box/manual-edit" "$box/running"
run candidates > "$box/choices"
[ "$(head -n 2 "$box/choices")" = "$(printf 'manual:9.9.9.9\n9.9.9.9')" ]
grep -Fxq 142.251.147.6 "$box/choices"
run apply manual:9.9.9.9 9.9.9.9
[ ! -e "$owner" ]
if run apply manual:8.8.8.8 142.251.147.6; then exit 1; fi
run apply manual:9.9.9.9 142.251.147.6
grep -Fxq 'ip host i.ytimg.com 142.251.147.6' "$box/saved"
run restore 142.251.147.6 manual:9.9.9.9
[ ! -e "$owner" ]
cmp "$box/manual-edit" "$box/saved"
if run apply manual 142.251.147.6; then exit 1; fi
cmp "$box/manual-edit" "$box/running"
echo 'hostname fixture' > "$box/running"
run apply - 142.251.154.13
grep -Fxq 'ip host i.ytimg.com 142.251.154.13' "$box/saved"
if run apply - 142.251.147.6; then exit 1; fi
run apply 142.251.154.13 142.251.147.6
grep -Fxq 'ip host i.ytimg.com 142.251.147.6' "$box/saved"
run restore 142.251.147.6 -
[ ! -e "$owner" ]
[ "$(cat "$box/saved")" = 'hostname fixture' ]
echo '[PASS] verified pair commit, compare and restore'
printf '#!/bin/sh\necho "Usage: nslookup HOST [DNS_SERVER]" >&2\nexit 1\n' > "$box/bin/nslookup"
printf '#!/bin/sh\nprintf "alias.test.\\n142.251.144.6\\n"\n' > "$box/bin/dig"
chmod +x "$box/bin/dig"
run candidates | grep -Fxq 142.251.144.6
echo '[PASS] minimal BusyBox resolver fallback'
