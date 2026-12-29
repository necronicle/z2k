#!/bin/sh
# Смена нумерации в штатных пулах. Один и тот же код запускают оба init.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
. "$root/lib/strategies.sh"
ZAPRET_BASE=$tmp/router
Z2K_STATE_FALLBACK=$tmp/fallback.tsv
state=$ZAPRET_BASE/extra_strats/cache/autocircular/state.tsv
custom=$ZAPRET_BASE/lists/custom-strategies
mkdir -p "$(dirname "$state")" "$custom"
yt=$(sed -n '/^manual_autocircular_yt /s/^.* : nfqws2 //p' "$root/strats_new2.txt")
gv=$(sed -n '/^manual_autocircular_gv /s/^.* : nfqws2 //p' "$root/strats_new2.txt")
rows() {
    awk -v yt="$1" -v gv="$2" -v merged="$3" '
        function row(k,i,shift) {
            printf "%s\thost%d|4\t%d\t123\t%s\tkeep.example\n", k,i,i+shift,(i%2?"auto":"frozen")
        }
        BEGIN {
            print "# state"
            for (i=1;i<=41;i++) row("yt_tcp",i,yt)
            for (i=1;i<=39;i++) row("gv_tcp",i,gv)
            for (i=1;i<=80;i++) row("google_tls",i,merged*(i>41?2:1))
            row("quic",1,0); row("rkn_tcp",12,0); row("discord_udp",6,0)
        }'
}
rows 0 0 0 > "$state"
cp "$state" "$Z2K_STATE_FALLBACK"
cp "$state" "$tmp/before"
export NFQWS2_OPT
NFQWS2_OPT=$(printf '%s --new %s\n' "$yt" "$gv" | sed 's/www_google_com_2/www_google_com/g')
_z2k_migrate_pool_renumber_v7
cmp "$tmp/before" "$state"
printf '%s\n' "$yt" > "$custom/yt_tcp.txt"
NFQWS2_OPT="$yt --new $gv"
printf '1' > "$Z2K_STATE_FALLBACK.lock"
_z2k_migrate_pool_renumber_v7
rows 0 1 0 > "$tmp/gv"
cmp "$tmp/gv" "$state"
cmp "$tmp/before" "$Z2K_STATE_FALLBACK"
rm "$Z2K_STATE_FALLBACK.lock"
printf '# disabled override\n' > "$custom/yt_tcp.txt"
_z2k_migrate_pool_renumber_v7
_z2k_migrate_pool_renumber_v7
rows 1 1 0 > "$tmp/separate"
cmp "$tmp/separate" "$state"
cmp "$tmp/separate" "$Z2K_STATE_FALLBACK"
. "$root/lib/config_official.sh"
# rebase_strategy_ids объявлена внутри генератора.
sed -n '/^    rebase_strategy_ids()/,/^    }/p' "$root/lib/config_official.sh" > "$tmp/rebase"
. "$tmp/rebase"
NFQWS2_OPT="$(printf '%s' "$yt" | sed 's/key=yt_tcp/key=google_tls/') $(rebase_strategy_ids "$gv" 42 | sed 's/^.*:key=gv_tcp:nld=2 //')"
_z2k_migrate_pool_renumber_v7
_z2k_migrate_pool_renumber_v7
rows 1 1 1 > "$tmp/merged"
cmp "$tmp/merged" "$state"
cmp "$tmp/merged" "$Z2K_STATE_FALLBACK"
printf '[PASS] YouTube/GV, google_tls, user pools, locks, retry, persisted and fallback state\n'
# В google_tls один пул может быть своим. При штатном YouTube вся
# пользовательская часть GV по-прежнему идёт сразу за YouTube.
mixed() {
    ZAPRET_BASE=$tmp/$1
    Z2K_STATE_FALLBACK=$ZAPRET_BASE/fallback.tsv
    state=$ZAPRET_BASE/extra_strats/cache/autocircular/state.tsv
    custom=$ZAPRET_BASE/lists/custom-strategies
    mkdir -p "$(dirname "$state")" "$custom"
    printf 'google_tls\tyoutube.com|4\t1\t100\tfrozen\tx\n' > "$state"
    printf 'google_tls\tgooglevideo.com|6\t%s\t100\tfrozen\ty\n' "$2" >> "$state"
    if [ "$1" = custom_yt ]; then
        printf '%s\n' '--lua-desync=circular:key=yt_tcp:nld=2 --lua-desync=multisplit:pos=1:strategy=1' > "$custom/yt_tcp.txt"
        NFQWS2_OPT="$(sed 's/key=yt_tcp/key=google_tls/' "$custom/yt_tcp.txt") $(rebase_strategy_ids "$gv" 1 | sed 's/^.*:key=gv_tcp:nld=2 //')"
    else
        printf '%s\n' '--lua-desync=circular:key=gv_tcp:nld=2 --lua-desync=multisplit:pos=1:strategy=1' > "$custom/gv_tcp.txt"
        NFQWS2_OPT="$(printf '%s' "$yt" | sed 's/key=yt_tcp/key=google_tls/') --lua-desync=multisplit:pos=1:strategy=43"
    fi
    _z2k_migrate_pool_renumber_v7
    _z2k_migrate_pool_renumber_v7
    [ "$(awk -F '\t' 'NR==1{printf "%s,",$3} NR==2{print $3}' "$state")" = "$3" ]
}
mixed custom_yt 2 1,3
mixed custom_gv 42 2,43
printf '[PASS] google_tls with one user pool\n'
