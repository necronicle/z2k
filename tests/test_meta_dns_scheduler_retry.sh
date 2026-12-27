#!/bin/sh
# Exercise actual scheduler ticks with a fixed clock and a local DNS helper.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/z2k-meta-scheduler.XXXXXX")
trap 'rm -rf "$FIXTURE"' EXIT
export FIXTURE
export REAL_DATE
REAL_DATE=$(command -v date)
DIR="$FIXTURE/zapret2"
mkdir -p "$DIR/state" "$DIR/lists/warp/games" "$FIXTURE/bin" "$FIXTURE/log"
touch "$DIR/lists/warp/games/test.txt"

cat > "$FIXTURE/bin/date" <<'SH'
#!/bin/sh
case "$1" in
    +%s) echo "$TICK_EPOCH" ;;
    +%H:%M) echo "$TICK_HOUR" ;;
    +%Y-%m-%d) echo 2026-12-10 ;;
    +%S) echo 35 ;;
    -r) [ -f "$2" ] || exit 1
        case "$2" in */.z2k-meta-dns-pending) echo "$PENDING_EPOCH" ;;
            *) echo 1700000000 ;;
        esac ;;
    *) exec "$REAL_DATE" "$@" ;;
esac
SH
cat > "$DIR/z2k-insta-ip-refresh.sh" <<'SH'
#!/bin/sh
printf '%s\n' "${1:-release}" >> "$FIXTURE/calls"
if [ "${1:-}" = retry ] && [ -f "$FIXTURE/resolve" ]; then
    rm "$FIXTURE/zapret2/.z2k-meta-dns-pending"
fi
SH
cat > "$DIR/z2k-update-lists.sh" <<'SH'
#!/bin/sh
echo nightly >> "$FIXTURE/calls"
SH
chmod +x "$FIXTURE/bin/date" "$DIR/z2k-insta-ip-refresh.sh" "$DIR/z2k-update-lists.sh"

sed -e "s|^export PATH=|export PATH=$FIXTURE/bin:|" \
    -e "s|^ZAPRET2_DIR=.*|ZAPRET2_DIR=\"$DIR\"|" \
    -e "s|^LOG=.*|LOG=\"$FIXTURE/log/scheduler\"|" \
    -e "s|^TMP_STATE=.*|TMP_STATE=\"$FIXTURE/tmpstate\"|" \
    -e "s|/tmp/z2k-log/z2k-meta-refresh.lock|$FIXTURE/meta.lock|g" \
    -e "s|/opt/etc/init.d/S99zapret2|$FIXTURE/S99-absent|g" \
    -e "s|/tmp/z2k-sni-refresh.ts|$FIXTURE/sni.ts|g" \
    -e "s|/tmp/z2k-scheduler.mtime|$FIXTURE/sched.mtime|g" \
    -e "s|/proc/\$\$/oom_score_adj|$FIXTURE/oom_score_adj|g" \
    -e 's|^ *sleep 30$|    wait; exit 0|' \
    "$ROOT/files/z2k-scheduler.sh" > "$DIR/z2k-scheduler.sh"

tick() {
    TICK_EPOCH="$1" TICK_HOUR="${2:-12:34}" PENDING_EPOCH="$pending_epoch" \
        Z2K_LOG_DIR="$FIXTURE/log" Z2K_SCHED_PIDFILE="$FIXTURE/pid" \
        "${Z2K_TEST_SH:-sh}" "$DIR/z2k-scheduler.sh"
}

expect_calls() {
    actual=$(cat "$FIXTURE/calls")
    if [ "$actual" != "$2" ]; then
        printf '[FAIL] %s\nExpected [%s], got [%s]\n' "$1" "$2" "$actual"
        exit 1
    fi
    printf '[PASS] %s\n' "$1"
}

: > "$FIXTURE/calls"
pending_epoch=1700000000
pending="$DIR/.z2k-meta-dns-pending"
tick 1700001800
expect_calls "no retry without pending names" ""
printf 'i.instagram.com\n' > "$pending"
tick 1700001799
expect_calls "partial refresh has a 30 minute grace period" ""
tick 1700001800
expect_calls "retry starts after the grace period" "retry"
tick 1700001800
tick 1700005399
expect_calls "retry survives daemon restart and backs off for one hour" "retry"
[ ! -e "$DIR/.z2k-scheduler-state" ] || { echo '[FAIL] retry timing persisted to flash'; exit 1; }
echo '[PASS] retry timing stays in RAM'
tick 1700005400
expect_calls "a remaining pending name retries after the backoff" 'retry
retry'

: > "$FIXTURE/calls"
printf '1700012600\n' > "$FIXTURE/tmpstate.pause"
tick 1700012599 04:00
expect_calls "maintenance skips new tasks without marking them complete" ""
tick 1700012600 04:00
tick 1700012601 04:00
expect_calls "nightly refresh wins and fires once even when retry is due" "nightly"
tick 1700014399
expect_calls "nightly refresh resets retry grace period" "nightly"

: > "$FIXTURE/calls"
printf 'r-123\n' > "$DIR/.z2k-installed-tag"
tick 1700014400
tick 1700014401
expect_calls "a new release starts one full refresh before retries" "release"
tick 1700016199
expect_calls "release refresh resets retry grace period" "release"

: > "$FIXTURE/calls"
printf 'Z2K_INSTA_IP_REFRESH="0"\n' > "$DIR/config"
tick 1700016200
printf 'Z2K_INSTA_DNS=0\n' > "$DIR/config"
tick 1700016200
expect_calls "both opt-out settings suppress a due retry" ""
rm "$DIR/config"

mkdir "$FIXTURE/meta.lock"
printf '%s\n' "$$" > "$FIXTURE/meta.lock/pid"
tick 1700016200
expect_calls "a live full refresh prevents retry dispatch" ""
printf '99999999\n' > "$FIXTURE/meta.lock/pid"
: > "$FIXTURE/resolve"
tick 1700016200
tick 1700016300
expect_calls "a stale lock does not block retry, and resolved names stop retries" "retry"
printf 'web.whatsapp.com\n' > "$pending"
pending_epoch=1700016300
tick 1700018100
expect_calls "new pending names start again with a 30 minute grace period" 'retry
retry'

: > "$FIXTURE/calls"
printf 'r-124\n' > "$DIR/.z2k-installed-tag"
printf '%s\n' "$$" > "$FIXTURE/meta.lock/pid"
tick 1700018200
expect_calls "a release refresh waits for an earlier refresh to finish" ""
rm -rf "$FIXTURE/meta.lock"
tick 1700018230
expect_calls "the deferred release refresh runs when the lock is free" "release"
