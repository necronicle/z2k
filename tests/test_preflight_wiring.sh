#!/bin/sh
# Проверка выбора профиля, обновлений, загрузки Lua и настроек YouTube WS.
set -e
ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
# Валидатор читает списки по путям из конфига после возврата из gen.
trap 'rm -rf "$TMP"' EXIT
LUA_FILE="$ROOT/files/lua/z2k-youtube-ws.lua"
has() { case "$2" in *"$1"*) return 0 ;; *) echo "[FAIL] missing $1" >&2; exit 1 ;; esac; }
absent() { case "$2" in *"$1"*) echo "[FAIL] unexpected $1" >&2; exit 1 ;; esac; }
. "$ROOT/lib/utils.sh" 2>/dev/null
. "$ROOT/lib/config_official.sh" 2>/dev/null

gen() { # $1 - тег, $2 - строка конфига, $3 - наличие lua, $4 - полная регенерация
    local root="$TMP/gen-$1" Z2K_GVSUB_IPS="$TMP/ips-$1"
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
        1) cp "$LUA_FILE" "$root/lua/"
           echo 'function z2k_preflight() end' > "$root/lua/z2k-preflight.lua" ;;
        old) echo 'function z2k_preflight() end' > "$root/lua/z2k-preflight.lua" ;;
    esac
    if [ "${4:-0}" = 1 ]; then
        ( ZAPRET2_DIR="$root" create_official_config "$root/config" >/dev/null 2>&1 ) || return 1
        cat "$root/config"
    else
        ( ZAPRET2_DIR="$root" generate_nfqws2_opt_from_strategies 2>/dev/null )
    fi
}

# A new install and old config formats must leave the ordinary strategy in place.
for mode in fresh ws-disorder ws-disorder2 ws-fake preflight ws; do
    setting="Z2K_GV_SERVER_REPLY2=1
Z2K_YOUTUBE_WS_MODE=$mode
Z2K_YOUTUBE_VIDEO_MODE=$mode"
    [ "$mode" != fresh ] || setting=""
    opt=$(gen "old-$mode" "$setting" 1 1)
    has 'Z2K_YOUTUBE_VIDEO_ENABLED=0' "$opt"
    has 'Z2K_YOUTUBE_VIDEO_METHOD=ws' "$opt"
    absent 'Z2K_YOUTUBE_WS_MODE=' "$opt"
    absent 'Z2K_YOUTUBE_VIDEO_MODE=' "$opt"
    absent 'Z2K_GV_SERVER_REPLY2=' "$opt"
    absent 'GooglevideoWS' "$opt"
    absent 'z2k_restore_wscale' "$opt"
    absent 'z2k_preflight' "$opt"
    has 'key=gv_tcp' "$opt"
    echo "[PASS] $mode -> ordinary Googlevideo strategy, WS ready"
done
for mode in ws invalid; do
    setting="Z2K_YOUTUBE_VIDEO_ENABLED=1
Z2K_YOUTUBE_VIDEO_METHOD=$mode"
    opt=$(gen "$mode" "$setting" 1)
    line=$(printf '%s\n' "$opt" | awk -f "$ROOT/tests/lib/nfqws2_flatten.awk" | awk 'NF {print;exit}')
    has '--name=GooglevideoWS --filter-tcp=443 --hostlist-domains=googlevideo.com' "$line"
    has '--payload=all --in-range=-s1 --lua-desync=z2k_ws_compensate --in-range=x --lua-desync=z2k_ws_window:wsize=1:scale=1 ' "$line"
    absent 'z2k_ws_retry' "$line"
    absent 'z2k_restore_wscale' "$line"
    absent '--filter-l7=' "$line"
    has '--name=TCPWindowRecovery --filter-tcp=443 --filter-l7=tls --lua-desync=z2k_restore_wscale' "$opt"
    printf '%s\n' "$opt" | grep 'key=gv_tcp' | grep -q -- '--lua-desync=z2k_restore_wscale .*--lua-desync=circular'
    # При известном имени нужен SYN, при первом ClientHello обычная
    # стратегия должна выполниться сразу, без второго TLS-обработчика.
    printf '%s\n' "$line" | grep -q -- 'z2k_ws_window:.*--in-range=-s.*--lua-desync=circular:.*key=gv_tcp:.*--payload=tls_client_hello.*:strategy=1'
    absent '--ipset=' "$line"
    absent 'googleplay' "$line"
    absent 'z2k-gv-ips' "$opt"
    absent 'z2k_preflight' "$opt"
    [ "$(printf '%s\n' "$opt" | grep -c -- '--lua-desync=z2k_ws_window:')" = 1 ]
    echo "[PASS] $mode"
done
off=$(gen off Z2K_YOUTUBE_VIDEO_ENABLED=0 1)
absent 'GooglevideoWS' "$off"
absent 'z2k_restore_wscale' "$off"
has 'key=gv_tcp' "$off"
absent 'z2k_preflight' "$off"
noyt=$(gen noyt 'Z2K_CATEGORY_YOUTUBE=0
Z2K_YOUTUBE_VIDEO_ENABLED=1
Z2K_YOUTUBE_VIDEO_METHOD=preflight' 1)
absent 'GooglevideoWS' "$noyt"
absent 'z2k_preflight' "$noyt"
absent 'GooglevideoWS' "$(gen noytws 'Z2K_CATEGORY_YOUTUBE=0
Z2K_YOUTUBE_VIDEO_ENABLED=1
Z2K_YOUTUBE_VIDEO_METHOD=ws' 1)"
absent 'GooglevideoWS' "$(gen nofile Z2K_YOUTUBE_VIDEO_ENABLED=1 0)"
absent 'GooglevideoWS' "$(gen old Z2K_YOUTUBE_VIDEO_ENABLED=1 old)"
has 'GooglevideoWS' "$(gen merged 'Z2K_REFACTOR_PHASE3=1
Z2K_YOUTUBE_VIDEO_ENABLED=1
Z2K_YOUTUBE_VIDEO_METHOD=ws' 1)"
regen=$(gen regen 'Z2K_YOUTUBE_VIDEO_ENABLED=1
Z2K_YOUTUBE_VIDEO_METHOD=ws
NFQWS2_OPT="--ipset=/tmp/z2k-gv-ips.txt --lua-desync=z2k_preflight:pos=none"' 1 1)
has 'Z2K_YOUTUBE_VIDEO_METHOD=ws' "$regen"
has '--lua-desync=z2k_ws_window:' "$regen"
absent 'z2k_preflight' "$regen"
absent 'z2k-gv-ips' "$regen"
absent 'GooglevideoWS' "$(gen disabled Z2K_YOUTUBE_VIDEO_ENABLED=0 1 1)"
echo '[PASS] migration, category and fallback'

# При обновлении с включённым автохостлистом валидатор p-89.32 принимал
# восстановление окна перед фильтром за пропущенный разделитель профилей.
both=$(gen auto 'Z2K_AUTOHOSTLIST=1
Z2K_YOUTUBE_VIDEO_METHOD=ws
Z2K_YOUTUBE_VIDEO_ENABLED=1' 1 1)
has '--name=GooglevideoWS ' "$both"
detector=$(printf '%s\n' "$both" | grep -- '--hostlist-auto=')
has '--lua-desync=z2k_restore_wscale' "$detector"
base="$TMP/gen-auto"
mkdir -p "$base/nfq2" "$base/files"
ln -s "$ROOT/files/fake" "$base/files/fake"
# Проверяем штатный валидатор без зависимости от архитектуры бинарника.
printf '#!/bin/sh\nexit 0\n' > "$base/nfq2/nfqws2"
chmod +x "$base/nfq2/nfqws2"
rc=0
report=$(ZAPRET_BASE="$base" INIT_SCRIPT="$ROOT/files/S99zapret2.new" \
    sh "$ROOT/files/z2k-config-validator.sh" "$base/config" 2>&1) || rc=$?
if [ "$rc" -gt 1 ]; then
    printf '%s\n' "$report" >&2
    exit 1
fi
echo '[PASS] validator accepts YouTube WS with autohostlist'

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
for key in z2k_ws_window z2k_ws_compensate z2k_restore_wscale; do
    grep -qw "$key" "$ROOT/files/z2k-config-validator.sh"
done
echo '[PASS] installer, startup and release'

"${LUA:-lua}" "$ROOT/tests/test_youtube_ws.lua"
