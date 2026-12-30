#!/bin/sh
# Запускать только через run.sh внутри одноразового контейнера.
set -eu
[ -f /fixture/z2k.sh ] && [ -f /tmp/version ] || exit 2
z=/opt/zapret2
addr=127.0.0.1
stage=platform
trap 'rc=$?; [ "$rc" = 0 ] || echo "FAILED $stage ($rc)" >&2' EXIT
step() { stage=$1; echo "==> $stage"; }
fail() { echo "$*" >&2; exit 1; }
expect_fail() {
    local needle=$1
    shift
    if "$@" >/tmp/reject.log 2>&1; then fail "unexpected success ($needle)"; fi
    grep -qF "$needle" /tmp/reject.log || { tail -5 /tmp/reject.log; fail "expected $needle"; }
}
wait_for() {
    local n=0
    until "$@"; do
        n=$((n + 1))
        [ "$n" -lt 20 ] || fail "timeout in $stage"
        sleep 1
    done
}
queued() { awk '$1 == 200 {ok=1} END {exit !ok}' /proc/net/netfilter/nfnetlink_queue; }
absent() { ! "$@" >/dev/null 2>&1; }
boot_service() {
    local link
    for link in /etc/rc.d/S??"$1"; do "$link" boot; done
}
api() {
    local request=$1
    shift
    curl-real -fsS --max-time 12 --noproxy '*' -u "z2k:$(cat "$z/webpanel/password")" \
        -H 'X-Z2K-Panel: 1' "http://$addr:1987/cgi-bin/api/$request" "$@"
}
status_is() {
    [ "$(api status | jsonfilter -e '@.service')" = "$1" ]
}
run_job() {
    local id
    id=$(api "$1" -d "${2:-}" | jsonfilter -e '@.job')
    case "$id" in ''|*[!0-9]*) fail "no job for $1" ;; esac
    wait_for test -s "/tmp/z2k-job-$id.exit"
    job_rc=$(cat "/tmp/z2k-job-$id.exit")
    job_log="/tmp/z2k-job-$id.log"
}
job() {
    run_job "$@"
    if [ "$job_rc" != 0 ]; then
        grep '^\[FAIL\]' "$job_log" || :
        tail -5 "$job_log"
        fail "job $1"
    fi
}
reject_job() {
    local reason=$1
    shift
    run_job "$@"
    if [ "$job_rc" = 0 ] || grep -qF 'Готово ✓' "$job_log" || ! grep -qF "$reason" "$job_log"; then
        tail -8 "$job_log"
        fail "expected $1 to fail with $reason"
    fi
}
protected() {
    [ "$(curl-real -s --max-time 2 --noproxy '*' -o /dev/null -w '%{http_code}' "http://$addr:1987$1")" = 401 ]
}
luci=http://127.0.0.1:8181/cgi-bin/luci/admin
check_luci_menu() {
    local menu=/tmp/luci-menu.json
    curl-real -fsS --max-time 4 -b /tmp/luci.cookies "$luci/menu" -o "$menu"
    [ "$(jsonfilter -i "$menu" -e '@.children.admin.children.services.title')" = Services ] ||
        fail 'LuCI Services unavailable'
    [ "$(jsonfilter -i "$menu" -e '@.children.admin.children.services.children.z2k.title')" = "$1" ] ||
        fail "expected LuCI Services entry: '$1'"
}
luci_target() {
    curl-real -sS --max-time 4 -o /dev/null -w '%{http_code}:%{redirect_url}' "$@" "$luci/services/z2k"
}
check_luci() {
    local target
    check_luci_menu Z2K
    target=$(luci_target -b /tmp/luci.cookies)
    [ "$target" = "302:http://$addr:${1:-1987}/" ] || fail "LuCI target: $target"
}
tunnel() { [ "$(api status | jsonfilter -e '@.tunnel.running')" = "$1" ]; }
platform=$(sh /fixture/z2k.sh platform)
case "$1" in 24.*) pm=opkg ;; 25.*) pm=apk ;; esac
case "$2" in arm64) bin=linux-arm64 ;; amd64) bin=linux-x86_64 ;; esac
echo "$platform"
case "$platform" in "OpenWrt $1 beta "*" $pm $bin") ;; *) fail "detected $platform" ;; esac
[ ! -e "$z" ]
step "unsupported version, architecture and bootstrap transport"
cp /etc/openwrt_release /tmp/stock-release
sed -i "s/^DISTRIB_RELEASE=.*/DISTRIB_RELEASE='23.05.5'/" /etc/openwrt_release
expect_fail 'поддерживает 24.10 и 25.12' sh /fixture/z2k.sh install
sed "s/^DISTRIB_ARCH=.*/DISTRIB_ARCH='mips64'/" /tmp/stock-release > /etc/openwrt_release
expect_fail 'Нет совместимого комплекта' sh /fixture/z2k.sh install
cp /tmp/stock-release /etc/openwrt_release
mkdir /tmp/bootstrap
mv /usr/bin/curl /tmp/bootstrap/wget
PATH=/tmp/bootstrap:$PATH sh /fixture/z2k.sh check | grep -q 'p-900.1'
mv /tmp/bootstrap/wget /usr/bin/curl
touch /tmp/fail-direct
sh /fixture/z2k.sh check | grep -q 'p-900.1'
[ -s /tmp/used-shared-fetch ]
rm /tmp/fail-direct
[ ! -e "$z" ]
step "nfnetlink_queue present but nft queue unavailable"
(
    . /fixture/lib/openwrt/packages.sh
    OW_PM=$pm
    die() { fail "$*"; }
    [ -e /proc/net/netfilter/nfnetlink_queue ] || fail 'missing base queue'
    # Ядро у контейнеров общее. Имитируем отсутствие выражения и его
    # появление после установки пакета, не выгружая модули хоста.
    before=$(nft list tables)
    nft() {
        case " $* " in *" queue "*) [ ! -e /tmp/no-queue ] || return 1 ;; esac
        command nft "$@"
    }
    modprobe() { return 1; }
    install_queue() {
        case " $* " in
            *" kmod-nft-queue "*) [ "$broken" = 1 ] || rm -f /tmp/no-queue ;;
            *) fail "unexpected package request $*" ;;
        esac
    }
    opkg() {
        case "$1" in
            status) command opkg "$@" ;;
            update) return 0 ;;
            install) install_queue "$@" ;;
            *) fail "unexpected opkg $*" ;;
        esac
    }
    apk() { if [ "$1" = info ]; then command apk "$@"; else install_queue "$@"; fi; }
    touch /tmp/no-queue
    broken=0
    ow_dependencies
    [ ! -e /tmp/no-queue ] || fail "missing nft queue was ignored by $pm"
    broken=1
    touch /tmp/no-queue
    if (ow_dependencies) >/tmp/deps.log 2>&1; then fail 'accepted unusable nft queue'; fi
    tail -1 /tmp/deps.log | grep -qF kmod-nft-queue || fail 'no package hint'
    rm /tmp/no-queue
    [ "$before" = "$(nft list tables)" ] || fail 'package check changed nftables'
)
step "foreign installation"
mkdir -p "$z"
echo keep > "$z/foreign"
expect_fail 'другая установка' sh /fixture/z2k.sh install
[ "$(cat "$z/foreign")" = keep ]
rm "$z/foreign"
rmdir "$z"
nft add table inet fixture
nft add chain inet fixture preserved
step "existing service and installation lock"
echo kept >/etc/init.d/z2k
expect_fail 'Чужой файл' sh /fixture/z2k.sh install
[ "$(cat /etc/init.d/z2k)" = kept ]
[ ! -e "$z" ]
rm /etc/init.d/z2k
nft add table inet z2k
nft add chain inet z2k fixture
expect_fail 'Чужая таблица inet z2k' sh /fixture/z2k.sh install
nft list chain inet z2k fixture >/dev/null
[ ! -e "$z" ]
nft delete table inet z2k
(
    exec 7>/var/lock/z2k-install.lock
    busybox flock 7
    expect_fail 'уже выполняется' sh /fixture/z2k.sh install
)
step "LuCI before installation"
# Только в одноразовом контейнере. Входим в штатную LuCI, прогреваем кеш меню.
printf 'local-luci-test\nlocal-luci-test\n' | passwd root >/dev/null 2>&1
rpcd >/tmp/rpcd.log 2>&1 &
uhttpd -f -p 127.0.0.1:8181 -h /www -x /cgi-bin >/tmp/uhttpd.log 2>&1 &
luci_login() {
    ubus list session >/dev/null 2>&1 || return 1
    [ "$(curl-real -s --max-time 4 -o /dev/null -c /tmp/luci.cookies -w '%{http_code}' \
        -d 'luci_username=root&luci_password=local-luci-test' "$luci")" = 302 ]
}
wait_for luci_login
check_luci_menu ''
step "signed installation"
sh /fixture/z2k.sh install >/tmp/install.log 2>&1 || { tail -12 /tmp/install.log; exit 1; }
[ "$(cat "$z/.z2k-installed-tag")" = p-900.1 ]
[ ! -e /opt/etc/init.d/S99zapret2 ]
[ ! -e /opt/etc/ndm ]
[ -s "$z/etc/strategies.conf" ]
[ -s "$z/etc/quic_strategies.conf" ]
z2k check | grep -q 'p-900.1'
z2k update | grep -q 'Уже установлен p-900.1'
[ -x "$z/bin/z2k-detect" ]
[ ! -e "$z/bin/z2k-warpd" ]
du -sk "$z"
"$z/bin/z2k-detect" media -h > /tmp/media-help 2>&1 || grep -qi 'usage' /tmp/media-help
[ -f /tmp/z2k-media/receipt ]
[ -d /tmp/z2k-meta-observe ]
[ -d /tmp/z2k-meta-dns-observe ]
/etc/init.d/z2k enabled
/etc/init.d/z2k-panel enabled
/etc/init.d/z2k-scheduler enabled
wait_for /etc/init.d/z2k-scheduler running scheduler
wait_for queued
wait_for protected /
protected /cgi-bin/api/status
wait_for status_is active
curl-real -fsS -u "z2k:$(cat "$z/webpanel/password")" "http://$addr:1987/" | grep -q 'data-platform="openwrt"'
step "LuCI menu, login and loopback-only panel"
check_luci_menu Z2K
[ "$(luci_target)" = '403:' ] || fail 'expected LuCI login'
[ "$(luci_target -b /tmp/luci.cookies)" = '503:' ] || fail 'unexpected loopback redirect'
step "OpenWrt panel password"
old_pass=$(cat "$z/webpanel/password")
new_pass='local test $!\z=7'
panel_code() {
    curl-real -sS --max-time 3 --noproxy '*' -o /dev/null -w '%{http_code}' \
        -u "z2k:$1" "http://$addr:1987/"
}
printf '\n\n' | expect_fail 'Пустой' z2k passwd
printf 'different\nagain\n' | expect_fail 'не совпадают' z2k passwd
printf 'incomplete\n' | expect_fail 'отменена' z2k passwd
(
    exec 7>/var/lock/z2k-install.lock
    busybox flock 7
    printf 'busy\nbusy\n' | expect_fail 'Установка занята' z2k passwd
)
[ "$(cat "$z/webpanel/password")" = "$old_pass" ]
[ "$(panel_code "$old_pass")" = 200 ]
printf '%s\n%s\n' "$new_pass" "$new_pass" | z2k passwd >/tmp/passwd.log 2>&1
if grep -qF "$new_pass" /tmp/passwd.log; then fail 'password printed'; fi
[ "$(panel_code "$old_pass")" = 401 ]
[ "$(panel_code "$new_pass")" = 200 ]
[ "$(cat "$z/webpanel/password")" = "$new_pass" ]
printf '7\n%s\n%s\n' 'second-panel-pass' 'second-panel-pass' | z2k
[ "$(panel_code "$new_pass")" = 401 ]
[ "$(panel_code 'second-panel-pass')" = 200 ]
for file in password httpd.conf; do
    case "$(ls -ld "$z/webpanel/$file")" in
        -rw-------\ *) ;;
        *) fail "wrong mode $file" ;;
    esac
done
queued
step "local traffic via the kernel queue"
mkdir -p /tmp/test-www
echo router-test > /tmp/test-www/probe
printf 'server.document-root = "/tmp/test-www"\nserver.bind = "127.0.0.1"\nserver.port = 80\n' >/tmp/test.conf
lighttpd -D -f /tmp/test.conf >/tmp/test-http.log 2>&1 &
server=$!
probe() { [ "$(curl-real --noproxy '*' -fsS --max-time 3 http://127.0.0.1/probe 2>/dev/null)" = router-test ]; }
seq_before=$(awk '$1==200 {print $8}' /proc/net/netfilter/nfnetlink_queue)
wait_for probe
seq_after=$(awk '$1==200 {print $8}' /proc/net/netfilter/nfnetlink_queue)
[ "$seq_after" -gt "$seq_before" ] || fail 'NFQUEUE did not process traffic'
nft list chain inet z2k outgoing | grep -Eq 'tcp dport .*counter packets [1-9].*queue .*200'
# Четыре основных правила IPv4 без дополнительных очередей для видео.
z2k diag > /tmp/initial.diag
grep -q 'Видео YouTube выключено' /tmp/initial.diag || fail 'expected video option off by default'
grep -Eq 'правил очереди 4 пакетов [1-9][0-9]*$' /tmp/initial.diag || {
    grep 'правил очереди' /tmp/initial.diag
    fail 'diagnostics missed active queue rules'
}
kill "$server"
wait "$server" || :
step "panel service control"
job service/stop
wait_for absent queued
wait_for absent /etc/init.d/z2k-rt running tunnel
wait_for absent test -e /tmp/hosts/z2k-rt
# Restarting the auxiliary service alone cannot undo a manual stop.
boot_service z2k-rt
absent queued
absent /etc/init.d/z2k-rt running tunnel
absent nft list table inet z2k
status_is stopped
rm -f /tmp/z2k-gv-ips.txt
job service/start
queued || fail 'panel finished before NFQUEUE was ready'
wait_for /etc/init.d/z2k-rt running tunnel
wait_for test -s /var/run/z2k-rt.child
kill -0 "$(cat /var/run/z2k-rt.child)"
absent test -e /tmp/hosts/z2k-rt
[ ! -e /tmp/z2k-gv-ips.txt ]
# Проверяем именно применение списков без внешней сети.
apply_lists() (
    Z2K_UL_SOURCE_ONLY=1
    . "$z/z2k-update-lists.sh"
    restart_for_updated_lists "$1"
)
step "panel reports failed nft transaction"
mv /usr/sbin/nft /usr/sbin/nft.real
cat >/usr/sbin/nft <<'EOF'
#!/bin/sh
if [ "$1" = -f ] && grep -q 'queue num 200 bypass' "$2"; then
    echo "queue: Could not process rule: No such file or directory" >&2
    exit 1
fi
exec /usr/sbin/nft.real "$@"
EOF
chmod +x /usr/sbin/nft
pending="$z/.update-lists-restart-pending"
if apply_lists 1; then fail 'list reload ignored nft failure'; fi
[ -d "$pending" ] || fail 'missing retry after failed list reload'
mv /usr/sbin/nft /tmp/nft-reject
mv /usr/sbin/nft.real /usr/sbin/nft
z2k start
queued
z2k stop
apply_lists 0
absent queued
absent /etc/init.d/z2k running engine
[ ! -d "$pending" ] || fail 'CLI stop left a pending restart'
grep -qx ENABLED=0 "$z/config"
z2k start
step "published lists, real ETag responses and engine PID"
sh /fixture/list-reload.sh
mv /usr/sbin/nft /usr/sbin/nft.real
mv /tmp/nft-reject /usr/sbin/nft
reject_job 'queue: Could not process rule' toggle/dynamic-ttl value=0
wait_for absent queued
reject_job 'queue: Could not process rule' service/start
grep -qF kmod-nft-queue "$job_log" || fail 'no package hint after nft failure'
absent queued
mv /usr/sbin/nft.real /usr/sbin/nft
step "procd running without the configured queue"
mv "$z/nfq2/nfqws2" "$z/nfq2/nfqws2.real"
cat >"$z/nfq2/nfqws2" <<'EOF'
#!/bin/sh
case " $* " in *" --dry-run "*) exec "$0.real" "$@" ;; esac
exec sleep 60
EOF
chmod +x "$z/nfq2/nfqws2"
reject_job 'NFQUEUE' service/restart
/etc/init.d/z2k running engine || fail 'engine not running'
absent queued
job service/stop
mv "$z/nfq2/nfqws2.real" "$z/nfq2/nfqws2"
step "panel service recovery"
job service/start
queued
job service/restart
status_is active || fail 'panel reported a premature restart'
step "list reload after panel stop and CLI start"
job service/stop
z2k start
grep -qx ENABLED=1 "$z/config"
queued
before_pid=$(pidof nfqws2)
apply_lists 1
queued
[ "$(pidof nfqws2)" != "$before_pid" ] || fail 'list reload skipped after CLI start'
step "interrupted list update before restart"
publish_test_list() (
    Z2K_UL_SOURCE_ONLY=1
    . "$z/z2k-update-lists.sh"
    candidate=$(mktemp "$z/lists/.test-list.XXXXXX")
    printf '%s\n' "$1" > "$candidate"
    publish_updated_list "$candidate" "$z/lists/.test-list"
)
before_pid=$(pidof nfqws2)
publish_test_list first
apply_lists 0
queued || fail 'queue unavailable after publishing lists'
[ "$(pidof nfqws2)" != "$before_pid" ] || fail 'no restart after interrupted publication'
publish_test_list second
z2k stop
apply_lists 0
wait_for absent queued
absent /etc/init.d/z2k running engine
absent nft list table inet z2k
rm "$z/lists/.test-list"
z2k start
queued
step "TCP16 killed during config validation, stop while the validator is still alive"
# Пустая проба отключает механизм. Комментарий заставляет пройти пересборку
# независимо от исходного состояния тестового роутера.
echo '# --lua-desync=z2k_sni_fake' >> "$z/config"
mv "$z/z2k-config-validator.sh" /tmp/validator.orig
cat > "$z/z2k-config-validator.sh" <<'VALIDATOR'
echo "$$" > /tmp/validating
while [ ! -f /tmp/release-validator ]; do sleep 1; done
VALIDATOR
DETECT=/bin/true sh "$z/z2k-tcp16-probe.sh" >/tmp/probe.log 2>&1 &
probe_pid=$!
wait_for test -s /tmp/validating
[ -d "$z/config.z2k-flaglock" ] || fail 'TCP16 validated outside config lock'
kill -KILL "$probe_pid"
wait "$probe_pid" 2>/dev/null || :
(z2k stop && touch /tmp/stop-complete) &
stop_pid=$!
wait_for test -f /tmp/stop-complete
wait "$stop_pid"
kill -0 "$(cat /tmp/validating)" || fail 'stop waited for validator exit'
grep -qx ENABLED=0 "$z/config"
wait_for absent queued
touch /tmp/release-validator
mv /tmp/validator.orig "$z/z2k-config-validator.sh"
wait_for absent kill -0 "$(cat /tmp/validating)"
grep -qx ENABLED=0 "$z/config"
absent /etc/init.d/z2k running engine
z2k start
step "recover abandoned locks, save and reset a strategy through CGI"
mkdir -p "$z/config.z2k-flaglock/99999999" /tmp/z2k-strategy-config.lock
echo 99999999 > /tmp/z2k-strategy-config.lock/pid
before_pid=$(pidof nfqws2)
api 'strategy/pool/save?pool=rkn_tcp' --data-binary "@$z/extra_strats/TCP/RKN/Strategy.txt" | grep -q '"restarted":true'
queued
[ "$(pidof nfqws2)" != "$before_pid" ] || fail 'strategy not loaded'
pool_dir="$z/lists/custom-strategies"
[ -s "$pool_dir/rkn_tcp.txt" ]
mkdir -p "$pool_dir/.strategy.abandoned"
echo old > "$pool_dir/.strategy.abandoned/original"
z2k snapshot
cmp "$pool_dir/rkn_tcp.txt" "$z/state/snapshot/lists/custom-strategies/rkn_tcp.txt"
[ ! -e "$z/state/snapshot/lists/custom-strategies/.strategy.abandoned" ] || fail 'snapshot included temporary pool'
rm -rf "$pool_dir/.strategy.abandoned"
step "CLI snapshot while the panel is resetting a pool"
# Останавливаем настоящий CGI после удаления пула, пока рядом с ним лежит
# резервная копия и на диске ещё старый config. Меняется только момент записи.
echo '# before pool reset' >> "$z/config"
cat > "$z/bin/rm" <<'HOLD'
#!/bin/sh
/bin/rm "$@" || exit 1
if [ "$*" = "-f /opt/zapret2/lists/custom-strategies/rkn_tcp.txt" ]; then
    touch /tmp/pool-removed
    i=0
    until [ -f /tmp/allow-publish ]; do
        i=$((i+1))
        [ "$i" -lt 12 ] || exit 1
        sleep 1
    done
fi
HOLD
chmod +x "$z/bin/rm"
api strategy/pool/reset -d pool=rkn_tcp >/tmp/reset-status &
reset_pid=$!
wait_for test -f /tmp/pool-removed
[ ! -e "$pool_dir/rkn_tcp.txt" ]
[ -n "$(find "$pool_dir" -name original)" ]
(z2k snapshot && touch /tmp/snapped) &
snapshot_pid=$!
sleep 1
[ ! -f /tmp/snapped ] || fail 'snapshot published an incomplete strategy'
touch /tmp/allow-publish
wait "$reset_pid"
wait "$snapshot_pid"
/bin/rm -f "$z/bin/rm"
grep -q '"restarted":true' /tmp/reset-status
cmp "$z/config" "$z/state/snapshot/config"
absent grep -qx '# before pool reset' "$z/state/snapshot/config"
[ ! -e "$z/state/snapshot/lists/custom-strategies/rkn_tcp.txt" ]
[ -z "$(find "$z/state/snapshot" -name '.strategy.*')" ]
z2k stop
wait_for absent queued
grep -qx ENABLED=0 "$z/config"
rm -f /tmp/z2k-strategy-config.lock/pid
rmdir /tmp/z2k-strategy-config.lock 2>/dev/null || :
z2k start
queued
step "regenerate shared profiles"
job toggle/category-discord-voice value=0
wait_for status_is active
grep -qx 'Z2K_CATEGORY_DISCORD_VOICE=0' "$z/config"
job toggle/dynamic-ttl value=0
wait_for status_is active
grep -qx 'Z2K_DYNAMIC_TTL=0' "$z/config"
step "manual configuration snapshot and restore"
z2k validate >/tmp/validate.log 2>&1 || { tail -7 /tmp/validate.log; exit 1; }
z2k snapshot
echo temporary.example >> "$z/lists/whitelist.txt"
printf 'n\n' | z2k rollback
grep -qx temporary.example "$z/lists/whitelist.txt"
cp -p "$z/state/snapshot/config" /tmp/saved.conf
echo 'NFQWS2_OPT=""' >> "$z/state/snapshot/config"
if printf 'y\n' | z2k rollback >/tmp/refuse.log 2>&1; then fail 'accepted invalid config'; fi
grep -qx temporary.example "$z/lists/whitelist.txt"
wait_for status_is active
cp -p /tmp/saved.conf "$z/state/snapshot/config"
printf 'y\n' | z2k rollback
if grep -qx temporary.example "$z/lists/whitelist.txt"; then fail 'snapshot not restored'; fi
wait_for status_is active
step "YouTube video off by default, enable WS, switch to Preflight and back"
grep -qx 'Z2K_YOUTUBE_VIDEO_ENABLED=0' "$z/config"
grep -qx 'Z2K_YOUTUBE_VIDEO_METHOD=ws' "$z/config"
grep -q -- 'key=gv_tcp:' "$z/config"
absent grep -qE -- 'z2k_preflight:|z2k_ws_window:' "$z/config"
absent nft list chain inet z2k preflight_reply
absent nft list chain inet z2k ws_mark
for mode in ws preflight ws; do
    if grep -qx 'Z2K_YOUTUBE_VIDEO_ENABLED=0' "$z/config"; then
        job toggle/gv-preflight value=1
    else
        job youtube/ws-mode "value=$mode"
    fi
    wait_for status_is active
    grep -qx 'Z2K_YOUTUBE_VIDEO_ENABLED=1' "$z/config"
    grep -qx "Z2K_YOUTUBE_VIDEO_METHOD=$mode" "$z/config"
    if [ "$mode" = preflight ]; then
        grep -q -- '--lua-desync=z2k_preflight:' "$z/config"
        nft list chain inet z2k preflight_reply | grep -q 'tcp sport 443 .*queue .*200'
        absent nft list chain inet z2k ws_mark
        absent test -f /var/run/z2k-ws.4
    else
        grep -q -- '--name=GooglevideoWS .*z2k_ws_window:.*key=gv_tcp:.*:strategy=1' "$z/config"
        absent grep -q -- '--lua-desync=z2k_preflight:' "$z/config"
        absent nft list chain inet z2k preflight_reply
    fi
done
step "nftables, IPv4/IPv6, exclusions"
api exclude/add -d 'entry=192.0.2.0%2F24' | grep -q '"ok":true'
nft list set inet z2k exclude4 | grep -q 192.0.2.0/24
api exclude/delete -d 'entry=192.0.2.0%2F24' | grep -q '"ok":true'
! nft list set inet z2k exclude4 | grep -q 192.0.2.0/24 || fail 'delete IPv4'
ip -6 route add default dev lo
sed -i 's/^DISABLE_IPV6=.*/DISABLE_IPV6=0/' "$z/config"
api exclude/add -d 'entry=2001%3Adb8%3A%3A%2F32' | grep -q '"ok":true'
nft list set inet z2k exclude6 | grep -q '2001:db8::/32'
nft list set inet z2k wan6 | grep -q '"lo"'
step "default route changes and WAN hotplug"
ip link add wan0 type dummy
ip link set wan0 up
ip route replace default dev wan0
ACTION=ifup INTERFACE=wan sh /etc/hotplug.d/iface/97-z2k
nft list set inet z2k wan4 | grep -q '"wan0"'
nft list set inet z2k wan6 | grep -q '"lo"'
ip route del default dev wan0
ACTION=ifdown INTERFACE=wan sh /etc/hotplug.d/iface/97-z2k
if nft list set inet z2k wan4 | grep -q 'wan0'; then fail 'old WAN still selected'; fi
ip route add default dev lo
ACTION=ifupdate INTERFACE=wan sh /etc/hotplug.d/iface/97-z2k
nft list set inet z2k wan4 | grep -q '"lo"'
ip link del wan0
nft list table inet z2k > /tmp/after-hotplug.nft
# Четыре обычных правила на семейство, продолжение WS и ответы WS после DNAT.
for family in 4 6; do
    grep "nfproto ipv$family " /tmp/after-hotplug.nft > /tmp/hotplug-family.nft
    [ "$(grep -v 'ct mark &' /tmp/hotplug-family.nft | grep -c 'ct .* packets 1-.*queue .*200')" = 4 ] ||
        fail "IPv$family: missing or duplicate base queue rules after hotplug"
    grep -q "oifname @wan$family .*tcp window 1 ct mark set .*0x02000000" /tmp/hotplug-family.nft ||
        fail "IPv$family: WS SYN marking missing after hotplug"
    grep -q "oifname @wan$family .*tcp dport 443 ct mark & 0x02000000 != .*ct original packets > 20 .*queue .*200" /tmp/hotplug-family.nft ||
        fail "IPv$family: WS queue missing after hotplug"
    nft list chain inet z2k incoming | grep -q "nfproto ipv$family .*iifname @wan$family .*tcp sport 443 ct mark & 0x02000000 != .*return" ||
        fail "IPv$family: WS reply must skip the queue before DNAT"
    nft list chain inet z2k ws_reply | grep -q "nfproto ipv$family .*iifname @wan$family .*tcp sport 443 ct mark & 0x02000000 != .*ct reply packets 1-10 .*queue .*200" ||
        fail "IPv$family: WS reply missing after DNAT"
    [ -f "/var/run/z2k-ws.$family" ] || fail "IPv$family: WS readiness missing after hotplug"
done
[ "$(grep -c 'queue .*200' /tmp/after-hotplug.nft)" = 12 ] || fail 'unexpected queue rules after hotplug'
nft list chain inet fixture preserved >/dev/null
step "WAN hotplug concurrent with CLI stop"
mv /bin/ubus /bin/ubus.real
cat >/bin/ubus <<'EOF'
#!/bin/sh
if [ "${Z2K_TEST_PAUSE_HOTPLUG:-0}" = 1 ] && [ "$1 $2 $3" = 'call service list' ]; then
    /bin/ubus.real "$@" || exit 1
    touch /tmp/z2k-hotplug-checked
    seconds=0
    while [ ! -f /tmp/z2k-hotplug-continue ]; do
        seconds=$((seconds + 1))
        [ "$seconds" -lt 20 ] || exit 1
        sleep 1
    done
    exit 0
fi
exec /bin/ubus.real "$@"
EOF
chmod +x /bin/ubus
for action in ifup ifdown ifupdate; do
    rm -f /tmp/z2k-hotplug-checked /tmp/z2k-hotplug-continue
    ACTION="$action" INTERFACE=wan Z2K_TEST_PAUSE_HOTPLUG=1 sh /etc/hotplug.d/iface/97-z2k &
    hotplug_pid=$!
    wait_for test -f /tmp/z2k-hotplug-checked
    # If hotplug did not take the service lock, force stop to finish before
    # the hotplug handler consumes a successful procd running response.
    if (exec 7>"$z/.service.lock"; busybox flock -n 7); then
        z2k stop
        touch /tmp/z2k-hotplug-continue
    else
        z2k stop &
        stop_pid=$!
        touch /tmp/z2k-hotplug-continue
        wait "$stop_pid"
    fi
    wait "$hotplug_pid"
    absent nft list table inet z2k || fail "hotplug $action restored nft rules after stop"
    wait_for absent queued
    absent /etc/init.d/z2k running engine
    z2k start
    queued || fail "queue missing on start after $action"
    nft list set inet z2k wan4 | grep -q '"lo"'
done
mv /bin/ubus.real /bin/ubus
rm -f /tmp/z2k-hotplug-checked /tmp/z2k-hotplug-continue
step "netifd LAN and Telegram"
ip link add lan0 type veth peer name lan-peer
ip link set lan-peer up
ip link set lan0 up
cat >/etc/config/network <<'NET'
config interface 'lan'
 option device 'lan0'
 option proto 'static'
 option ipaddr '192.168.77.1'
 option netmask '255.255.255.0'
NET
netifd -S -h /bin/true >/tmp/netifd.log 2>&1 &
lan_ready() { ubus call network.interface.lan status 2>/dev/null | grep -q 192.168.77.1; }
wait_for lan_ready
ACTION=ifup INTERFACE=lan sh /etc/hotplug.d/iface/97-z2k
addr=192.168.77.1
wait_for protected /
step "LuCI opens the current LAN panel with its own login"
check_luci
[ "$(luci_target -L -b /tmp/luci.cookies)" = '401:' ] || fail 'expected Z2K login'
echo 21987 > "$z/webpanel/port"
/etc/init.d/z2k-panel reload
wait_for curl-real -s --max-time 2 -o /dev/null "http://$addr:21987/"
check_luci 21987
echo 1987 > "$z/webpanel/port"
/etc/init.d/z2k-panel reload
wait_for protected /
check_luci
# procd reports a running process before its ports are ready for redirect.
tg_rule() { nft list chain inet z2k_tg lan 2>/dev/null | grep -q "iifname \"$1\".*redirect to :1443"; }
wait_for tunnel true
wait_for tg_rule lan0
step "Telegram from a late Tailscale interface"
sh /fixture/telegram.sh
job tunnel/disable
wait_for tunnel false
wait_for absent nft list table inet z2k_tg
boot_service z2k-telegram
absent /etc/init.d/z2k-telegram running tunnel || fail 'boot enabled a disabled Telegram tunnel'
job tunnel/enable
wait_for tunnel true
wait_for tg_rule tailscale0
ubus call network.interface.lan down
ACTION=ifdown INTERFACE=lan sh /etc/hotplug.d/iface/97-z2k
addr=127.0.0.1
wait_for protected /
ubus call network.interface.lan up
wait_for lan_ready
ACTION=ifup INTERFACE=lan sh /etc/hotplug.d/iface/97-z2k
addr=192.168.77.1
wait_for protected /
wait_for tg_rule tailscale0
step "diagnostics and media helper"
api diag/download > /tmp/report
grep -q 'NFQUEUE 200' /tmp/report
grep -q '=== end of diag ===' /tmp/report
if grep -Eq '192\.168\.77\.|Z2K_RELAY|SECRET|password=' /tmp/report; then fail 'private data in report'; fi
z2k media 'https://example.test' >/tmp/bad-domain 2>&1 && fail 'expected domain validation'
grep -q 'Введите домен' /tmp/bad-domain
api pools | jsonfilter -e '@.pools.rkn_tcp' | grep -Eq '^[1-9][0-9]*$'
expect_fail 'Добавьте домен' z2k media not-listed.example.test
grep -q 'not-listed.example.test unlisted' /tmp/z2k-media/result
step "dnsmasq local records"
mkdir -p /tmp/hosts
echo '192.0.2.20 kept.test' >/tmp/hosts/from-user
ubus call service set '{"name":"dnsmasq","instances":{"test":{"command":["/usr/sbin/dnsmasq","-k","--no-resolv","--no-hosts","--addn-hosts=/tmp/hosts","--listen-address=127.0.0.1","--bind-interfaces","--user=root"]}}}'
dns_has() { nslookup "$1" 127.0.0.1 2>/dev/null | grep -qF "$2"; }
wait_for dns_has kept.test 192.0.2.20
step "RuTracker route switch with real dnsmasq and the running bridge"
rt_child=$(cat /var/run/z2k-rt.child)
rt_report() { sh "$z/lib/openwrt/proxy.sh" route "$rt_child" "$@"; }
# The container is deliberately offline. Pause its external probes while
# replaying confirmed observations to the real system hook.
kill -STOP "$rt_child"
engine=$(pidof nfqws2)
rt_report bridge proxy 4 5
wait_for dns_has rutracker.org 10.171.171.171
api status | jsonfilter -e '@.rutracker.mode' | grep -qx proxy
nft list chain inet z2k_rt lan | grep -q 'iifname "lan0".*redirect to :1445'
if nft list table inet z2k_rt | grep -q tailscale0; then fail 'RT captured Tailscale'; fi
rt_report fallback down 0 5
wait_for absent dns_has rutracker.org 10.171.171.171
api status | jsonfilter -e '@.rutracker.mode' | grep -qx fallback
[ ! -s "$z/lists/rt-bridge.txt" ]
/etc/init.d/z2k-rt reload
rt_report hold direct 0 5
absent test -e /tmp/hosts/z2k-rt
nft list chain inet z2k_rt lan | grep -q 'redirect to :1445'
rt_report bridge direct 0 5
wait_for dns_has static.rutracker.cc 10.171.171.171
api status | jsonfilter -e '@.rutracker.mode' | grep -qx direct
cmp "$z/lists/rt-domains.txt" "$z/lists/rt-bridge.txt"
dns_has kept.test 192.0.2.20
[ "$engine" = "$(pidof nfqws2)" ]
kill -CONT "$rt_child"
/etc/init.d/z2k-rt stop
wait_for absent test -s "$z/lists/rt-bridge.txt"
wait_for absent dns_has rutracker.org 10.171.171.171
queued
/etc/init.d/z2k-rt start
wait_for test -s /var/run/z2k-rt.child
[ ! -s "$z/lists/rt-bridge.txt" ]
sh "$z/z2k-ytimg-refresh.sh" apply - 192.0.2.22
wait_for dns_has i.ytimg.com 192.0.2.22
sh "$z/z2k-ytimg-refresh.sh" restore 192.0.2.22 -
wait_for absent dns_has i.ytimg.com 192.0.2.22
dns_has kept.test 192.0.2.20
step "service boot with empty runtime directories"
sh "$z/z2k-ytimg-refresh.sh" apply - 192.0.2.22
wait_for dns_has i.ytimg.com 192.0.2.22
for svc in z2k-scheduler z2k-telegram z2k-panel z2k; do /etc/init.d/"$svc" stop; done
wait_for absent queued
wait_for absent protected /
# procd can remove a service while its child is still closing the sockets.
wait_for absent pidof tg-mtproxy-client
wait_for absent pidof z2k-rt-proxy
wait_for absent nft list table inet z2k_tg
wait_for absent nft list table inet z2k_rt
rm -rf /tmp/z2k-media /tmp/z2k-meta-observe /tmp/z2k-meta-dns-observe
rm -f /tmp/z2k-gv-ips.txt /tmp/hosts/z2k
for svc in z2k z2k-panel z2k-rt z2k-telegram z2k-scheduler; do
    boot_service "$svc"
done
wait_for queued
wait_for protected /
wait_for status_is active
step "Telegram and RuTracker after boot through /etc/rc.d"
wait_for tunnel true
wait_for tg_rule lan0
wait_for /etc/init.d/z2k-rt running tunnel
wait_for test -s /var/run/z2k-rt.child
wait_for dns_has i.ytimg.com 192.0.2.22
[ -f /tmp/z2k-media/receipt ]
[ ! -e /tmp/z2k-gv-ips.txt ]
sh "$z/z2k-ytimg-refresh.sh" restore 192.0.2.22 -
step "WARP transport order through the panel"
api warp/transport -d 'value=h2&client=owtest&seq=11' | grep -q '"ok":true'
api warp/transport -d 'value=wg&client=owtest&seq=9' | grep -q '"superseded":true'
api warp/status | grep -q '"transport_mode":"h2"'
grep -qx 'Z2K_WARP_TRANSPORT=h2' "$z/config"
api warp/transport -d 'value=auto&client=owtest&seq=12' | grep -q '"ok":true'
step "WARP local routing"
echo '4102444800 02:00:00:00:00:01 192.168.77.8 Console *' > /tmp/dhcp.leases
ip neigh replace 192.168.77.8 lladdr 02:00:00:00:00:01 nud permanent dev lan0
api warp/neighbors | grep -q Console
sh /fixture/warp.sh
step "settings and signed update via panel"
job toggle/auto-update value=0
job tunnel/disable
wait_for tunnel false
wait_for absent nft list table inet z2k_tg
echo example.test >> "$z/lists/whitelist.txt"
echo local-id > "$z/.z2k-relay-id"
cp "$z/webpanel/password" /tmp/initial-pass
echo 2 >/tmp/version
sh "$z/z2k-auto-update.sh" apply | grep -q 'отключено' || fail 'auto update did not skip'
[ "$(cat "$z/.z2k-openwrt")" = 1 ]
api update/check -d '' > /tmp/check.json
[ "$(jsonfilter -i /tmp/check.json -e '@.available')" = p-900.2 ] || { head -c 205 /tmp/check.json; fail 'update/check'; }
step "apply"
job update/apply
wait_for status_is active
[ "$(panel_code 'second-panel-pass')" = 200 ]
[ "$(panel_code "$old_pass")" = 401 ]
preserved() {
    check_luci
    [ "$(cat "$z/.z2k-installed-tag")" = p-900.2 ] || fail tag
    [ "$(cat "$z/.z2k-openwrt")" = 2 ] || fail seq
    cmp -s /tmp/initial-pass "$z/webpanel/password" || fail password
    grep -q '^Z2K_AUTO_UPDATE_ENABLED=0$' "$z/config" || fail auto
    grep -q '^TG_PROXY_USER_DISABLED=1$' "$z/config" || fail telegram
    grep -qx 'Z2K_CATEGORY_DISCORD_VOICE=0' "$z/config" || fail category
    grep -qx 'Z2K_DYNAMIC_TTL=0' "$z/config" || fail ttl
    grep -qx 'Z2K_YOUTUBE_VIDEO_ENABLED=1' "$z/config" || fail 'update reset video switch'
    grep -qx 'Z2K_YOUTUBE_VIDEO_METHOD=ws' "$z/config" || fail 'update reset manual WS selection'
    grep -q -- '--name=GooglevideoWS .*z2k_ws_window:.*key=gv_tcp:.*:strategy=1' "$z/config" || fail 'update lost WS profile'
    absent grep -q -- '--lua-desync=z2k_preflight:' "$z/config"
    grep -q '^example.test$' "$z/lists/whitelist.txt" || fail whitelist
    [ -f "$z/lists/rt-bridge.txt" ] && [ ! -s "$z/lists/rt-bridge.txt" ] || fail 'update reset RuTracker fallback'
    grep -q '^local-id$' "$z/.z2k-relay-id" || fail identity
    if ! tunnel false; then
        /etc/init.d/z2k-telegram status || :
        awk '$4=="0A" {print $2}' /proc/net/tcp /proc/net/tcp6
        for pid in $(pidof tg-mtproxy-client 2>/dev/null || :); do
            awk '/^(Name|State|Pid|PPid):/ {print}' "/proc/$pid/status"
        done
        fail 'tunnel running'
    fi
    queued || fail 'queue absent'
    /etc/init.d/z2k-scheduler running scheduler || fail scheduler
    [ -x "$z/bin/z2k-warpd" ] || fail 'optional WARP binary missing'
    grep -qx lab "$z/state/warp/edge-cache.json" || fail 'WARP cache missing'
}
preserved
expect_fail 'другому выпуску' z2k rollback
step "reject downgrade, signature, file digest and same-sequence mutation"
echo 1 >/tmp/version
expect_fail 'Запрещён откат' z2k update
echo 5 >/tmp/version
expect_fail 'Подпись обновления' z2k update
echo 4 >/tmp/version
expect_fail 'Ошибка SHA256' z2k update
echo 6 >/tmp/version
expect_fail 'без смены номера' z2k update
preserved
step "rollback after failed daemon validation"
echo 3 >/tmp/version
if z2k update >/tmp/rollback.log 2>&1; then fail 'rollback missing'; fi
wait_for status_is active
preserved
[ -z "$(find /opt -maxdepth 1 -name '.z2k-stage.*')" ]
step "stopped service and autostart stay off without LuCI"
z2k stop
z2k disable
wait_for absent queued
echo 2 >/tmp/version
menu_file=/usr/share/luci/menu.d/luci-app-z2k.json
controller=/usr/share/ucode/luci/controller/z2k.uc
mv /usr/share/ucode/luci/dispatcher.uc /tmp/dispatcher.uc
z2k install >/tmp/reinstall.log 2>&1 || { tail -8 /tmp/reinstall.log; exit 1; }
[ ! -L "$menu_file" ] && [ ! -L "$controller" ] || fail 'LuCI links without LuCI'
mv /tmp/dispatcher.uc /usr/share/ucode/luci/dispatcher.uc
absent /etc/init.d/z2k enabled
absent queued
wait_for status_is stopped
step "foreign LuCI menu is preserved"
echo '{}' > "$menu_file"
z2k install >/tmp/foreign-luci.log 2>&1 || { tail -8 /tmp/foreign-luci.log; exit 1; }
[ "$(cat "$menu_file")" = '{}' ] && [ ! -L "$controller" ] || fail 'foreign LuCI file replaced'
rm "$menu_file"
step "rollback with LuCI available again"
echo 3 >/tmp/version
if z2k update >/tmp/rollback-stopped.log 2>&1; then fail 'rollback of stopped service missing'; fi
absent /etc/init.d/z2k enabled
absent queued
wait_for status_is stopped
z2k enable
z2k start
wait_for queued
preserved
step "offline removal"
sh "$z/z2k-ytimg-refresh.sh" apply - 192.0.2.22
wait_for dns_has i.ytimg.com 192.0.2.22
mv /fixture /fixture.offline
if [ "$bin" = linux-x86_64 ]; then
    if api uninstall -d 'confirm=no' >/dev/null 2>&1; then fail 'unconfirmed removal'; fi
    job uninstall 'confirm=УДАЛИТЬ'
else
    Z2K_UNINSTALL_CONFIRMED=1 z2k uninstall
fi
wait_for absent queued
wait_for absent pgrep -f '^(/bin/sh |sh )?/opt/zapret2/'
check_luci_menu ''
wait_for absent dns_has i.ytimg.com 192.0.2.22
dns_has kept.test 192.0.2.20
[ ! -e /tmp/hosts/z2k ]
[ ! -e /tmp/hosts/z2k-rt ]
ipset list foreign_set >/dev/null
if ipset list -n | grep -q '^z2k_warp'; then fail 'leftover WARP sets'; fi
absent iptables -t mangle -S Z2K_WARP
[ ! -e /var/run/z2k-warp.resources ]
absent nft list table inet z2k_rt
absent nft list table inet z2k
absent nft list table inet z2k_tg
nft list chain inet fixture preserved >/dev/null
for f in "$z" /opt/etc/z2k-warp /usr/bin/z2k /etc/init.d/z2k* /etc/hotplug.d/iface/97-z2k /etc/rc.d/*z2k* \
    "$menu_file" "$controller"; do
    [ ! -e "$f" ] && [ ! -L "$f" ] || fail "leftover $f"
done
echo "PASS $platform"
