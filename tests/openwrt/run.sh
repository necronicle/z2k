#!/bin/sh
# Публичные загрузки — образ, зависимости и закреплённый архив движка.
# После сборки контейнер не имеет внешней сети или общих каталогов с хостом.
set -eu
cd "$(dirname "$0")/../.."
version=${1:?Укажите версию OpenWrt}
case "$version" in 24.10.8|25.12.7) ;; *) exit 2 ;; esac
case "${2:-$(docker info --format '{{.Architecture}}')}" in
    arm64|aarch64) arch=arm64; target=armsr-armv8; platform=linux/aarch64_generic ;;
    amd64|x86_64) arch=amd64; target=x86-64; platform=linux/amd64 ;;
    *) echo 'Нужен Docker на ARM64 или x86-64' >&2; exit 2 ;;
esac
work=$(mktemp -d)
cid=
cleanup() {
    if [ -n "$cid" ]; then docker rm -f "$cid" >/dev/null || :; fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
image="z2k-openwrt-lab:$version-$arch"
docker build --platform "$platform" --build-arg "ROOTFS=openwrt/rootfs:$target-$version" \
    -f tests/openwrt/Dockerfile -t "$image" lib/openwrt
python3 tests/openwrt/fixture.py "$work/fixture" "$arch"
cp tests/openwrt/start.sh tests/openwrt/transport.sh tests/openwrt/lifecycle.sh tests/openwrt/list-reload.sh tests/openwrt/warp.sh "$work/fixture"
cp tests/openwrt/telegram.sh "$work/fixture"
if [ -n "${OPENWRT_ENGINE_ARCHIVE:-}" ]; then
    cp "$OPENWRT_ENGINE_ARCHIVE" "$work/fixture/engine.tar.gz"
else
    url=$(sed -n 's/^    local url="\(https:\/\/github.com\/necronicle\/zapret2-z2k\/releases\/download\/[^"]*\)"$/\1/p' lib/openwrt/install.sh)
    curl -fsSL --proto '=https' --retry 3 --max-time 180 "$url" -o "$work/fixture/engine.tar.gz"
fi
cid=$(docker run -d --init --network none --cap-add NET_ADMIN --device /dev/net/tun --platform "$platform" "$image" -c 'while :; do sleep 3600; done')
docker cp "$work/fixture" "$cid:/fixture"
docker exec "$cid" sh /fixture/start.sh
docker exec "$cid" sh /fixture/lifecycle.sh "$version" "$arch"
