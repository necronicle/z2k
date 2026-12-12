#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export Z2K_STATE_DIR_OVERRIDE="$tmp" Z2K_AUTOCIRCULAR_FALLBACK_OVERRIDE="$tmp"
export Z2K_MEDIA_DIR="$tmp"
lua tests/test_media_flow.lua
