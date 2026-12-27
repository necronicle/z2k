#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
command -v node >/dev/null 2>&1 || { echo '[SKIP] node is required for WARP panel tests'; exit 0; }
node tests/test_warp_panel_order.cjs
