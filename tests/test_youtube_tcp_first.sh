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
        *) printf '%s\n' "${3:-}" ;;
    esac
}
first='--lua-desync=fake:blob=0x0F:repeats=11:tcp_ts=-600000:ip_id=zero:strategy=1 --lua-desync=z2k_tls_repeat:blob=fake_default_tls:repeats=7:tcp_ts=-600000:tls_mod=rnd,dupsid,sni=www.google.com:ip_id=zero:strategy=1 --lua-desync=multisplit:pos=1,midsld-1,endhost-1:seqovl=717:seqovl_pattern=tls_clienthello_www_google_com_2:ip_id=zero:strategy=1'
check_pool() {
    awk -v key="$1" -v last="$2" -v expect="$first" '
        index($0, "key=" key ":") {
            profiles++
            if (index($0,"--lua-desync=z2k_ws")) bad=1
            if ((index($0,"--lua-desync=z2k_preflight")>0) != (key=="gv_tcp" || key=="google_tls")) bad=1
            if ((index($0,":gvonly")>0) != (key=="google_tls")) bad=1
            id=0; first=""; second=""
            for (i=1; i<=NF; i++) {
                if ($i !~ /:strategy=[0-9]+(:|$)/) continue
                n=$i; sub(/.*:strategy=/,"",n); sub(/:.*/,"",n)
                if (n!=id && n!=id+1) bad=1
                id=n
                if (id==1) first=first (first?" ":"") $i
                if (id==43) second=second (second?" ":"") $i
            }
            if (first!=expect || id!=last) bad=1
            if (key=="google_tls") {
                gsub(/:strategy=43/,":strategy=1",second)
                if (second!=expect) bad=1
            }
        }
        END {
            if (!profiles || bad) {print "[FAIL]",key,"profiles",profiles,"last",id; exit 1}
            print "[PASS]",key,profiles,"profiles,",last,"strategies"
        }' "$tmp/flat"
}
for merge in 0 1; do
    generate_nfqws2_opt_from_strategies > "$tmp/config.opt"
    awk -f "$root/tests/lib/nfqws2_flatten.awk" "$tmp/config.opt" > "$tmp/flat"
    if [ "$merge" = 1 ]; then
        check_pool google_tls 82
    else
        check_pool yt_tcp 42
        check_pool gv_tcp 40
    fi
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
