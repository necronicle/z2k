#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'touch "$d/go"; wait; rm -rf "$d"' EXIT
export ZAPRET2_DIR="$d" Z2K_MEDIA_ROOT="$d/m" Z2K_TCP16_LOCK="$d/t"
export DETECT="$d/detect" Z2K_MEDIA_DETECT="$d/detect" TARGETS="$d/config" CAND="$d/config"
mkdir "$d/m" "$d/lib" "$d/bin"
cp webpanel/cgi/actions.sh "$d/lib/media-actions.sh"
echo ENABLED=1 > "$d/config"
echo p-9 > "$d/.z2k-installed-tag"
touch "$d/m/receipt"
printf '#!/bin/sh\nexit 0\n' > "$DETECT"
chmod +x "$DETECT"
if ! command -v flock >/dev/null; then
    cat > "$d/bin/flock" <<'PY'
#!/usr/bin/env python3
import fcntl, sys
try:
    fcntl.flock(int(sys.argv[-1]), fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(1)
PY
    chmod +x "$d/bin/flock"
fi
export PATH="$d/bin:$PATH"
# Use production startup and traps, replace the network work with a barrier.
grep -q '^pools_read >' files/z2k-media-test.sh
grep -q '^date +%s > "$FLAG.started"' files/z2k-tcp16-probe.sh
sed '/^pools_read >/,$d' files/z2k-media-test.sh > "$d/media"
sed '/^PATH=/d; /^date +%s > "$FLAG.started"/,$d' files/z2k-tcp16-probe.sh > "$d/tcp"
for job in tcp media; do
    cat >> "$d/$job" <<'END'
touch "$ZAPRET2_DIR/${0##*/}.active"
while [ ! -f "$ZAPRET2_DIR/go" ]; do sleep 1; done
END
done
await_file() {
    n=0
    until [ -f "$1" ]; do
        n=$((n+1))
        [ "$n" -lt 10 ] || { echo "timeout $1"; exit 1; }
        sleep 1
    done
}
sh "$d/media" manual & a=$!
await_file "$d/media.active"
sh "$d/tcp" & b=$!
await_file "$d/t/waiting-media"
[ ! -f "$d/tcp.active" ]
touch "$d/go"
wait "$a"; wait "$b"
[ -f "$d/tcp.active" ]
rm "$d/go" "$d/"*.active
sh "$d/tcp" & a=$!
await_file "$d/tcp.active"
sh "$d/media" manual & b=$!
await_file "$d/m/progress"
grep -q waiting-tcp16 "$d/m/progress"
sh "$d/media" stop
wait "$b"
[ ! -f "$d/media.active" ]
printf '#!/bin/sh\ncat "$ZAPRET2_DIR/hour"\n' > "$d/bin/date"
chmod +x "$d/bin/date"
echo 0410 > "$d/hour"
sh "$d/media" auto & b=$!
await_file "$d/m/progress"
echo 0600 > "$d/hour"
wait "$b"
[ ! -f "$d/media.active" ]
sh "$d/media" manual & b=$!
await_file "$d/m/progress"
[ ! -f "$d/media.active" ]
touch "$d/go"
wait "$a"; wait "$b"
[ -f "$d/media.active" ]
echo '[PASS] TCP16 and media wait both ways, cancellation and night deadline'
