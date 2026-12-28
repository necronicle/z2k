#!/bin/sh
# Run the shipped Entware supervisor in a disposable tree. No real router
# tools, network requests, /opt modifications or privileged operations.
root=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d) || exit 1
set -e
export RT_RUN="$t/run" FIX="$t" ZAPRET2_DIR="$t/opt/zapret2"
z=$ZAPRET2_DIR
s=$t/opt/etc/init.d/S96z2k-rt-proxy
n=0
ok() { n=$((n+1)); echo "[PASS] $1"; }
fail() { echo "[FAIL] $1"; printf '\nPASSED: %d\nFAILED: 1\n' "$n"; exit 1; }
cleanup() {
    if [ -s "$RT_RUN/z2k-rt-proxy.pid" ]; then kill "$(cat "$RT_RUN/z2k-rt-proxy.pid")" 2>/dev/null || :; fi
    rm -rf "$t"
}
trap cleanup EXIT
mkdir -p "$t/bin" "$t/opt/sbin" "$t/opt/etc/init.d" "$RT_RUN" "$z/lists" "$z/lib"
cp "$root/lib/utils.sh" "$z/lib"
cp "$root/files/lists/rt-domains.txt" "$z/lists"
sed "s|/opt/|$t/opt/|g" "$root/files/z2k-rt-route.sh" > "$z/z2k-rt-route.sh"
printf 'ENABLED=1\nDESYNC_MARK=0x40000000\n' > "$z/config"
printf '# initial\n' > "$z/lists/rt-bridge.txt"
printf '# configuration\nip host other.example 192.0.2.9\n' > "$t/config"
sed 's/^\^/ip host /;s/$/ 10.171.171.171/' "$z/lists/rt-domains.txt" >> "$t/config"
printf 'ip host www.rutracker.org 10.171.171.171\nip host rutracker.cc 10.171.171.171\nip host rutracker.cc 192.0.2.3\n' >> "$t/config"
sed -e "s|/opt/|$t/opt/|g;s|/var/run/|$t/run/|g;s|/tmp/z2k-log|$t/log|g" \
    -e "s|^export PATH=.*|export PATH=$t/bin:\$PATH|" "$root/files/init.d/S96z2k-rt-proxy" > "$s"
cat > "$t/bin/ndmc" <<'EOF'
#!/bin/sh
[ -z "$LD_LIBRARY_PATH" ] || exit 1
case "$2" in
    'show running-config') cat "$FIX/config" ;;
    'ip host '*)
        if [ -e "$FIX/slow" ] && [ ! -f "$FIX/busy" ]; then
            touch "$FIX/busy"
            for i in 1 2 3 4 5 6 7 8; do
                [ ! -e "$FIX/release" ] || break
                sleep 1
            done
        fi
        grep -qxF "$2" "$FIX/config" || echo "$2" >> "$FIX/config" ;;
    'no ip host '*)
        if [ "$2" = 'no ip host rutracker.wiki 10.171.171.171' ] && [ -e "$FIX/partial" ]; then exit 0; fi
        grep -vxF "${2#no }" "$FIX/config" > "$FIX/next"; mv "$FIX/next" "$FIX/config"
        if [ "$2" = 'no ip host rutracker.org 10.171.171.171' ] && [ -f "$FIX/watch" ] &&
           [ -s "$ZAPRET2_DIR/lists/rt-bridge.txt" ]; then touch "$FIX/late"; fi ;;
    'system configuration save') echo save >> "$FIX/saves" ;;
    *) exit 1 ;;
esac
EOF
cat > "$t/bin/iptables" <<'EOF'
#!/bin/sh
case " $* " in *' -C '*) exit 1 ;; esac
if [ -e "$FIX/no-redirect" ]; then case " $* " in *' -t nat -I PREROUTING '*) exit 1 ;; esac; fi
echo "$*" >> "$FIX/iptables"
EOF
cat > "$t/opt/sbin/z2k-rt-proxy" <<'EOF'
#!/bin/sh
if [ "$1" = --help ]; then
    [ -f "$FIX/legacy" ] || echo '  -route-hook string'
    exit 0
fi
if [ -f "$FIX/legacy" ]; then
    case "$*" in *--route-hook*) touch "$FIX/rejected"; exit 2 ;; esac
fi
echo "$*" > "$FIX/args"
exec sleep 90
EOF
chmod +x "$s" "$t/bin/"* "$t/opt/sbin/z2k-rt-proxy"
# Exercise the same dispatch as the panel and menu. Stub only the main
# engine and its lifecycle lock, which the FastNAT suite covers separately.
{
    echo 'z2k_restore_busybox_links() { :; }'
    echo '_z2k_conntrack_locked() { return "${ENGINE_RC:-0}"; }'
    echo 'ENABLED=$(sed -n "s/^ENABLED=//p" "$ZAPRET2_DIR/config")'
    sed -n '/^case "\$1" in/,$p' "$root/files/S99zapret2.new" | sed "s|/opt/etc/init.d|$t/opt/etc/init.d|g"
} > "$t/main"
sh "$t/main" start || fail "start"
[ -s "$RT_RUN/z2k-rt.child" ] || fail "main start left the RuTracker bridge down"
pid=$(cat "$RT_RUN/z2k-rt.child")
grep -q -- '--so-mark=0x40000000' "$t/args" || fail "bridge probes enter Z2K"
grep -q -- '--route-hook=' "$t/args" || fail "health samples disconnected"
[ "$(grep -c ' 10.171.171.171$' "$t/config")" = 5 ] || fail "migration left old aliases pinned"
grep -qxF 'ip host rutracker.cc 192.0.2.3' "$t/config" || fail "foreign alias changed"
ok "five pins and isolated sockets at startup"
touch "$t/watch" "$t/partial"
if "$s" route "$pid" fallback down 0 5; then fail "ignored partial withdrawal"; fi
[ "$(grep -c ' 10.171.171.171$' "$t/config")" = 5 ] || fail "partial DNS change left the bridge inconsistent"
cmp "$z/lists/rt-bridge.txt" "$z/lists/rt-domains.txt" || fail "lost exclusion on rollback"
rm "$t/partial"
"$s" route "$pid" fallback down 0 5
[ ! -f "$t/late" ] || fail "first domain resolved before strategies were ready"
rm "$t/watch"
ok "strategies are ready before the first real DNS answer, partial removal rolls back"
if grep -q ' 10.171.171.171$' "$t/config"; then fail "pins remain after sustained outage"; fi
[ ! -s "$z/lists/rt-bridge.txt" ] || fail "strategies missing"
kill -0 "$pid" || fail "cached addresses lost their listener"
saves=$(wc -l < "$t/saves")
"$s" route "$pid" fallback down 0 5
"$s" route "$pid" hold proxy 1 5
[ "$(wc -l < "$t/saves")" = "$saves" ] || fail "steady probes rewrite flash"
ok "fallback releases DNS, preserves listener and avoids writes"
touch "$t/no-redirect"
if "$s" route "$pid" bridge proxy 1 5; then fail "published DNS without LAN redirect"; fi
[ ! -s "$z/lists/rt-bridge.txt" ] || fail "failed redirect blocked strategies"
if grep -q ' 10.171.171.171$' "$t/config"; then fail "DNS points to an unusable listener"; fi
rm "$t/no-redirect"
"$s" route "$pid" bridge proxy 1 5
[ "$(grep -c ' 10.171.171.171$' "$t/config")" = 5 ] || fail "missing pins after recovery"
sh "$t/main" stop
kill -0 "$pid" || fail "internal maintenance stopped bridge"
"$s" route "$pid" fallback down 0 5
# Hold the first DNS write until the normal lock budget has been exhausted.
cat > "$t/bin/usleep" <<'EOF'
#!/bin/sh
echo wait >> "$FIX/retries"
if [ "$(wc -l < "$FIX/retries")" -ge 100 ]; then touch "$FIX/release"; fi
EOF
chmod +x "$t/bin/usleep"
touch "$t/slow"
"$s" route "$pid" bridge proxy 1 5 &
writer=$!
for i in 1 2 3 4 5; do [ ! -f "$t/busy" ] || break; sleep 1; done
[ -f "$t/busy" ] || fail "did not reach slow DNS"
echo ENABLED=0 > "$z/config"
ENGINE_RC=1 sh "$t/main" stop && fail "engine error hidden"
if wait "$writer"; then fail "late recovery published a healthy bridge after stop"; fi
[ -f "$t/release" ] && [ ! -f "$RT_RUN/z2k-rt.child" ] || fail "stop gave up while the writer was active"
if grep -q ' 10.171.171.171$' "$t/config"; then fail "race restored DNS after stop"; fi
rm "$t/slow" "$t/bin/usleep"
ok "manual stop waits for a slow DNS update even after the main engine reports an error"
"$s" route "$pid" bridge proxy 1 5 2>/dev/null && fail "late hook succeeded"
"$s" start
[ ! -e "$RT_RUN/z2k-rt-proxy.pid" ] && [ ! -e "$RT_RUN/z2k-rt.child" ] || fail "bridge restarted after stop"
if grep -q ' 10.171.171.171$' "$t/config"; then fail "manual stop left the pins"; fi
grep -qxF 'ip host other.example 192.0.2.9' "$t/config" || fail "unrelated DNS changed"
ok "manual stop survives a stale callback and boot, internal stop keeps the bridge"
echo ENABLED=1 > "$z/config"
echo MARK=0x2d > "$t/opt/etc/init.d/S99d2k"
chmod +x "$t/opt/etc/init.d/S99d2k"
sh "$t/main" start
grep -q -- '--so-mark=0x2d' "$t/args" || fail "D2K equality broken"
"$s" stop
[ ! -s "$z/lists/rt-bridge.txt" ] || fail "stopping just the bridge left strategies excluded"
touch "$t/legacy"
printf '# initial\n' > "$z/lists/rt-bridge.txt"
"$s" start
[ ! -e "$t/rejected" ] && kill -0 "$(cat "$RT_RUN/z2k-rt.child")" || fail "old binary stuck in a restart loop"
grep -q ' legacy ' "$RT_RUN/z2k-rt.status" || fail "old worker reported automatic recovery"
[ "$(grep -c ' 10.171.171.171$' "$t/config")" = 5 ] || fail "lost existing bridge on partial upgrade"
"$s" stop
ok "a preserved old binary keeps serving without the new option"
cp "$z/lists/rt-domains.txt" "$z/lists/rt-bridge.txt"
echo 'ip host rutracker.org 10.171.171.171' >> "$t/config"
rm "$t/opt/sbin/z2k-rt-proxy"
"$s" start
[ ! -s "$z/lists/rt-bridge.txt" ] || fail "missing binary left strategies excluded"
if grep -q ' 10.171.171.171$' "$t/config"; then fail "stale DNS with no binary"; fi
ok "stopping only the bridge or missing its executable releases DNS and strategies"
sed -n '/^Z2K_RT_SKIP=/,/^# Keep the owned clamp/p' "$root/files/S99zapret2.new" > "$t/post"
ZAPRET_BASE=$z
DESYNC_MARK=0x40000000
. "$t/post"
ipt_print_op() { :; }
ipt_mark_filter() { :; }
ipt_add_del() { echo "$*"; }
ipt6_add_del() { echo "$*"; }
for family in 4 6; do
    "_fw_nfqws_post$family" 1 '-p tcp --dport 443' 200 wan > "$t/rules"
    grep -qF -- '-m mark ! --mark 0x2d -m mark ! --mark 0x40000000/0x40000000' "$t/rules" ||
        fail "IPv$family still queues marked probes"
done
ok "manual start respects the exact D2K mark in the listener and both outgoing queues"
(
    . "$root/lib/openwrt/env.sh"
    ZAPRET2_DIR=$z
    INIT_SCRIPT=$t/ow
    echo ENABLED=0 > "$z/config"
    printf '#!/bin/sh\necho "$1" >> "$FIX/engine"\n' > "$INIT_SCRIPT"
    printf '#!/bin/sh\nexit 1\n' > "$INIT_SCRIPT-rt"
    chmod +x "$INIT_SCRIPT" "$INIT_SCRIPT-rt"
    if ow_service_manage stop; then fail "auxiliary stop failure was hidden"; fi
    grep -qx stop "$t/engine" || fail "failed auxiliary stop left OpenWrt engine running"
)
ok "OpenWrt still stops the engine when stopping the bridge fails"
printf '\nPASSED: %d\nFAILED: 0\n' "$n"
