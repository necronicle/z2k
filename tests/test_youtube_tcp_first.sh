#!/bin/sh
# В обоих штатных TCP-пулах первый номер должен дойти до движка без подмен.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
. "$root/lib/utils.sh" >/dev/null 2>&1
. "$root/lib/config_official.sh" >/dev/null 2>&1
export ZAPRET2_DIR="$tmp" Z2K_GVSUB_IPS="$tmp/ips"
mkdir -p "$tmp/lists" "$tmp/lua" "$tmp/extra_strats/cache/autocircular"
cp -R "$root/files/lists/extra_strats/." "$tmp/extra_strats/"
cp "$root"/files/lua/*.lua "$tmp/lua/"
: > "$tmp/config"
printf 'test.example\n' > "$tmp/lists/whitelist.txt"
for pair in yt:YT gv:YT_GV rkn:RKN; do
    sed -n "/^manual_autocircular_${pair%:*} /s/^.* : nfqws2 //p" "$root/strats_new2.txt" > "$tmp/extra_strats/TCP/${pair#*:}/Strategy.txt"
done
sed -n '/^args=.*key=quic:/s/^args=//p' "$root/quic_strats.ini" > "$tmp/extra_strats/UDP/YT/Strategy.txt"
# Изолируем тест от настроек роутера.
safe_config_read() {
    case "$1" in
        Z2K_REFACTOR_PHASE3) echo "$merge" ;;
        Z2K_YOUTUBE_VIDEO_ENABLED) echo 1 ;;
        Z2K_YOUTUBE_VIDEO_METHOD) echo "$video" ;;
        *) printf '%s\n' "${3:-}" ;;
    esac
}
check_pool() {
    awk -v key="$1" -v last="$2" '
        index($0, "key=" key ":") {
            profiles++
            if (index($0,"--lua-desync=z2k_ws")) bad=1
            if ((index($0,"--lua-desync=z2k_preflight")>0) != (key=="gv_tcp" || key=="google_tls")) bad=1
            if ((index($0,":gvonly")>0) != (key=="google_tls")) bad=1
            if (index($0,"--lua-desync=z2k_tls_repeat:") || index($0,":seqovl_pattern=tls_clienthello_www_google_com_2:")) bad=1
            id=0
            for (i=1; i<=NF; i++) {
                if ($i !~ /:strategy=[0-9]+(:|$)/) continue
                n=$i; sub(/.*:strategy=/,"",n); sub(/:.*/,"",n)
                if (n!=id && n!=id+1) bad=1
                id=n
            }
            if (id!=last) bad=1
            yt="--lua-desync=multidisorder:payload=tls_client_hello:dir=out:pos=1,midsld:strategy=1 "
            gv="--lua-desync=fake:payload=tls_client_hello:dir=out:blob=rdp:tcp_seq=-3000:strategy="
            parts="--lua-desync=multidisorder:payload=tls_client_hello:dir=out:pos=2,5,105,host+5,sld-1,endsld-5,endsld:strategy="
            offset=(key=="google_tls"?41:0)
            if (key!="gv_tcp" && (!index($0,yt) || !index($0,parts "7 "))) bad=1
            if (key!="yt_tcp" && (!index($0,gv (offset+1) ":fool=z2k_dynamic_ttl ") || !index($0,parts (offset+25) " "))) bad=1
        }
        END {
            if (!profiles || bad) {print "[FAIL]",key,"profiles",profiles,"last",id; exit 1}
            print "[PASS]",key,profiles,"profiles,",last,"strategies"
        }' "$tmp/flat"
}
video=preflight
for merge in 0 1; do
    generate_nfqws2_opt_from_strategies > "$tmp/config.opt"
    awk -f "$root/tests/lib/nfqws2_flatten.awk" "$tmp/config.opt" > "$tmp/flat"
    if [ "$merge" = 1 ]; then
        check_pool google_tls 80
    else
        check_pool yt_tcp 41
        check_pool gv_tcp 39
    fi
done
video=ws
for merge in 0 1; do
    generate_nfqws2_opt_from_strategies > "$tmp/config.opt"
    awk -f "$root/tests/lib/nfqws2_flatten.awk" "$tmp/config.opt" > "$tmp/flat"
    # The early WS profile must have the exact circular plan, including
    # ranges, signature, TLS payload guard and ALL choices, once per packet.
    awk -v key="$(if [ "$merge" = 1 ]; then echo google_tls; else echo gv_tcp; fi)" '
        index($0, "key=" key ":") {
            plan=substr($0,index($0,"--out-range="))
            if (index($0,"--name=GooglevideoWS ")) {
                n++
                if (index($0,"--filter-l7=") || !index($0,"--lua-desync=z2k_ws_window:") ||
                    index($0,"z2k_ws_retry") || index($0,"--lua-desync=circular:") < index($0,"z2k_ws_window:")) bad=1
                ws=plan
            } else stock=plan
        }
        END {
            if (n!=1 || bad || stock=="" || stock!=ws) {print "[FAIL] WS lost",key; exit 1}
            print "[PASS] WS shares the complete",key,"plan"
        }' "$tmp/flat"
    if [ "$merge" = 0 ]; then
        ( cd "$root"
          export Z2K_MEDIA_DIR="$tmp" Z2K_STATE_DIR_OVERRIDE="$tmp" Z2K_AUTOCIRCULAR_FALLBACK_OVERRIDE="$tmp"
          "${LUA:-lua}" tests/test_youtube_ws_flow.lua "$tmp/flat" )
    fi
done
# A custom GV pool keeps its numbering, even when merged with stock YT.
mkdir -p "$tmp/lists/custom-strategies"
printf '%s\n' '--filter-tcp=443 --filter-l7=tls --payload=tls_client_hello --out-range=-s34228 --lua-desync=circular:fails=3:time=60:key=gv_tcp:nld=2 --lua-desync=multisplit:pos=17:ip_id=zero:strategy=1' > "$tmp/lists/custom-strategies/gv_tcp.txt"
for merge in 0 1; do
    generate_nfqws2_opt_from_strategies > "$tmp/config.opt"
    awk -f "$root/tests/lib/nfqws2_flatten.awk" "$tmp/config.opt" | awk -v merged="$merge" '
        /--name=GooglevideoWS / {
            n++
            key=merged ? "google_tls" : "gv_tcp"
            slot=merged ? 42 : 1
            if (!index($0, "key=" key ":") ||
                !index($0 " ", "--lua-desync=multisplit:pos=17:ip_id=zero:strategy=" slot " ")) bad=1
            if (merged && index($0, ":strategy=43")) bad=1
            if (!merged && index($0, ":strategy=2")) bad=1
        }
        END {
            if (n!=1 || bad) {print "[FAIL] custom GV in WS",key; exit 1}
            print "[PASS] WS uses custom GV in",key,"at slot",slot
        }'
done
blob=tls_clienthello_www_google_com_2
[ "$(wc -c < "$root/files/fake/$blob.bin")" -eq 717 ]
if command -v sha256sum >/dev/null 2>&1; then
    hash=$(sha256sum "$root/files/fake/$blob.bin")
else
    hash=$(shasum -a 256 "$root/files/fake/$blob.bin")
fi
[ "${hash%% *}" = b307219d4729ca5b2a7de8b905fb896356b29d86163dd6eef06a4c0ea269cf55 ]
grep -Fxq "$blob.bin" "$root/z2k.sh"
grep -Fq -- "--blob=$blob:@" "$root/files/S99zapret2.new"
printf '[PASS] TLS ClientHello (717 bytes)\n'
"${LUA:-lua}" "$root/tests/test_youtube_tls_repeat.lua"
