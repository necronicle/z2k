#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
box=$(mktemp -d)
trap 'rm -rf "$box"' EXIT
ZAPRET2_DIR=$box
STATE=$box/state
touch "$box/receipt" "$box/z2k-media-test.sh" "$box/config" "$STATE"
chmod +x "$box/z2k-media-test.sh"
sed -n '/^last_fired_in() {/,/^}/p; /^mark_fired_in() {/,/^}/p; /^au_hour() {/,/^}/p; /^last_fired_for_key()/p; /^mark_fired()/p; /^media_nightly() {/,/^}/p' files/z2k-scheduler.sh |
    sed "s|/tmp/z2k-media/|$box/|g" > "$box/library"
. "$box/library"
calls=0
run_task() {
    [ "$*" = "media sh $box/z2k-media-test.sh auto" ] || exit 1
    calls=$((calls+1))
}
tick() { hhmm=$1; media_nightly; [ "$calls" -eq "$2" ]; }
today=2026-12-12
media_minute=42
echo p-1 > "$box/.z2k-installed-tag"
tick 14:00 0
tick 14:03 0
tick 04:41 0
echo 1 > "$box/.update.lock"
tick 04:42 0
rm "$box/.update.lock"
tick 04:43 1
echo p-2 > "$box/.z2k-installed-tag"
unset media_minute
tick 04:59 1
tick 18:30 1
today=2026-12-13
tick 04:59 2
today=2026-12-14
media_minute=59
echo Z2K_AU_HOUR=04 > "$box/config"
tick 04:59 2
tick 05:52 3
today=2026-12-15
echo Z2K_AU_HOUR=05 > "$box/config"
tick 04:49 4
tick 06:30 4
today=2026-12-16
echo 'Z2K_MEDIA_NIGHTLY=0' > "$box/config"
tick 04:59 4
echo 'Z2K_MEDIA_NIGHTLY="1"' >> "$box/config"
tick 04:59 5
echo '[PASS] night only, no duplicate after restart/update, updater lock and custom hour'
