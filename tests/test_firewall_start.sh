#!/bin/sh
set -e
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^is_nfqws2_running()/,/^}/p' files/000-zapret2.sh | sed "s|/var/run/|$tmp/|g" > "$tmp/pid.sh"
. "$tmp/pid.sh"
pidof() { return 1; }
readlink() { [ "$1" = "/proc/$$/exe" ] && echo "$target"; }
target=/opt/nfqws2
for id in 0 -1 abc ''; do
    echo "$id" > "$tmp/nfqws2.pid"
    if is_nfqws2_running; then exit 1; fi
done
echo "$$" > "$tmp/nfqws2.pid"
is_nfqws2_running
for target in /bin/sh /opt/not-nfqws2 ''; do
    if is_nfqws2_running; then exit 1; fi
done
echo 'PASS: PID fallback'

for fn in start start_fw _fw_nfqws_post4 _fw_nfqws_pre6; do
    sed -n "/^$fn()/,/^}/p" files/S99zapret2.new >> "$tmp/fw.sh"
done
. "$tmp/fw.sh"
for fn in _z2k_disarm_stock_lighttpd load_modules linux_fwtype z2k_connmark_init \
    z2k_conntrack_tune_start z2k_sweep_stale_wan_nfqueue ipt_print_op ipt_mark_filter \
    z2k_seed_local_exclusions z2k_seed_user_exclusions z2k_ensure_user_exclude_file \
    z2k_policy_connmark_start z2k_udp_masquerade_fix_start z2k_rst_filter_purge z2k_ws_fw_start z2k_gvsub_fw_start z2k_retire_video_dns; do
    eval "$fn() { :; }"
done
logger() { echo "$*" >> "$tmp/log"; }
z2k_ws_load_modules() { : > "$tmp/ws-prepared"; }
z2k_fw_snapshot() { [ "$1" = save ] || return 2; touch "$tmp/saved"; }
ipt_add_del() { [ "$failure" != v4 ] || return 4; }
ipt6_add_del() { [ "$failure" != v6 ] || return 4; }
z2k_inbound_forward() { [ "$failure" != forward ] || return 4; }
zapret_apply_firewall() {
    [ -f "$tmp/ws-prepared" ] || { echo 'WS modules not prepared before firewall'; exit 1; }
    rm -f "$tmp/ws-prepared"
    _fw_nfqws_post4 1 '-p tcp' 200 wan
    _fw_nfqws_pre6 1 '-p tcp' 200 wan
    [ "$failure" != apply ] || return 1
    return 0
}
ensure_autohostlist_files() { echo 'unexpected continuation'; exit 1; }
stop_all_nfqws() { exit 1; }
start_daemons() { exit 1; }
ENABLED=1 INIT_APPLY_FW=1 ZAPRET2_DIR=$tmp FWTYPE=iptables
for failure in apply v4 v6 forward; do
    if start > "$tmp/out" 2>&1; then exit 1; fi
    grep -q 'NOT started' "$tmp/out"
    if Z2K_NDM_REPAIR=1 start_fw > "$tmp/out" 2>&1; then exit 1; fi
    [ ! -e "$tmp/saved" ]
done
[ "$(wc -l < "$tmp/log" | tr -d ' ')" = 8 ]
failure=none
start_fw
[ -e "$tmp/saved" ]
echo 'PASS: initial start, NDM repair and retry'
