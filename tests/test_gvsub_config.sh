#!/bin/sh
# Реальный генератор, чистый /tmp-эквивалент, до любого S99/validate.
# Не требует nfqws2 для Linux на машине разработчика.
# Необязательный аргумент — дерево кандидата для репетиции релиза.
set -e
ROOT=${1:-$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT INT TERM
ZAPRET2_DIR="$TMP/router"
Z2K_GVSUB_IPS="$TMP/volatile/ips"
export ZAPRET2_DIR Z2K_GVSUB_IPS
mkdir -p "$ZAPRET2_DIR/extra_strats/TCP/YT" \
    "$ZAPRET2_DIR/extra_strats/TCP/YT_GV" "$ZAPRET2_DIR/extra_strats/UDP/YT" "$ZAPRET2_DIR/lua" \
    "$ZAPRET2_DIR/lists" "$TMP/volatile"
printf 'youtube.com\n' > "$ZAPRET2_DIR/extra_strats/TCP/YT/List.txt"
printf 'youtube.com\ngooglevideo.com\n' > "$ZAPRET2_DIR/extra_strats/UDP/YT/List.txt"
printf 'googlevideo.com\n' > "$ZAPRET2_DIR/extra_strats/TCP/YT_GV/List.txt"
cp "$ROOT/files/lua/z2k-youtube-ws.lua" "$ZAPRET2_DIR/lua/"
# shellcheck disable=SC1091
. "$ROOT/lib/utils.sh" 2>/dev/null
# shellcheck disable=SC1091
sed "s@/opt/zapret2/config@$ZAPRET2_DIR/config@g" "$ROOT/lib/config_official.sh" > "$TMP/generator.sh"
. "$TMP/generator.sh"
for provider in 0 1; do
    printf 'ENABLED=1\nZ2K_GV_SERVER_REPLY2=1\nZ2K_REFACTOR_PHASE3=0\nZ2K_PROVIDER_CACHE=%s\n' "$provider" > "$ZAPRET2_DIR/config"
    create_official_config "$ZAPRET2_DIR/config" > "$TMP/generator.out" 2>&1
    [ ! -e "$Z2K_GVSUB_IPS" ]
    ! grep -Eq 'z2k-gv-ips|z2k_preflight|^Z2K_PROVIDER_CACHE=' "$ZAPRET2_DIR/config" || exit 1
    grep -F -- '--name=GooglevideoWS ' "$ZAPRET2_DIR/config" > "$TMP/profile.$provider" || {
        echo 'FAIL: missing GooglevideoWS' >&2
        exit 1
    }
    [ "$(wc -l < "$TMP/profile.$provider")" -eq 1 ]
    grep -q -- '--hostlist-domains=googlevideo.com .*--lua-desync=z2k_ws_window:wsize=1:scale=1' "$TMP/profile.$provider"
    ! grep -Eq -- '--ipset=|circular|gvt1.com' "$TMP/profile.$provider" || exit 1
done
cmp "$TMP/profile.0" "$TMP/profile.1"
echo 'PASS: create_official_config generates independent GooglevideoWS'
