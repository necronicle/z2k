#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export ZAPRET2_DIR="$tmp/z" Z2K_MEDIA_ROOT="$tmp/m" Z2K_MEDIA_DETECT="$tmp/bin/detect"
export STATE_FILE="$tmp/state.tsv" STATE_FILE_FALLBACK="$tmp/fallback.tsv" PATH="$tmp/bin:$PATH"
mkdir -p "$ZAPRET2_DIR/webpanel/cgi" "$Z2K_MEDIA_ROOT" "$tmp/bin"
cp webpanel/cgi/actions.sh "$ZAPRET2_DIR/webpanel/cgi/"
touch "$Z2K_MEDIA_ROOT/receipt"
echo p-9 > "$ZAPRET2_DIR/.z2k-installed-tag"
cat > "$ZAPRET2_DIR/config" <<'CONFIG'
ENABLED=1
NFQWS2_OPT="
--lua-desync=circular:key=yt_tcp --lua-desync=a:strategy=1 --lua-desync=b:strategy=2
--new --lua-desync=circular:key=quic --lua-desync=a:strategy=1 --lua-desync=b:strategy=2
--new --lua-desync=circular:key=gv_tcp --lua-desync=a:strategy=1
--new --lua-desync=circular:key=rkn_tcp --lua-desync=a:strategy=1
"
CONFIG
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/flock"
cat > "$ZAPRET2_DIR/z2k-ytimg-refresh.sh" <<'END'
echo "$*" >> "$Z2K_MEDIA_ROOT/pins"
if [ "$1" = candidates ] && [ -e "$Z2K_MEDIA_ROOT/replace" ]; then printf '%s\n' manual:192.178.41.6 192.178.41.6 142.251.154.13; exit; fi
if [ "$1" = candidates ]; then printf '%s\n' - 142.251.154.13; fi
END
cat > "$tmp/bin/detect" <<'END'
#!/bin/sh
echo "$*" >> "$Z2K_MEDIA_ROOT/trials"
case "$*" in
    *'-target site '*' -quic=false '*' -count '*)
        if [ -f "$Z2K_MEDIA_ROOT/edit" ]; then
            . "$ZAPRET2_DIR/lib/media-actions.sh"
            state_set yt_tcp 'youtube.com|4' 1 auto
        fi
        if [ -f "$Z2K_MEDIA_ROOT/seed" ]; then
            printf 'yt_tcp\tyoutube.com|4\t1\t105\tauto\n' >> "$STATE_FILE"
            rm "$Z2K_MEDIA_ROOT/seed"
        fi ;;
    *'-target preview '*' -quic=true '*)
        if [ -f "$Z2K_MEDIA_ROOT/always-fail" ]; then
            case "$*" in *' -count '*) ;; *) echo 'control failed preview/timeout/0' >&2; exit 1 ;; esac
        fi
        if [ -f "$Z2K_MEDIA_ROOT/retry" ]; then
            case "$*" in *' -count '*) ;; *) rm "$Z2K_MEDIA_ROOT/retry"; exit 1 ;; esac
        fi ;;
esac
case "$*" in
    *'-target domain:rkn_tcp:www.meduza.io '*' -count '*) echo 'confirmed meduza.io|4 1 93.184.216.34 4 4 5000 200 24' ;;
    *'-target domain:quic:www.meduza.io '*' -count '*) echo 'confirmed meduza.io|4 2 93.184.216.34 4 4 5000 200 24' ;;
    *'-latency'*)
        case "$*" in
            *'-target site '*'-quic=false'*) if [ -f "$Z2K_MEDIA_ROOT/unknown" ]; then exit 1; fi
            if [ -f "$Z2K_MEDIA_ROOT/failed" ]; then echo failed; exit; fi
            if [ -f "$Z2K_MEDIA_ROOT/slow" ]; then echo 1800; exit; fi
            if [ -f "$Z2K_MEDIA_ROOT/transient" ]; then rm "$Z2K_MEDIA_ROOT/transient"; exit 1; fi ;;
        esac
        echo 250 ;;
    *'-target site '*' -quic=false '*' -locked=true '*)
        if [ -f "$Z2K_MEDIA_ROOT/better" ]; then echo 'improved youtube.com|4 1 142.251.157.4 8 8 65536 100 200'
        else echo 'retained youtube.com|4 2 - 8 8 65536 300 100'; fi ;;
    *'-target preview '*' -quic=false '*' -locked=true '*)
        if [ -e "$Z2K_MEDIA_ROOT/replace" ]; then echo 'improved ytimg.com|4 1 142.251.154.13 5 5 10000 305'
        else echo 'retained - 0 - 0 0 0 0 0'; fi ;;
    *'-locked=true'*) echo 'retained - 0 - 0 0 0 0 0' ;;
    *'-target site '*' -count '*) echo 'confirmed youtube.com|4 2 142.251.157.4 5 4 65536 300' ;;
    *'-target site '*) [ ! -e "$Z2K_MEDIA_ROOT/reject" ] ;;
    *'-target preview '*' -count '*) echo 'confirmed ytimg.com|4 1 142.251.154.13 5 5 10000 305' ;;
    *'-target preview '*) [ ! -e "$Z2K_MEDIA_ROOT/fail" ] ;;
    *'-target video '*) echo 'pending-resource - 0 - 0 0 0 0' ;;
    *'-target instagram '*) echo 'unconfirmed - 0 - 0 0 0 0' ;;
    *'-target fbcdn.net '*) echo 'confirmed fbcdn.net|4 1 157.240.0.1 4 4 1000 500' ;;
    *'-target cdninstagram.com '*) echo 'confirmed cdninstagram.com|4 1 157.240.0.2 4 4 1000 500' ;;
esac
END
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sleep"
REAL_DATE=$(command -v date)
export REAL_DATE
cat > "$tmp/bin/date" <<'END'
#!/bin/sh
case "$1" in
    +%Y%j) echo "${TEST_NIGHT:-2026364}" ;;
    +%H%M) echo "${TEST_CLOCK:-0435}" ;;
    +%M) echo 35 ;;
    *) exec "$REAL_DATE" "$@" ;;
esac
END
chmod +x "$tmp/bin/"*
TEST_CLOCK=1435 sh files/z2k-media-test.sh auto
[ ! -e "$Z2K_MEDIA_ROOT/trials" ]
touch "$Z2K_MEDIA_ROOT/seed" "$Z2K_MEDIA_ROOT/retry"
printf 'rkn_tcp\tinstagram.com|4\t1\t100\tfrozen\n' > "$STATE_FILE"
sh files/z2k-media-test.sh auto
awk 'NF!=4 || $2>= $3 || (NR>1 && $2<=last) {bad=1} {last=$2} END {exit bad || NR!=12}' "$Z2K_MEDIA_ROOT/plan"
# One TCP video finalist needs a continuous load in addition to the two repeats.
awk '$1=="video"{off=$2;next} off {exit $2-off!=5}' "$Z2K_MEDIA_ROOT/plan"
grep -Fq 'preview applied 1' "$Z2K_MEDIA_ROOT/result"
grep -Fq 'site applied 2' "$Z2K_MEDIA_ROOT/result"
grep -q '^site confirmed .* previous 1$' "$Z2K_MEDIA_ROOT/result"
grep -q '^preview-quic 1 ' "$Z2K_MEDIA_ROOT/control-log"
grep -q '^preview-quic applied' "$Z2K_MEDIA_ROOT/result"
echo '[PASS] concurrent auto row and temporary HTTP/3 control failure'
grep -Fq 'instagram pinned-ok 1' "$Z2K_MEDIA_ROOT/result"
grep -Fq 'video pending-resource' "$Z2K_MEDIA_ROOT/result"
grep 'target preview' "$Z2K_MEDIA_ROOT/trials" | grep -q -- '-first 2'
grep -q 'apply - 142.251.154.13' "$Z2K_MEDIA_ROOT/pins"
grep -q 'fbcdn.net|4' "$STATE_FILE"
grep -q 'cdninstagram.com|4' "$STATE_FILE"
echo '[PASS] site seeds preview, both CDNs isolated and frozen group preserved'
awk '$2 ~ /^(youtube.com|ytimg.com|cdninstagram.com|fbcdn.net)[|]4$/ && $5=="frozen" {n++} END {exit n!=8}' "$STATE_FILE"
grep -Fq 'site-quic applied 2 frozen' "$Z2K_MEDIA_ROOT/result"
[ "$(grep -c '^apply ' "$Z2K_MEDIA_ROOT/pins")" = 1 ]
# Locked rows require evidence of improvement.
: > "$Z2K_MEDIA_ROOT/trials"
sh files/z2k-media-test.sh manual > "$tmp/manual"
grep -Fq 'site retained 2' "$Z2K_MEDIA_ROOT/result"
grep -Fq 'preview retained 1' "$Z2K_MEDIA_ROOT/result"
grep -q 'target site .*locked=true' "$Z2K_MEDIA_ROOT/trials"
touch "$Z2K_MEDIA_ROOT/replace" "$Z2K_MEDIA_ROOT/fail"
sh files/z2k-media-test.sh manual > "$tmp/replace"
grep -Fq 'apply manual:192.178.41.6 142.251.154.13' "$Z2K_MEDIA_ROOT/pins"
grep -Fq 'restore 142.251.154.13 manual:192.178.41.6' "$Z2K_MEDIA_ROOT/pins"
grep -Fq 'preview check-failed' "$Z2K_MEDIA_ROOT/result"
rm "$Z2K_MEDIA_ROOT/replace" "$Z2K_MEDIA_ROOT/fail"
echo '[PASS] same locked strategy on a better address and manual address rollback'
unlock() (
    . "$ZAPRET2_DIR/webpanel/cgi/actions.sh"
    state_set "$1" "$2" "$3" auto
)
unlock yt_tcp 'youtube.com|4' 2
touch "$Z2K_MEDIA_ROOT/transient"
echo p-10 > "$ZAPRET2_DIR/.z2k-installed-tag"
sh files/z2k-media-test.sh auto
[ ! -f "$Z2K_MEDIA_ROOT/transient" ]
grep -Fq 'site healthy 2' "$Z2K_MEDIA_ROOT/result"
grep -Fq 'preview pinned-ok 1'  "$Z2K_MEDIA_ROOT/result"
grep -Fq 'video pending-resource' "$Z2K_MEDIA_ROOT/result"
[ "$(grep -c '^apply ' "$Z2K_MEDIA_ROOT/pins")" = 2 ]
echo '[PASS] independent QUIC pool and resume without reapplying IP'
touch "$Z2K_MEDIA_ROOT/slow"
: > "$Z2K_MEDIA_ROOT/trials"
sh files/z2k-media-test.sh auto
grep -Fq 'site applied 2' "$Z2K_MEDIA_ROOT/result"
grep -Fq 'site-quic pinned-ok 2' "$Z2K_MEDIA_ROOT/result"
[ "$(grep -c 'target site .*quic=false .*latency' "$Z2K_MEDIA_ROOT/trials")" = 2 ]
echo '[PASS] sustained slowdown only retests the affected group'
unlock yt_tcp 'ytimg.com|4' 1
# A retried request or another launch on the same date is not a second night.
: > "$Z2K_MEDIA_ROOT/trials"
TEST_NIGHT=2026365 sh files/z2k-media-test.sh auto
TEST_NIGHT=2026365 sh files/z2k-media-test.sh auto
grep -Fq 'site pinned-retry 2' "$Z2K_MEDIA_ROOT/result"
warnings() (
    . "$ZAPRET2_DIR/webpanel/cgi/actions.sh"
    media_warnings
)
[ -z "$(warnings)" ]
TEST_NIGHT=2027001 sh files/z2k-media-test.sh auto
grep -Fq 'site pinned-alert 2' "$Z2K_MEDIA_ROOT/result"
warnings | grep -Fq 'youtube.com · IPv4 · TCP · №2'
[ "$(grep -c 'target site .*locked=true' "$Z2K_MEDIA_ROOT/trials")" = 1 ]
awk '$1=="yt_tcp" && $2=="youtube.com|4" && $5=="frozen" && $3==2 {ok=1} END {exit !ok}' "$STATE_FILE"
echo '[PASS] two nights across year boundary warn without rotating or unlocking'
rm "$Z2K_MEDIA_ROOT/slow"
TEST_NIGHT=2027002 sh files/z2k-media-test.sh auto
[ -z "$(warnings)" ]
: > "$Z2K_MEDIA_ROOT/trials"
touch "$Z2K_MEDIA_ROOT/failed"
TEST_NIGHT=2027003 sh files/z2k-media-test.sh auto
touch "$Z2K_MEDIA_ROOT/unknown"
TEST_NIGHT=2027004 sh files/z2k-media-test.sh auto
grep -Fq 'site pinned-unknown 2' "$Z2K_MEDIA_ROOT/result"
rm "$Z2K_MEDIA_ROOT/unknown"
TEST_NIGHT=2027005 sh files/z2k-media-test.sh auto
[ -z "$(warnings)" ]
TEST_NIGHT=2027006 sh files/z2k-media-test.sh auto
warnings | grep -Fq 'загрузка не прошла'
touch "$Z2K_MEDIA_ROOT/better" "$Z2K_MEDIA_ROOT/reject"
grep '^yt_tcp[[:space:]]youtube.com|4' "$STATE_FILE" > "$tmp/locked"
TEST_NIGHT=2027007 sh files/z2k-media-test.sh auto
grep -q '^site check-failed' "$Z2K_MEDIA_ROOT/result"
grep '^yt_tcp[[:space:]]youtube.com|4' "$STATE_FILE" | cmp - "$tmp/locked"
warnings | grep -Fq 'загрузка не прошла'
rm "$Z2K_MEDIA_ROOT/reject"
TEST_NIGHT=2027008 sh files/z2k-media-test.sh auto
grep -q '^site applied 1 frozen' "$Z2K_MEDIA_ROOT/result"
[ -z "$(warnings)" ]
rm "$Z2K_MEDIA_ROOT/better"
echo '[PASS] failed control restores exact lock, better choice stays frozen'
unlock yt_tcp 'youtube.com|4' 2
[ -z "$(warnings)" ]
rm "$Z2K_MEDIA_ROOT/failed"
echo '[PASS] missing data interrupts streak, manual unlock hides warning'
: > "$Z2K_MEDIA_ROOT/trials"
echo Z2K_MEDIA_NIGHTLY=0 >> "$ZAPRET2_DIR/config"
sh files/z2k-media-test.sh auto
[ ! -s "$Z2K_MEDIA_ROOT/trials" ]
mkdir -p "$ZAPRET2_DIR/lib"
mv "$ZAPRET2_DIR/webpanel/cgi/actions.sh" "$ZAPRET2_DIR/lib/media-actions.sh"
touch "$Z2K_MEDIA_ROOT/fail"
cp files/z2k-media-test.sh "$ZAPRET2_DIR/"
sh z2k.sh media > "$tmp/console"
grep -q 'Превью · TCP · IPv4' "$tmp/console"
grep -q 'завершена частично' "$tmp/console"
grep -Fq 'restore 142.251.154.13 -' "$Z2K_MEDIA_ROOT/pins"
awk '$1=="yt_tcp" && $2=="ytimg.com|4" && $3==1 && $5=="auto" {ok=1} END {exit !ok}' "$STATE_FILE"
grep -Fq 'preview check-failed' "$Z2K_MEDIA_ROOT/result"
echo '[PASS] failed ordinary-path confirmation rolls back preview'
mkdir -p "$ZAPRET2_DIR/lists"
echo meduza.io > "$ZAPRET2_DIR/lists/extra-domains.txt"
cp "$ZAPRET2_DIR/.z2k-media-resume" "$tmp/before"
: > "$Z2K_MEDIA_ROOT/trials"
sh z2k.sh media WWW.Meduza.io. > "$tmp/one"
awk 'NR==1 && $2==0 && $3==11 {a=1} NR==2 && $2==4 && $3==11 {b=1} END {exit !(a && b && NR==2)}' "$Z2K_MEDIA_ROOT/plan"
grep -q 'domain:rkn_tcp:www.meduza.io applied 1' "$Z2K_MEDIA_ROOT/result"
grep -q 'domain:quic:www.meduza.io-quic applied 2' "$Z2K_MEDIA_ROOT/result"
[ "$(grep -vc 'target domain:' "$Z2K_MEDIA_ROOT/trials")" = 0 ]
awk '$2=="meduza.io|4" && $5=="auto" {n++} END {exit n!=2}' "$STATE_FILE"
cmp "$tmp/before" "$ZAPRET2_DIR/.z2k-media-resume"
echo meduza.io > "$ZAPRET2_DIR/lists/whitelist.txt"
: > "$Z2K_MEDIA_ROOT/trials"
if sh z2k.sh media www.meduza.io; then exit 1; fi
grep -q ' excluded' "$Z2K_MEDIA_ROOT/result"
if sh z2k.sh media unknown.org; then exit 1; fi
grep -q ' unlisted' "$Z2K_MEDIA_ROOT/result"
if sh z2k.sh media 'https://localhost/'; then exit 1; fi
[ ! -s "$Z2K_MEDIA_ROOT/trials" ]
echo '[PASS] one domain, parent key, no other tests, no scheduled entry, exclusions and invalid input'
printf 'yt_tcp youtube.com|4 1 2 - 142.251.157.4\n' > "$ZAPRET2_DIR/.z2k-media-transaction"
grep '^yt_tcp[[:space:]]youtube.com|4' "$STATE_FILE" >> "$ZAPRET2_DIR/.z2k-media-transaction"
echo Z2K_MEDIA_NIGHTLY=1 >> "$ZAPRET2_DIR/config"
echo Z2K_CATEGORY_YOUTUBE=0 >> "$ZAPRET2_DIR/config"
echo Z2K_CATEGORY_RKN=0 >> "$ZAPRET2_DIR/config"
sh files/z2k-media-test.sh auto
grep -q '^yt_tcp[[:space:]]youtube.com|4[[:space:]]1[[:space:]]' "$STATE_FILE"
[ ! -e "$ZAPRET2_DIR/.z2k-media-transaction" ]

echo '[PASS] interrupted commit recovered before next sweep'

# A panel edit wins over automatic selection even if it creates an auto row.
sed '/^Z2K_CATEGORY_/d' "$ZAPRET2_DIR/config" > "$ZAPRET2_DIR/config.new"
mv "$ZAPRET2_DIR/config.new" "$ZAPRET2_DIR/config"
rm -f "$STATE_FILE" "$STATE_FILE_FALLBACK" "$Z2K_MEDIA_ROOT/fail"
touch "$Z2K_MEDIA_ROOT/edit" "$Z2K_MEDIA_ROOT/always-fail"
sh files/z2k-media-test.sh manual > "$tmp/operator"
grep -Fxq 'site changed' "$Z2K_MEDIA_ROOT/result"
grep -Fxq 'yt_tcp youtube.com|4' "$Z2K_MEDIA_ROOT/edits"
awk '$1=="yt_tcp" && $2=="youtube.com|4" && $3==1 && $5=="auto" {ok=1} END {exit !ok}' "$STATE_FILE"
[ "$(grep -c '^preview-quic .* preview/timeout/0' "$Z2K_MEDIA_ROOT/control-log")" = 3 ]
grep -Fxq 'preview-quic check-failed' "$Z2K_MEDIA_ROOT/result"
if grep -q '^quic[[:space:]]ytimg.com|4' "$STATE_FILE"; then exit 1; fi
echo '[PASS] explicit edit wins, persistent HTTP/3 failure rolls back after three attempts'
