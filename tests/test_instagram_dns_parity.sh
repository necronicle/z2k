#!/bin/sh
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SB=$(mktemp -d "${TMPDIR:-/tmp}/insta-parity.XXXXXX")
trap 'rm -rf "$SB"' EXIT
export SB
mkdir -p "$SB/bin" "$SB/router/lists"
cp "$ROOT/files/lists/meta-ranges.txt" "$SB/router/lists/meta-ranges.txt"
printf 'Z2K_INSTA_DNS=1\nZ2K_RESOLVE_SECRET=test\n' > "$SB/router/config"
printf 'ip host i.instagram.com 157.240.214.63\n' > "$SB/ndm"

cat > "$SB/bin/openssl" <<'STUB'
#!/bin/sh
case "$1" in
    dgst) cat >/dev/null; printf '(stdin)= test\n'; exit 0 ;;
    s_client)
        [ "${Z2K_TEST_TLS_STALL:-0}" != 1 ] || exec sleep 30
        printf '%s\n' "$*" >> "$SB/tls"
        ;;
    *) exit 1 ;;
esac
case "$*" in
    "s_client -connect 57.144.248.192:443 -servername 57.144.248.192 -verify_hostname i.instagram.com -verify_return_error -tls1_2 -brief -no_ign_eof")
        printf 'Verification: OK\n' >&2 ;;
    *) exit 1 ;;
esac
STUB
cat > "$SB/bin/curl" <<'STUB'
#!/bin/sh
case "$*" in
    */resolve*)
        printf '%s' '{"results":{"i.instagram.com":["57.144.248.192","57.144.222.192"]}}'
        ;;
    *) exit 28 ;;
esac
STUB
cat > "$SB/bin/ndmc" <<'STUB'
#!/bin/sh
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
chmod +x "$SB/bin/"*
cp "$ROOT/files/z2k-insta-ip-refresh.sh" "$SB/router/"
export CONFIG_FILE="$SB/router/config" ZAPRET2_DIR="$SB/router"
Z2K_STUB_PATH="$SB/bin" LOG_FILE="$SB/refresh.log" sh "$SB/router/z2k-insta-ip-refresh.sh"
grep -Fxq 'ip host i.instagram.com 57.144.248.192' "$SB/ndm"
! grep -Eq '157.240.214.63|57.144.222.192' "$SB/ndm" || exit 1
grep -q 'servername 57.144.248.192 -verify_hostname i.instagram.com' "$SB/tls"
snapshot="$SB/router/.z2k-meta-dns-verified"
grep -Eq '^i\.instagram\.com 57\.144\.248\.192 [0-9]+$' "$snapshot"
! grep -Eq '157.240.214.63|57.144.222.192' "$snapshot" || exit 1
printf '[PASS] Numeric SNI refreshes i.instagram.com and records only the verified installed IP\n'

export PATH="$SB/bin:$PATH"
insta_pinned() { awk '$1=="ip" && $2=="host" {print $3, $4}' "$SB/ndm"; }
eval "$(sed -n '/^print_insta_pins() {/,/^}/p' "$ROOT/files/z2k-diag.sh")"
output=$(print_insta_pins)
printf '%s\n' "$output" | grep -Eq 'i\.instagram\.com .*пины=1 .*проверено=1'
printf '%s\n' "$output" | grep -Eq 'www\.instagram\.com .*пины=0 .*проверено=0'
printf '[PASS] The diagnostic distinguishes missing and verified pins\n'

eval "$(sed -n '/^probe_ip_alive()/,/^}/p' "$ROOT/files/z2k-insta-ip-refresh.sh")"
ranges_for_host() { printf '%s\n' "$SB/router/lists/meta-ranges.txt"; }
probe_dir="$SB"
PROBE_TIMEOUT=1
started=$(date +%s)
if Z2K_TEST_TLS_STALL=1 probe_ip_alive i.instagram.com 57.144.248.192; then
    printf '[FAIL] A stalled TLS connection passed verification\n' >&2
    exit 1
fi
[ "$(( $(date +%s) - started ))" -lt 6 ]
printf '[PASS] A stalled TLS probe is bounded by its timeout\n'

eval "$(sed -n '/^refresh_instagram_after_update() {/,/^}/p' "$ROOT/files/z2k-scheduler.sh")"
state="$SB/scheduler.state"
last_fired_for_key() { [ ! -e "$state" ] || cat "$state"; }
mark_fired() { printf '%s\n' "$2" > "$state"; }
run_task() { printf '%s\n' "$1" >> "$SB/tasks"; }
printf 'p-88.34\n' > "$ZAPRET2_DIR/.z2k-installed-tag"
refresh_instagram_after_update
refresh_instagram_after_update
[ "$(wc -l < "$SB/tasks" | tr -d ' ')" = 1 ]
printf 'p-88.35\n' > "$ZAPRET2_DIR/.z2k-installed-tag"
printf '%s\n' "$$" > "$ZAPRET2_DIR/.update.lock"
refresh_instagram_after_update
[ "$(wc -l < "$SB/tasks" | tr -d ' ')" = 1 ]
: > "$ZAPRET2_DIR/.update.lock"
refresh_instagram_after_update
[ "$(wc -l < "$SB/tasks" | tr -d ' ')" = 2 ]
printf '[PASS] A new installed version schedules one background refresh\n'
