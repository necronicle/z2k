#!/bin/sh
# Изолированный контейнер без внешней сети. Подменяется только транспорт.
set -eu
out=
for arg in "$@"; do
    case "$arg" in
        -V|http://127.0.0.1:*|http://192.168.77.1:*|http://192.168.77.2:*) exec /usr/bin/curl-real "$@" ;;
        -o|-O) next=1 ;;
        -w) with_status=1 ;;
        -fsSL) if [ -f /tmp/fail-direct ]; then exit 28; fi ;;
        https://github.com/necronicle/zapret2-z2k/releases/download/*) file=/fixture/engine.tar.gz ;;
        https://raw.githubusercontent.com/necronicle/z2k/z2k-enhanced/UPDATES.json*) file="/fixture/release$(cat /tmp/version)/${arg##*/}" ;;
        https://raw.githubusercontent.com/necronicle/z2k/*)
            name=${arg#https://raw.githubusercontent.com/necronicle/z2k/}
            file="/fixture/release$(cat /tmp/version)/${name#*/}"
            if [ ! -f "$file" ]; then file="/fixture/${name#*/}"; fi ;;
        *) if [ "${next:-0}" = 1 ]; then out=$arg; next=0; fi ;;
    esac
done
[ -n "$out" ] && [ -f "${file:-}" ] || exit 1
cp "$file" "$out"
if [ "${with_status:-0}" = 1 ]; then
    printf '200 0.01'
    echo ok > /tmp/used-shared-fetch
fi
