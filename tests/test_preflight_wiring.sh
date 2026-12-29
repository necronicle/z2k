#!/bin/sh
# Проверка выбора профиля, обновлений, загрузки Lua и настроек YouTube WS.
set -e
ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
LUA_FILE="$ROOT/files/lua/z2k-youtube-ws.lua"
has() { case "$2" in *"$1"*) return 0 ;; *) echo "[FAIL] missing $1" >&2; exit 1 ;; esac; }
absent() { case "$2" in *"$1"*) echo "[FAIL] unexpected $1" >&2; exit 1 ;; esac; }
. "$ROOT/lib/utils.sh" 2>/dev/null
. "$ROOT/lib/config_official.sh" 2>/dev/null

gen() { # $1 - тег, $2 - строка конфига, $3 - наличие lua, $4 - полная регенерация
    local root="$TMP/gen-$1"
    rm -rf "$root"
    mkdir -p "$root/extra_strats/TCP/YT" "$root/extra_strats/TCP/YT_GV" \
             "$root/extra_strats/TCP/RKN" "$root/extra_strats/UDP/YT" \
             "$root/lists" "$root/lua"
    echo "youtube.com"     > "$root/extra_strats/TCP/YT/List.txt"
    echo "googlevideo.com" > "$root/extra_strats/TCP/YT_GV/List.txt"
    echo "youtube.com"     > "$root/extra_strats/UDP/YT/List.txt"
    echo "rutracker.org"   > "$root/extra_strats/TCP/RKN/List.txt"
    echo "whitelisted.example.com" > "$root/lists/whitelist.txt"
    echo "--filter-tcp=443 --filter-l7=tls --lua-desync=circular:fails=3:time=60:key=rkn_tcp --lua-desync=fake:strategy=1" \
        > "$root/extra_strats/TCP/RKN/Strategy.txt"
    { echo "ENABLED=1"; [ -n "$2" ] && echo "$2"; } > "$root/config"
    case "$3" in
        1) cp "$LUA_FILE" "$root/lua/" ;;
        old) echo 'function z2k_preflight() end' > "$root/lua/z2k-preflight.lua" ;;
    esac
    if [ "${4:-0}" = 1 ]; then
        ( ZAPRET2_DIR="$root" create_official_config "$root/config" >/dev/null 2>&1 ) || return 1
        cat "$root/config"
    else
        ( ZAPRET2_DIR="$root" generate_nfqws2_opt_from_strategies 2>/dev/null )
    fi
    rm -rf "$root"
}

for mode in default ws-disorder ws-disorder2 ws-fake invalid; do
    setting="Z2K_YOUTUBE_WS_MODE=$mode"
    [ "$mode" != default ] || setting=""
    opt=$(gen "$mode" "$setting" 1)
    line=$(printf '%s\n' "$opt" | awk -f "$ROOT/tests/lib/nfqws2_flatten.awk" | awk 'NF {print;exit}')
    has '--name=GooglevideoWS --filter-tcp=443 --hostlist-domains=googlevideo.com' "$line"
    has '--payload=all --lua-desync=z2k_ws_retry --lua-desync=z2k_ws_window:wsize=1:scale=1 --payload=tls_client_hello' "$line"
    absent 'circular' "$line"
    absent 'z2k_restore_wscale' "$line"
    has '--name=TCPWindowRecovery --filter-tcp=443 --filter-l7=tls --lua-desync=z2k_restore_wscale' "$opt"
    printf '%s\n' "$opt" | grep 'key=gv_tcp' | grep -q -- '--lua-desync=z2k_restore_wscale .*--lua-desync=circular'
    absent 'strategy=' "$line"
    absent '--ipset=' "$line"
    absent 'googleplay' "$line"
    absent 'z2k-gv-ips' "$opt"
    [ "$(printf '%s\n' "$opt" | grep -c -- '--lua-desync=z2k_ws_window:')" = 1 ]
    case "$mode" in
        ws-disorder2) has '--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero' "$line" ;;
        ws-fake) has '--lua-desync=fake:blob=0x00000000:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5 --lua-desync=multidisorder:pos=1,midsld:ip_id=zero' "$line" ;;
        *) has '--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero' "$line" ;;
    esac
    if [ "$mode" != ws-fake ]; then absent '--lua-desync=fake' "$line"; fi
    echo "[PASS] $mode"
done
off=$(gen off Z2K_GV_SERVER_REPLY2=0 1)
absent 'GooglevideoWS' "$off"
absent 'z2k_restore_wscale' "$off"
has 'key=gv_tcp' "$off"
absent 'GooglevideoWS' "$(gen noyt Z2K_CATEGORY_YOUTUBE=0 1)"
absent 'GooglevideoWS' "$(gen nofile '' 0)"
absent 'GooglevideoWS' "$(gen old '' old)"
has 'GooglevideoWS' "$(gen merged Z2K_REFACTOR_PHASE3=1 1)"
regen=$(gen regen 'Z2K_GV_SERVER_REPLY2=1
Z2K_YOUTUBE_WS_MODE=ws-fake
NFQWS2_OPT="--ipset=/tmp/z2k-gv-ips.txt --lua-desync=z2k_preflight:pos=none"' 1 1)
has 'Z2K_YOUTUBE_WS_MODE=ws-fake' "$regen"
has '--lua-desync=fake:blob=0x00000000:' "$regen"
absent 'z2k_preflight' "$regen"
absent 'z2k-gv-ips' "$regen"
absent 'GooglevideoWS' "$(gen disabled Z2K_GV_SERVER_REPLY2=0 1 1)"
echo '[PASS] migration, category and fallback'
. "$ROOT/lib/release_map.sh"
has 'regen-config' "$(z2k_steps_for lib/config_official.sh)"
z2k_is_deliverable files/lua/z2k-youtube-ws.lua
[ "$(z2k_install_paths files/lua/z2k-youtube-ws.lua)" = /opt/zapret2/lua/z2k-youtube-ws.lua ]
has 'restart-service' "$(z2k_steps_for files/lua/z2k-youtube-ws.lua)"
for f in z2k.sh files/S99zapret2.new lib/openwrt/daemon.sh; do
    grep -q 'z2k-youtube-ws' "$ROOT/$f"
done
for f in files/S99zapret2.new lib/openwrt/daemon.sh; do
    grep -q -- '--ipcache-hostname=1' "$ROOT/$f"
done
for key in z2k_ws_window z2k_ws_retry; do
    grep -qw "$key" "$ROOT/files/z2k-config-validator.sh"
done
echo '[PASS] installer, startup and release'
