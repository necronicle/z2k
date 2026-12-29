#!/bin/sh
# Exercise the shipped lifecycle, hook and poller with synthetic sysctls and firewall.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SOURCE_INIT="${Z2K_INIT:-$ROOT/files/S99zapret2.new}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/z2k-fastnat-lifecycle.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
export FIXTURE="$TMP" ZAPRET_CONFIG="$TMP/config" ZAPRET2_DIR="$TMP"
export Z2K_CONNTRACK_STATE="$TMP/conntrack" Z2K_FW_STATE="$TMP/fw"
export Z2K_NF_SYSCTL="$TMP/nf" Z2K_HWNAT_DIR="$TMP/hw"
export PIDDIR="$TMP/run" NFQWS2="$TMP/nfqws2"
export HOOK_LOG="$TMP/hook.log" SELFHEAL_LOG="$TMP/selfheal.log"
export LOCK_DIR="$TMP/repair.lock" LAST_RUN="$TMP/last" PENDING="$TMP/pending"
export RESTART_FW_LOCK="$LOCK_DIR" RESTART_FW_LAST="$LAST_RUN"
export HOOK_SETTLE=0 CONFIRM_SETTLE=0 MIN_INTERVAL=0
export Z2K_WAN_LIB="$ROOT/lib/wan.sh"
export NFQWS2_PIDFILES="$PIDDIR/no-watchdog-fixture.pid"
mkdir "$TMP/bin" "$PIDDIR" "$Z2K_FW_STATE" "$Z2K_NF_SYSCTL" "$TMP/hw"
: > "$NFQWS2"
NFQWS2=$(readlink -f "$NFQWS2")
printf 'ENABLED=1\nINIT_APPLY_FW=1\nNFQWS2_ENABLE=1\nDISABLE_IPV6=1\n' > "$ZAPRET_CONFIG"

for cmd in pidof iptables ip; do
    cat > "$TMP/bin/$cmd" <<'EOF'
#!/bin/sh
case "${0##*/}" in
    pidof)
        [ "$1" = nfqws2 ] && cat "$PIDDIR/nfqws2_1.pid" 2>/dev/null ;;
    iptables)
        if [ -f "$FIXTURE/rules" ]; then
            for chain in POSTROUTING INPUT FORWARD; do
                printf -- '-A %s -p tcp -j NFQUEUE --queue-num 200 --queue-bypass\n' "$chain"
            done
        fi ;;
    ip) echo 'default dev eth0' ;;
esac
EOF
    chmod +x "$TMP/bin/$cmd"
done
export PATH="$TMP/bin:/opt/sbin:/opt/bin:$PATH"

extract() {
    awk -v fn="$1" '
        $0 ~ "^" fn "\\(\\)([[:space:]]*[{(])?[[:space:]]*$" { inside=1 }
        inside { print }
        inside && /^[})]/ { exit }
    ' "$SOURCE_INIT"
}
{
    for fn in _z2k_conntrack_locked _z2k_conntrack_legacy_defaults _z2k_conntrack_legacy_active \
        _z2k_conntrack_save _z2k_conntrack_restore _z2k_conntrack_apply _z2k_conntrack_unapply \
        z2k_fastroute_retire_once z2k_conntrack_tune_start z2k_conntrack_tune_stop \
        _z2k_service_running _z2k_recovery_enabled _z2k_service_action \
        start_fw stop_fw restart_fw start stop restart; do
        extract "$fn"
    done
    cat <<'EOF'
. "$ZAPRET_CONFIG"
ZAPRET_BASE="$ZAPRET2_DIR"
for fn in _z2k_disarm_stock_lighttpd load_modules z2k_restore_busybox_links z2k_connmark_init \
    z2k_sweep_stale_wan_nfqueue z2k_ensure_user_exclude_file z2k_seed_local_exclusions \
    z2k_seed_user_exclusions z2k_policy_connmark_start z2k_udp_masquerade_fix_start \
    z2k_rst_filter_purge z2k_ws_load_modules z2k_ws_fw_start z2k_ws_fw_stop z2k_gvsub_fw_start z2k_gvsub_fw_stop z2k_udp_masquerade_fix_stop \
    z2k_policy_connmark_stop z2k_sweep_orphan_nfqueue ensure_autohostlist_files \
    sync_autohostlist_to_rkn ensure_traffic_debug_files traffic_debug_prepare \
    traffic_debug_rotate traffic_debug_enable_nfqws2_log _z2k_whitelist_keenetic \
    _z2k_whitelist_tiktok _z2k_cleanup_retired_role _z2k_migrate_quic_pool_key \
    _z2k_migrate_pool_renumber_v1 _z2k_migrate_pool_renumber_v2 _z2k_migrate_pool_renumber_v3 \
    _z2k_migrate_pool_renumber_v5 _z2k_migrate_custom_voice_blob_v1 \
    _z2k_restore_state_after_rerun_v1 _z2k_scheduler_sync z2k_retire_video_dns z2k_gvsub_start z2k_gvsub_stop \
    z2k_fracsleep_avail usleep logger; do
    eval "$fn() { :; }"
done
z2k_pid_running() { [ -f "$FIXTURE/engine.$1" ]; }
readlink() {
    case "$1" in
        /proc/*/exe) printf '%s\n' "$NFQWS2" ;;
        *) command readlink "$@" ;;
    esac
}
stop_all_nfqws() { rm -f "$PIDDIR/nfqws2_1.pid" "$FIXTURE"/engine.*; }
stop_daemons() { stop_all_nfqws; }
start_daemons() {
    printf '%s\n' 12345 > "$PIDDIR/nfqws2_1.pid"
    : > "$FIXTURE/engine.12345"
    [ "${FAIL_AT:-}" != daemon ]
}
traffic_debug_tcpdump_start() { : > "$FIXTURE/tcpdump"; }
traffic_debug_tcpdump_stop() { rm -f "$FIXTURE/tcpdump"; }
linux_fwtype() { FWTYPE=iptables; }
mktemp() {
    [ "${FAIL_AT:-}" != snapshot ] || return 1
    command mktemp "$@"
}
mv() {
    command mv "$@" || return 1
    if [ "${FAIL_AT:-}" = sysctl ] && [ "${3:-}" = "$Z2K_CONNTRACK_STATE" ]; then
        rm "$Z2K_NF_SYSCTL/nf_conntrack_checksum"
        mkdir "$Z2K_NF_SYSCTL/nf_conntrack_checksum"
    fi
}
sleep() {
    [ "${OBSERVE_LOCK_WAIT:-0}" != 1 ] || : > "$FIXTURE/waiting"
    command sleep "$@"
}
zapret_apply_firewall() {
    if [ "${HOLD_APPLY:-0}" = 1 ]; then
        : > "$FIXTURE/applying"
        read -r release < "$FIXTURE/release"
    fi
    : > "$FIXTURE/rules"
    [ "${FAIL_AT:-}" != queue ]
}
zapret_unapply_firewall() { rm -f "$FIXTURE/rules"; }
z2k_fw_snapshot() {
    [ "$1" = save ] || return 2
    : > "$Z2K_FW_STATE/key"
}
EOF
    sed -n '/^case "\$1" in/,$p' "$SOURCE_INIT"
} > "$TMP/init"
cat > "$TMP/S99zapret2" <<'EOF'
#!/bin/sh
if [ -n "${HOLD_REPAIR:-}" ] && { [ "$1" = start_fw ] || [ -n "${Z2K_WATCHDOG_PIDFILE:-}" ]; }; then
    : > "$FIXTURE/entry"
    read -r release < "$FIXTURE/release"
fi
exec sh "$FIXTURE/init" "$@"
EOF
chmod +x "$TMP/S99zapret2"
export INIT_SCRIPT="$TMP/S99zapret2"

run() { "$INIT_SCRIPT" "$@" > "$TMP/init.out" 2>&1; }
reset() {
    printf '0\n' > "$Z2K_NF_SYSCTL/nf_conntrack_tcp_be_liberal"
    printf '1\n' > "$Z2K_NF_SYSCTL/nf_conntrack_checksum"
    printf '%s\n' "$1" > "$Z2K_NF_SYSCTL/nf_conntrack_fastnat"
    printf '1\n' > "$Z2K_NF_SYSCTL/nf_conntrack_fastnat_xfrm"
    rm -f "$TMP"/engine.* "$TMP"/entry "$TMP"/tcpdump "$TMP"/rules "$PIDDIR/nfqws2_1.pid" \
        "$TMP"/applying "$TMP"/waiting "$TMP"/stopped \
        "$TMP"/release "$TMP"/pending "$TMP"/last "$Z2K_CONNTRACK_STATE" "$Z2K_FW_STATE/key"
}
present() { [ -e "$1" ] && printf 1 || printf 0; }
state() {
    for key in tcp_be_liberal checksum fastnat fastnat_xfrm; do
        cat "$Z2K_NF_SYSCTL/nf_conntrack_$key"
    done | tr '\n' ' '
    printf '%s %s %s %s\n' "$(present "$TMP/engine.12345")" "$(present "$TMP/rules")" \
        "$(present "$Z2K_CONNTRACK_STATE")" "$(present "$TMP/tcpdump")"
}
failures=0
check() {
    actual=$(state)
    if [ "$2" = "$actual" ]; then
        printf '[PASS] %s\n' "$1"
    else
        printf '[FAIL] %s (expected %s, got %s)\n' "$1" "$2" "$actual"
        failures=$((failures + 1))
    fi
}
wait_until() {
    i=0
    until "$@"; do
        [ "$i" -lt 10 ] || { printf 'Timed out waiting for %s\n' "$*" >&2; return 1; }
        sleep 1
        i=$((i + 1))
    done
}
repair_done() { [ ! -d "$LOCK_DIR" ]; }
stop_waited_or_finished() { [ -e "$TMP/waiting" ] || [ -e "$TMP/stopped" ]; }

expect_error() {
    expected="$1"; shift
    rc=0
    "$@" > "$TMP/operation.out" 2>&1 || rc=$?
    if [ "$expected" != "$rc" ]; then
        printf '[FAIL] %s (expected rc=%s, got %s)\n' "$*" "$expected" "$rc"
        cat "$TMP/operation.out"
        failures=$((failures + 1))
    fi
}

for stage in snapshot queue daemon; do
    for original in 0 1; do
        reset "$original"
        if (export FAIL_AT="$stage"; run start); then
            printf '[FAIL] start succeeded after %s failure\n' "$stage"
            failures=$((failures + 1))
        fi
        check "$stage failure with FastNAT=$original" "0 1 $original 1 0 0 0 0"
        run stop
        check "stop after $stage failure with FastNAT=$original" "0 1 $original 1 0 0 0 0"
    done
done

reset 1
(export FAIL_AT=sysctl; run start) && { printf '[FAIL] expected sysctl failure\n'; exit 1; }
rmdir "$Z2K_NF_SYSCTL/nf_conntrack_checksum"
printf '0\n' > "$Z2K_NF_SYSCTL/nf_conntrack_checksum"
check 'partial sysctl apply only leaves the snapshot needed for retry' '0 0 1 1 0 0 1 0'
run stop
check 'stop retries sysctl restoration from the original snapshot' '0 1 1 1 0 0 0 0'
run stop
check 'repeated stop after restoration preserves original values' '0 1 1 1 0 0 0 0'

reset 1
run start
check 'normal start' '1 0 0 0 1 1 1 1'
if ! (export FAIL_AT=queue; run start); then
    printf '[FAIL] duplicate start disturbed a running service\n'
    failures=$((failures + 1))
fi
check 'running instance survives duplicate start' '1 0 0 0 1 1 1 1'
cp "$Z2K_CONNTRACK_STATE" "$TMP/original"
expect_error 1 env Z2K_NDM_REPAIR=1 FAIL_AT=queue "$INIT_SCRIPT" start_fw
cmp -s "$Z2K_CONNTRACK_STATE" "$TMP/original"
check 'failed repair preserves the active service and its original snapshot' '1 0 0 0 1 1 1 1'

for caller in hook poller; do
    reset 1
    run start
    rm "$TMP/rules"
    mkfifo "$TMP/release"
    case "$caller" in
        hook) table=mangle type=iptables HOLD_REPAIR=1 sh "$ROOT/files/000-zapret2.sh" ;;
        poller) HOLD_REPAIR=1 NF_SYSCTL_DIR="$Z2K_NF_SYSCTL" sh "$ROOT/files/z2k-nfqueue-selfheal.sh" & poller_pid=$! ;;
    esac
    wait_until test -f "$TMP/entry"
    run stop
    check "stop before delayed $caller enters init" '0 1 1 1 0 0 0 0'
    printf '%s\n' release > "$TMP/release"
    wait_until repair_done
    if [ "$caller" = poller ]; then wait "$poller_pid"; fi
    check "delayed $caller cannot reapply after stop" '0 1 1 1 0 0 0 0'
done

reset 1
run start
rm "$TMP/rules"
mkfifo "$TMP/release"
table=mangle type=iptables HOLD_APPLY=1 sh "$ROOT/files/000-zapret2.sh"
wait_until test -f "$TMP/applying"
(export OBSERVE_LOCK_WAIT=1; run stop; : > "$TMP/stopped") & stop_pid=$!
wait_until stop_waited_or_finished
if [ -e "$TMP/stopped" ]; then
    printf '[FAIL] stop finished while repair still held the firewall\n'
    failures=$((failures + 1))
fi
printf '%s\n' release > "$TMP/release"
wait "$stop_pid"
wait_until repair_done
check 'stop waits for in-progress repair and commits last' '0 1 1 1 0 0 0 0'

reset 1
printf '%s\n' 4194300 > "$PIDDIR/nfqws2_1.pid"
mkfifo "$TMP/release"
HOLD_REPAIR=1 WD_LAST="$TMP/wd.last" NFQWS2_PIDFILES="$PIDDIR/nfqws2_1.pid" \
    sh "$ROOT/files/z2k-nfqueue-selfheal.sh" & poller_pid=$!
wait_until test -f "$TMP/entry"
run stop
printf '%s\n' release > "$TMP/release"
wait "$poller_pid"
check 'delayed watchdog restart is cancelled by stop removing the observed PID file' '0 1 1 1 0 0 0 0'

export Z2K_RESTART_IF_RUNNING=1 Z2K_LISTS_RESTART_PENDING="$TMP/lists-attempt"
expect_error 3 run restart
[ ! -d "$Z2K_LISTS_RESTART_PENDING" ]
check 'guarded restart preserves a manually stopped service' '0 1 1 1 0 0 0 0'
Z2K_RESTART_IF_RUNNING=0
mkdir "$TMP/.update-lists-restart-pending.old"
run stop
[ ! -e "$TMP/.update-lists-restart-pending.old" ]
expect_error 3 run restart
check 'direct stop cancels a previously observed retry even with ENABLED=1' '0 1 1 1 0 0 0 0'
mkdir "$TMP/.update-lists-restart-pending"
run restart
[ -d "$Z2K_LISTS_RESTART_PENDING" ]
check 'pending guarded restart starts an enabled stopped service' '1 0 0 0 1 1 1 1'
run stop
printf 'ENABLED=0\n' >> "$ZAPRET_CONFIG"
Z2K_LISTS_RESTART_PENDING="$TMP/disabled-attempt"
expect_error 3 run restart
[ ! -d "$Z2K_LISTS_RESTART_PENDING" ]
check 'pending guarded restart respects the saved disable flag' '0 1 1 1 0 0 0 0'

[ "$failures" = 0 ]
