#!/bin/sh
. /opt/zapret2/lib/openwrt/env.sh
. "$ZAPRET2_DIR/config" || exit 1
case "${Z2K_WARP_TRANSPORT:-}" in wg|h2) export Z2K_WARP_TRANSPORT ;; *) unset Z2K_WARP_TRANSPORT ;; esac
[ -z "${Z2K_WARP_VPS_PROXY:-}" ] || export Z2K_WARP_VPS_PROXY
export SSL_CERT_FILE="$ZAPRET2_DIR/etc/z2k-roots.pem" SSL_CERT_DIR=/etc/ssl/certs
exec "$WARP_BIN" run --device "$WARP_DEVICE"
