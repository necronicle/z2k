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
cp "$ROOT/files/lua/z2k-preflight.lua" "$ROOT/files/lua/z2k-youtube-ws.lua" "$ZAPRET2_DIR/lua/"
# shellcheck disable=SC1091
. "$ROOT/lib/utils.sh" 2>/dev/null
# shellcheck disable=SC1091
sed "s@/opt/zapret2/config@$ZAPRET2_DIR/config@g" "$ROOT/lib/config_official.sh" > "$TMP/generator.sh"
. "$TMP/generator.sh"
for provider in 0 1; do
    printf 'ENABLED=1\nZ2K_YOUTUBE_VIDEO_ENABLED=1\nZ2K_YOUTUBE_VIDEO_METHOD=ws\nZ2K_REFACTOR_PHASE3=0\nZ2K_PROVIDER_CACHE=%s\n' "$provider" > "$ZAPRET2_DIR/config"
    create_official_config "$ZAPRET2_DIR/config" > "$TMP/generator.out" 2>&1
    [ ! -e "$Z2K_GVSUB_IPS" ]
    ! grep -Eq 'z2k-gv-ips|z2k_preflight|^Z2K_PROVIDER_CACHE=' "$ZAPRET2_DIR/config" || exit 1
    grep -F -- '--name=GooglevideoWS ' "$ZAPRET2_DIR/config" > "$TMP/profile.$provider" || {
        echo 'FAIL: missing GooglevideoWS' >&2
        exit 1
    }
    [ "$(wc -l < "$TMP/profile.$provider")" -eq 1 ]
    grep -q -- '--hostlist-domains=googlevideo.com .*--lua-desync=z2k_ws_window:wsize=1:scale=1' "$TMP/profile.$provider"
    grep -q -- 'z2k_ws_window:.*--lua-desync=circular:.*key=gv_tcp:.*:strategy=1' "$TMP/profile.$provider"
    ! grep -Eq -- '--ipset=|z2k_ws_retry|gvt1.com' "$TMP/profile.$provider" || exit 1
done
cmp "$TMP/profile.0" "$TMP/profile.1"
echo 'PASS: create_official_config uses WS and the regular Googlevideo pool together'

printf '0.0.0.0/32\n::/128\n' > "$TMP/want"
generate() {
    # Флаги явно включены: тест не должен зависеть от будущих умолчаний.
    printf 'ENABLED=1\nZ2K_YOUTUBE_VIDEO_ENABLED=1\nZ2K_YOUTUBE_VIDEO_METHOD=preflight\nZ2K_REFACTOR_PHASE3=0\n' > "$ZAPRET2_DIR/config"
    create_official_config "$ZAPRET2_DIR/config" > "$TMP/generator.out" 2>&1
}
has_profile() {
    grep -qF -- "--ipset=$Z2K_GVSUB_IPS " "$ZAPRET2_DIR/config" || {
        echo 'FAIL: enabled GV profile was not generated with the requested ipset path' >&2
        return 1
    }
}
generate
if grep -q '^Z2K_PROVIDER_CACHE=' "$ZAPRET2_DIR/config"; then
    echo 'FAIL: retired key created by default'; exit 1
fi
has_profile
cmp "$TMP/want" "$Z2K_GVSUB_IPS"
echo 'PASS: create_official_config prepares missing ipset before validate/S99'

: > "$Z2K_GVSUB_IPS"
generate
has_profile
cmp "$TMP/want" "$Z2K_GVSUB_IPS"

printf '74.125.110.70\n2a00:1450:4001::9\n' > "$Z2K_GVSUB_IPS"
printf '74.125.110.70\n2a00:1450:4001::9\n' >> "$TMP/want"
generate
has_profile
cmp "$TMP/want" "$Z2K_GVSUB_IPS"
ln "$Z2K_GVSUB_IPS" "$TMP/original"
generate
cmp "$TMP/want" "$Z2K_GVSUB_IPS"
test "$(ls -i "$Z2K_GVSUB_IPS" | awk '{print $1}')" = "$(ls -i "$TMP/original" | awk '{print $1}')"
echo 'PASS: regeneration preserves addresses and complete snapshot inode'

# Ошибка гарантирована даже под root: компонент пути является файлом.
Z2K_GVSUB_IPS="$TMP/original/ips"
generate
if grep -qF -- '--ipset=' "$ZAPRET2_DIR/config"; then
    echo 'FAIL: generation published inaccessible ipset' >&2
    exit 1
fi
grep -qF -- "--hostlist=$ZAPRET2_DIR/extra_strats/TCP/YT_GV/List.txt" "$ZAPRET2_DIR/config"
echo 'PASS: write failure survives errexit and keeps hostlist without broken IP profile'

Z2K_GVSUB_IPS="$TMP/volatile/ips"
# Explicit server-reply switch must also cover DNS IPs with the merged layout.
printf 'ENABLED=1\nZ2K_YOUTUBE_VIDEO_ENABLED=1\nZ2K_YOUTUBE_VIDEO_METHOD=preflight\nZ2K_REFACTOR_PHASE3=1\n' > "$ZAPRET2_DIR/config"
create_official_config "$ZAPRET2_DIR/config" > "$TMP/merged.out" 2>&1
has_profile
echo 'PASS: explicit server-reply switch covers DNS IPs in merged layout'

# Первая установка обновления, ручной выбор, следующие обновления и переустановка.
cfg="$ZAPRET2_DIR/config"
for mode in ws-disorder ws-disorder2 ws-fake preflight; do
    printf 'ENABLED=1\nZ2K_GV_SERVER_REPLY2=1\nZ2K_YOUTUBE_WS_MODE=%s\nZ2K_YOUTUBE_VIDEO_MODE=%s\n' "$mode" "$mode" > "$cfg"
    create_official_config "$cfg" > "$TMP/update.log" 2>&1
    grep -qx 'Z2K_YOUTUBE_VIDEO_METHOD=ws' "$cfg"
    grep -qx 'Z2K_YOUTUBE_VIDEO_ENABLED=0' "$cfg"
    grep -q 'key=gv_tcp' "$cfg"
    if grep -qE 'GooglevideoWS|^Z2K_YOUTUBE_WS_MODE=|z2k_preflight|--ipset=' "$cfg"; then exit 1; fi
    sed -e 's/^Z2K_YOUTUBE_VIDEO_ENABLED=.*/Z2K_YOUTUBE_VIDEO_ENABLED=1/' \
        -e 's/^Z2K_YOUTUBE_VIDEO_METHOD=.*/Z2K_YOUTUBE_VIDEO_METHOD=preflight/' "$cfg" > "$cfg.new"
    mv "$cfg.new" "$cfg"
    for pass in select update reinstall; do
        if [ "$pass" = reinstall ]; then
            mv "$cfg" "$TMP/saved"
            rm -rf "$ZAPRET2_DIR/state"
            cp "$TMP/saved" "$cfg"
        fi
        create_official_config "$cfg" > "$TMP/$pass.log" 2>&1
        grep -qx 'Z2K_YOUTUBE_VIDEO_ENABLED=1' "$cfg"
        grep -qx 'Z2K_YOUTUBE_VIDEO_METHOD=preflight' "$cfg"
        grep -q -- '--lua-desync=z2k_preflight:.*key=gv_tcp' "$cfg"
        has_profile
        if grep -q 'GooglevideoWS' "$cfg"; then exit 1; fi
    done
    echo "PASS: legacy $mode -> off with WS -> manual Preflight survives update and config restore"
done

# OpenWrt использует имена из кэша. В совмещённом профиле нельзя
# оставлять режим без пробы или применять её ко всему YouTube.
(
    export Z2K_PLATFORM=openwrt
    printf 'ENABLED=1\nZ2K_YOUTUBE_VIDEO_ENABLED=1\nZ2K_YOUTUBE_VIDEO_METHOD=preflight\nZ2K_REFACTOR_PHASE3=1\n' > "$cfg"
    create_official_config "$cfg" > "$TMP/openwrt.out" 2>&1
    grep -q -- '--lua-desync=z2k_preflight:.*:gvonly.*key=google_tls' "$cfg"
    if grep -qF -- '--ipset=' "$cfg"; then exit 1; fi
)
echo 'PASS: OpenWrt merged profile uses Preflight for video only'
