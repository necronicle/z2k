#!/bin/sh
# DNS observer on real NFQUEUE, iptables and ipset. As in run.sh, only the
# disposable router receives NET_ADMIN. No host files or external network.
set -eu
cd "$(dirname "$0")/../.."
version=${1:-24.10.8}
case "$version" in 24.10.8|25.12.7) ;; *) exit 2 ;; esac
case "${2:-$(docker info --format '{{.Architecture}}')}" in
    arm64|aarch64) arch=arm64; target=armsr-armv8; platform=linux/aarch64_generic ;;
    amd64|x86_64) arch=amd64; target=x86-64; platform=linux/amd64 ;;
    *) exit 2 ;;
esac
image="z2k-openwrt-lab:$version-$arch"
docker build --platform "$platform" --build-arg "ROOTFS=openwrt/rootfs:$target-$version" \
    -f tests/openwrt/Dockerfile -t "$image" lib/openwrt
tmp=$(mktemp -d)
cid=
trap 'if [ -n "$cid" ]; then docker rm -f "$cid" >/dev/null || :; fi; rm -rf "$tmp"' EXIT
if [ -n "${Z2K_DOMAIN_TEST_BINARY:-}" ]; then
    cp "$Z2K_DOMAIN_TEST_BINARY" "$tmp/domain.test"
else
    (cd z2k-warpd && CGO_ENABLED=0 GOOS=linux GOARCH="$arch" "${GO:-go}" test -c \
        -tags openwrtlab -o "$tmp/domain.test" ./internal/domainroute)
fi
cid=$(docker run -d --init --network none --cap-add NET_ADMIN --platform "$platform" \
    "$image" -c 'while :; do sleep 3600; done')
docker cp "$tmp/domain.test" "$cid:/tmp/domain.test"
docker exec -e Z2K_OPENWRT_DNS_LAB=1 "$cid" /tmp/domain.test -test.run '^TestOpenWrtDNSQueue$' -test.v -test.timeout 35s
