#!/bin/sh
# Вторая проба не может снести каталог первой до записи PID. До сети
# не доходим: детектор-заглушка отмечает каждый старт и возвращает отказ.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'touch "$tmp/continue"; wait; rm -rf "$tmp"' EXIT
export ZAPRET2_DIR=$tmp Z2K_TCP16_LOCK=$tmp/probe DETECT=$tmp/detect LOG=$tmp/log
mkdir -p "$tmp/lib/openwrt" "$tmp/lists" "$tmp/bin"
cp "$root/lib/utils.sh" "$tmp/lib/"
touch "$tmp/.z2k-openwrt"
echo sample > "$tmp/lists/tcp16_targets.txt"
echo sample > "$tmp/lists/sni_wl_candidates.txt"
echo 'export PATH="$ZAPRET2_DIR/bin:$PATH"' > "$tmp/lib/openwrt/env.sh"
cat > "$tmp/bin/mkdir" <<'SCRIPT'
#!/bin/sh
PATH=/usr/bin:/bin mkdir "$@" || exit 1
if [ "$1" = "$Z2K_TCP16_LOCK" ] && [ ! -f "$ZAPRET2_DIR/paused" ]; then
    touch "$ZAPRET2_DIR/paused"
    n=0
    until [ -f "$ZAPRET2_DIR/continue" ]; do
        n=$((n+1))
        [ "$n" -lt 15 ] || exit 1
        sleep 1
    done
fi
SCRIPT
cat > "$DETECT" <<'SCRIPT'
#!/bin/sh
[ "$2" != -h ] || exit 0
echo started >> "$ZAPRET2_DIR/starts"
exit 4
SCRIPT
chmod +x "$tmp/bin/mkdir" "$DETECT"
probe=$root/files/z2k-tcp16-probe.sh
sh "$probe" >"$tmp/first" 2>&1 &
first=$!
i=0
until [ -f "$tmp/paused" ]; do
    i=$((i+1)); [ "$i" -lt 8 ] || { cat "$tmp/first"; exit 1; }
    sleep 1
done
rc=0
sh "$probe" >"$tmp/second" 2>&1 || rc=$?
[ "$rc" = 2 ] && [ ! -f "$tmp/starts" ] || { cat "$tmp/second"; exit 1; }
touch "$tmp/continue"
rc=0
wait "$first" || rc=$?
[ "$rc" = 2 ]
[ "$(cat "$tmp/starts")" = started ]
[ ! -d "$Z2K_TCP16_LOCK" ]
echo '[PASS] TCP16 publishes PID before another probe can reclaim its directory'
