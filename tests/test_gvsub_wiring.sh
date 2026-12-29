#!/bin/sh
# Миграция старой установки и проверка состояния через реальную диагностику.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
init=files/S99zapret2.new
sed -n '/^z2k_gvsub_signal()/,/^}/p; /^z2k_gvsub_stop()/,/^}/p; /^z2k_retire_video_dns()/,/^}/p' "$init" |
    sed "s|/var/run/|$tmp/|g;s|/tmp/z2k-|$tmp/z2k-|g;s|/proc/|$tmp/proc/|g" > "$tmp/cleanup"
. "$tmp/cleanup"
Z2K_GVSUB_BIN=/opt/sbin/z2k-detect
Z2K_GVSUB_PID=$tmp/z2k-gvsub.pid
Z2K_GVSUB_STATUS=$tmp/z2k-gvsub.json
Z2K_GVSUB_LOG=$tmp/z2k-log/gvsub.log
Z2K_GVSUB_IPS=$tmp/z2k-gv-ips.txt
kill() {
    [ "$1" != -0 ] || return 1
    echo "$2" >> "$tmp/killed"
}
z2k_gvsub_fw_stop() { echo removed >> "$tmp/log"; }
mkdir -p "$tmp/proc/42" "$tmp/z2k-log"
for sub in probe gvsub; do
    printf '/opt/sbin/z2k-detect\000%s\000-queue\000210\000' "$sub" > "$tmp/proc/42/cmdline"
    echo 42 > "$tmp/z2k-gvsub.pid"
    touch "$tmp/z2k-gvsub.json" "$tmp/z2k-gvsub.json.neutral" "$tmp/z2k-gv-ips.txt"
    z2k_retire_video_dns
    [ ! -e "$tmp/z2k-gvsub.pid" ] && [ ! -e "$tmp/z2k-gv-ips.txt" ] &&
        [ ! -e "$tmp/z2k-gvsub.json" ] && [ ! -e "$tmp/z2k-gvsub.json.neutral" ] || exit 1
    if [ "$sub" = probe ]; then test ! -f "$tmp/killed"; fi
done
[ "$(cat "$tmp/killed")" = 42 ]
[ "$(wc -l < "$tmp/log")" -eq 2 ]
echo 'PASS: old observer retired without touching other commands'
ZAPRET2_DIR=$tmp
mkdir -p "$tmp/lua"
cp files/lua/z2k-youtube-ws.lua "$tmp/lua"
sed -n '/^safe_read() {/,/^}/p; /^print_video_ws() {/,/^}/p' files/z2k-diag.sh |
    sed "s|/var/run/|$tmp/|g" > "$tmp/diag"
. "$tmp/diag"
touch "$tmp/z2k-ws.4"
for mode in ws-disorder ws-disorder2 ws-fake; do
    case "$mode" in
        ws-disorder) step=multidisorder:pos=1,midsld-1:ip_id=zero ;;
        ws-disorder2) step=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero ;;
        ws-fake) step=fake:blob=0x00000000 ;;
    esac
    printf 'Z2K_YOUTUBE_VIDEO_MODE=%s\nNFQWS2_OPT="\n--name=GooglevideoWS --filter-tcp=443 --lua-desync=z2k_ws_window:wsize=1:scale=1 --lua-desync=%s\n"\n' "$mode" "$step" > "$tmp/config"
    report=$(print_video_ws)
    echo "$report" | grep -q "WS включён · $mode ·"
    echo "$report" | grep -q 'IPv4 .*scale=1'
    echo "$report" | grep -q 'IPv6 .*исходный масштаб'
done
printf 'Z2K_GV_SERVER_REPLY2=0\n' > "$tmp/config"
print_video_ws | grep -q 'Видео YouTube выключено'
printf 'Z2K_CATEGORY_YOUTUBE=0\n' > "$tmp/config"
print_video_ws | grep -q 'YouTube выключен'
printf 'NFQWS2_OPT="--lua-desync=z2k_preflight:v6"\n' > "$tmp/config"
print_video_ws | grep -q 'Preflight включён'
echo 'Z2K_YOUTUBE_VIDEO_MODE=ws-fake' >> "$tmp/config"
print_video_ws | grep -q 'РАСХОЖДЕНИЕ'
echo 'NFQWS2_OPT="--name=GooglevideoWS --lua-desync=z2k_ws_window:wsize=1:scale=1 --lua-desync=fake:blob=0x00000000"' >> "$tmp/config"
print_video_ws | grep -q 'РАСХОЖДЕНИЕ'
: > "$tmp/config"
print_video_ws | grep -q 'РАСХОЖДЕНИЕ'
echo 'PASS: diagnostics show configured mode and per-family readiness'
