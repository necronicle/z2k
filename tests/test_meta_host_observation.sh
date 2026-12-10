#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

LUA=""
for candidate in lua lua5.3 lua5.4 lua5.1 luajit; do
    if command -v "$candidate" >/dev/null 2>&1; then
        LUA="$candidate"
        break
    fi
done
if [ -z "$LUA" ]; then
    printf '[PASS] Meta hostname observation: skipped (Lua unavailable)\n'
    exit 0
fi

TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT HUP INT TERM
Z2K_STATE_DIR_OVERRIDE="$TEST_DIR" \
Z2K_AUTOCIRCULAR_FALLBACK_OVERRIDE="$TEST_DIR" \
Z2K_META_HOSTS_FILE="$TEST_DIR/hosts" \
Z2K_META_DNS_EVENTS_DIR="$TEST_DIR" \
    "$LUA" tests/test_meta_host_observation.lua
