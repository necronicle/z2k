#!/bin/sh
# End-to-end CGI checks with a gated replacement for the mirror chain.

TESTS_DIR=$(cd "$(dirname "$0")" && pwd)
. "$TESTS_DIR/lib/common.sh"
API=${Z2K_TEST_MANIFEST_API:-"$TESTS_DIR/../webpanel/cgi/api.sh"}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/z2k-test-manifest.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
export ZAPRET2_DIR="$TMP/zapret2" AU_MANIFEST_FETCH_TIMEOUT=8
export AU_MANIFEST_CACHE_TTL=300 AU_MANIFEST_FAIL_TTL=300 Z2K_PLATFORM=
unset AU_MANIFEST_FAIL_STAMP AU_MANIFEST_SOURCE_FILE
mkdir -p "$ZAPRET2_DIR/lib"
cat > "$ZAPRET2_DIR/lib/utils.sh" <<'STUB'
z2k_fetch() {
    local i=0
    printf '%s\n' "$REQUEST_NAME" >> "$CASE/downloads"
    : > "$CASE/$REQUEST_NAME.fetching"
    if [ "$GATED" = 1 ]; then
        while [ ! -f "$CASE/$REQUEST_NAME.release" ] && [ "$i" -lt 12 ]; do
            sleep 1
            i=$((i + 1))
        done
    fi
    case "$REPLY" in
        fail) : > "$CASE/$REQUEST_NAME.finished"; return 1 ;;
        invalid) printf '<html>mirror error</html>\n' > "$2" ;;
        *) printf '{\n"current":"%s",\n"history":[\n{"v":"%s"}\n]\n}\n' "$REPLY" "$REPLY" > "$2" ;;
    esac
    : > "$CASE/$REQUEST_NAME.finished"
}
STUB

TESTS_PASSED=0
TESTS_FAILED=0
eq() {
    if [ "$2" = "$3" ]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        printf '[PASS] %s\n' "$1"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        printf '[FAIL] %s (expected %s, got %s)\n' "$1" "$2" "$3"
    fi
}

new_case() {
    export CASE="$TMP/$1" AU_MANIFEST_CACHE="$TMP/$1/manifest.json" AU_MANIFEST_CACHE_TTL=300
    mkdir -p "$CASE"
    : > "$CASE/downloads"
}

start_request() {
    env REQUEST_NAME="$1" REQUEST_METHOD="$2" PATH_INFO="$3" REPLY="$4" GATED="${5:-0}" \
        AU_MANIFEST_FETCH_TIMEOUT="${6:-$AU_MANIFEST_FETCH_TIMEOUT}" \
        CONTENT_LENGTH=0 HTTP_X_Z2K_PANEL=1 HTTP_HOST=192.168.1.1 \
        "$Z2K_TEST_SH" "$API" </dev/null > "$CASE/$1.out" &
    request_pid=$!
}

request() { start_request "$@"; wait "$request_pid"; }

wait_for() {
    local path="$CASE/$1" i=0
    while [ ! -f "$path" ] && [ "$i" -lt 5 ]; do
        sleep 1
        i=$((i + 1))
    done
    if [ ! -f "$path" ]; then
        printf '[FAIL] timed out waiting for %s\n' "$path"
        exit 1
    fi
}

body_has() {
    if grep -Fq "$3" "$CASE/$2.out"; then
        eq "$1" yes yes
    else
        eq "$1" "$3" "$(cat "$CASE/$2.out")"
    fi
}

count_downloads() { wc -l < "$CASE/downloads" | tr -d '[:space:]'; }

new_case cold
start_request leader GET /update/status p-cold 1; leader=$request_pid
wait_for leader.fetching
start_request peer1 GET /update/status p-cold; peer1=$request_pid
start_request peer2 GET /update/status p-cold; peer2=$request_pid
start_request peer3 GET /update/status p-cold; peer3=$request_pid
start_request peer4 GET /update/history p-cold; peer4=$request_pid
sleep 1
eq 'cold: one fetch while five CGI requests overlap' 1 "$(count_downloads)"
: > "$CASE/leader.release"
for pid in "$leader" "$peer1" "$peer2" "$peer3" "$peer4"; do wait "$pid"; done
eq 'cold: one fetch after all CGI replies' 1 "$(count_downloads)"
for name in leader peer1 peer2 peer3; do
    body_has "cold: $name reports downloaded version" "$name" '"available":"p-cold"'
done
body_has 'cold: history also gets downloaded version' peer4 '"v":"p-cold"'
request warm GET /update/status skipped
eq 'warm: TTL avoids downloading again' 1 "$(count_downloads)"
body_has 'warm: status uses cached version' warm '"available":"p-cold"'
request force POST /update/check p-forced
eq 'warm: force checks despite fresh cache' 2 "$(count_downloads)"
body_has 'warm: force returns refreshed version' force '"available":"p-forced"'

new_case stale
AU_MANIFEST_CACHE_TTL=0
printf '{"current":"p-stale","history":[]}\n' > "$AU_MANIFEST_CACHE"
request invalid GET /update/status invalid
body_has 'invalid download: reports cached version' invalid '"available":"p-stale"'
body_has 'invalid download: reports error' invalid '"fetch_failed":true'
eq 'invalid download: leaves stale manifest intact' '{"current":"p-stale","history":[]}' "$(cat "$AU_MANIFEST_CACHE")"
request negative GET /update/status skipped
eq 'stale: negative TTL avoids downloading again' 1 "$(count_downloads)"
body_has 'stale: negative cache still reports failure' negative '"fetch_failed":true'
request force POST /update/check p-recovered
eq 'stale: force checks despite negative TTL' 2 "$(count_downloads)"
body_has 'stale: successful force clears reported failure' force '"fetch_failed":false'

new_case late_failure
start_request old GET /update/status fail 1; old=$request_pid
wait_for old.fetching
start_request force POST /update/check p-after-failure; force=$request_pid
sleep 2
eq 'overlap: force waits for older in-flight download' old "$(cat "$CASE/downloads")"
: > "$CASE/old.release"
wait "$old"
wait "$force"
request status GET /update/status skipped
eq 'overlap: both attempts occur' 2 "$(count_downloads)"
body_has 'overlap: fresh success is available' status '"available":"p-after-failure"'
body_has 'overlap: older failure does not outlive forced success' status '"fetch_failed":false'

new_case error
start_request leader GET /update/status fail 1; leader=$request_pid
wait_for leader.fetching
start_request peer GET /update/status fail; peer=$request_pid
sleep 1
: > "$CASE/leader.release"
wait "$leader"
wait "$peer"
eq 'cold error: waiters honor negative TTL after locking' 1 "$(count_downloads)"
body_has 'cold error: reader sees no available version' peer '"available":""'
body_has 'cold error: reader sees the failed download' peer '"fetch_failed":true'

new_case waiting
AU_MANIFEST_CACHE_TTL=0
printf '{"current":"p-stale","history":[]}\n' > "$AU_MANIFEST_CACHE"
start_request owner POST /update/check p-updated 1; owner=$request_pid
wait_for owner.fetching
start_request waiter GET /update/status skipped 0 1; waiter=$request_pid
start_request force POST /update/check skipped 0 1; force=$request_pid
wait "$waiter"
wait "$force"
eq 'wait timeout: live owner remained the only downloader' 1 "$(count_downloads)"
body_has 'wait timeout: reader returns the last good copy' waiter '"available":"p-stale"'
body_has 'wait timeout: force reports a conflicting check' force 'Status: 409 Conflict'
body_has 'wait timeout: force does not report success' force '"ok":false'
body_has 'wait timeout: reader does not report a failed fetch' waiter '"fetch_failed":false'
: > "$CASE/owner.release"
wait "$owner"
body_has 'wait timeout: owner can still publish' owner '"available":"p-updated"'

new_case dead
start_request owner GET /update/status fail 1; owner=$request_pid
wait_for owner.fetching
start_request replacement GET /update/status p-new-owner; replacement=$request_pid
sleep 1
eq 'dead owner: replacement waits while owner is alive' 1 "$(count_downloads)"
kill -KILL "$owner" 2>/dev/null
wait "$owner" 2>/dev/null || :
wait "$replacement"
eq 'dead owner: waiter takes over' 2 "$(count_downloads)"
body_has 'dead owner: waiter publishes successfully' replacement '"available":"p-new-owner"'
: > "$CASE/owner.release"
wait_for owner.finished
request status GET /update/status skipped
body_has 'dead owner: orphaned download cannot mark new version failed' status '"fetch_failed":false'

printf '\nPASSED: %d\nFAILED: %d\nSKIPPED: 0\n' "$TESTS_PASSED" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
