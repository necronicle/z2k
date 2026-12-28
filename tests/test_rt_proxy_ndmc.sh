#!/bin/sh
# tests/test_rt_proxy_ndmc.sh
#
# Every ndmc call in S96z2k-rt-proxy must clear LD_LIBRARY_PATH for that call.
#
# This is asserted BEHAVIOURALLY, not by grepping the source: a mock ndmc records
# the LD_LIBRARY_PATH it actually saw plus its argv, and the test drives the real
# rt_dns in both directions with a poisoned environment. Grepping for
# the literal prefix would pass for a call that is prefixed but reached through a
# wrapper that re-exports the path, and would fail for a correct call written any
# other way.
#
# WHY IT MATTERS - measured on the owner's router (KeenOS 5.01.C.1.0-0, 2026-07-26),
# not quoted from a code comment:
#
#   LD_LIBRARY_PATH=/opt/lib:/opt/usr/lib  ndmc -c "ip host ..."  -> rc=1, NO record
#   (unset)                                ndmc -c "ip host ..."  -> rc=0, record created
#
# ndmc picks up Entware's incompatible OpenSSL and dies with
# "system failed [0xcffd0062] / Cli::Main: failed to initialize". The live rt-proxy
# supervisor really does carry LD_LIBRARY_PATH=/opt/lib:/opt/usr/lib (read from
# /proc/<pid>/environ), and `>/dev/null 2>&1` hid the failure.
#
# The bug was INVOCATION-DEPENDENT, which is why it survived: at boot rc.unslung
# sets LD_LIBRARY_PATH="" so the pins were written and looked fine, while a restart
# from the scheduler / install.sh / auto-update / an ssh shell silently did nothing.
# The damaging half is the CLEAR path: a failed clear leaves rutracker pinned to the
# sentinel 10.171.171.171 with no daemon listening, so the site stays dead.
#
# POSIX sh.

HERE=$(cd "$(dirname "$0")/.." && pwd)
S96=${Z2K_S96_UNDER_TEST:-"$HERE/files/init.d/S96z2k-rt-proxy"}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/rtndmc.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '[PASS] %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '[FAIL] %s (want=%s got=%s)\n' "$1" "$2" "$3"; }

[ -f "$S96" ] || { printf '[FAIL] not found: %s\n' "$S96"; exit 1; }

# Run the actual DNS path with an Entware environment, including the reads
# before and after changes. NDM logs attempts to remove nonexistent records
# to the router's system log even when the caller redirects stderr.
export FIX="$TMP"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/ndmc" <<'STUB'
#!/bin/sh
[ -z "${LD_LIBRARY_PATH:-}" ] || { echo "$2" >> "$FIX/leaks"; exit 1; }
case "$2" in
    'show running-config')
        case "${FORMAT:-}" in
            fail) head -1 "$FIX/config"; exit 1 ;;
            empty) exit 0 ;;
            crlf) awk '{printf "%s\r\n", $0}' "$FIX/config" ;;
            quoted) awk '$1=="ip" && $2=="host" {$3="\"" toupper($3) "\""} 1' "$FIX/config" ;;
            noeol) cat "$FIX/config"; printf '!' ;;
            *) cat "$FIX/config" ;;
        esac
        exit 0 ;;
esac
printf '%s\n' "$2" >> "$FIX/writes"
case "$2" in
    'no ip host '*)
        grep -qxF "${2#no }" "$FIX/config" || { echo "$2" >> "$FIX/missing"; exit 1; }
        grep -vxF "${2#no }" "$FIX/config" > "$FIX/next"; mv "$FIX/next" "$FIX/config" ;;
    'ip host '*)
        [ "${IGNORE:-}" != "$2" ] || exit 0
        grep -qxF "$2" "$FIX/config" || echo "$2" >> "$FIX/config" ;;
    'system configuration save') : ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$TMP/bin/ndmc"
{
    echo 'export LD_LIBRARY_PATH=/opt/lib:/opt/usr/lib'
    sed -n '/^SENTINEL=/p; /^DOMAINS=/p; /^DOMAINS_LEGACY=/p; /^# EVERY ndmc call/,/^# xtables-lock-safe/p' "$S96"
    echo 'redirect_add() { :; }'
    echo 'rt_dns "$1"'
} > "$TMP/drive.sh"

run_dns() {
    : > "$TMP/writes"
    FORMAT=${2:-normal} IGNORE=${3:-} PATH="$TMP/bin:$PATH" sh "$TMP/drive.sh" "$1"
}
expect_writes() {
    got=$(cat "$TMP/writes")
    if [ "$got" = "$2" ]; then ok "$1"; else no "$1" "$2" "$got"; fi
}
ip=10.171.171.171
save='system configuration save'
printf 'hostname test\nip host rutracker.cc 192.0.2.3\nip host other.example %s\n' "$ip" > "$TMP/user"
cp "$TMP/user" "$TMP/config"
pins=$(for d in rutracker.org rutracker.wiki api.rutracker.cc rep.rutracker.cc static.rutracker.cc; do
    echo "ip host $d $ip"
done)
# A Keenetic returned a nonempty config with rc=0 and no final newline.
# Exercise both the initial read and verification with that exact ending.
run_dns bridge noeol || no "start bridge" success error
expect_writes "no final newline: first start adds five records, no legacy deletions, one save" "$pins
$save"
for fmt in normal crlf noeol quoted; do
    run_dns bridge "$fmt" || no "read $fmt config" success error
    expect_writes "unchanged bridge ($fmt) does not write or save" ""
done

# A partially migrated router can have only one of the old aliases.
echo "ip host www.rutracker.org $ip" >> "$TMP/config"
grep -vxF "ip host rep.rutracker.cc $ip" "$TMP/config" > "$TMP/next"
mv "$TMP/next" "$TMP/config"
run_dns bridge || no "repair" success error
expect_writes "only remove the present alias and restore the missing pin" "no ip host www.rutracker.org $ip
ip host rep.rutracker.cc $ip
$save"
echo "ip host rutracker.cc $ip" >> "$TMP/config"
run_dns fallback noeol || no "release pins" success error
expect_writes "remove only existing owned pairs on fallback" "no ip host rutracker.cc $ip
$(printf '%s\n' "$pins" | sed 's/^/no /')
$save"
cmp -s "$TMP/config" "$TMP/user" && ok "foreign host and address survive" || no "foreign records" unchanged modified
run_dns fallback || no "repeat fallback" success error
expect_writes "unchanged fallback does not write or save" ""

for fmt in fail empty; do
    if run_dns bridge "$fmt"; then no "$fmt read" error success; else ok "reject $fmt read"; fi
    expect_writes "$fmt read does not trigger blind changes" ""
done
if run_dns bridge normal "ip host rutracker.org $ip"; then no "silent NDM failure" error success
else ok "read back the actual records even when ndmc exits successfully"; fi
if grep -qxF "$save" "$TMP/writes"; then no "incomplete pins" unsaved saved; else ok "do not persist incomplete pins"; fi
[ ! -s "$TMP/leaks" ] && ok "no ndmc call inherited Entware's LD_LIBRARY_PATH" || no "LD_LIBRARY_PATH" empty leaked
[ ! -s "$TMP/missing" ] && ok "no requests to delete absent records" || no "no such record" none "$(cat "$TMP/missing")"
printf '\nPASSED: %d\nFAILED: %d\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
