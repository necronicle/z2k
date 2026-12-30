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
# Запомненный формат p-89.31–37. Для старой миграции существенны
# ключ, подпись первой стратегии и длина каждого пула.
previous_pool() {
    printf '%s %s %s' "--lua-desync=circular:fails=3:time=60:key=$1:nld=2" \
        "--lua-desync=multisplit:seqovl_pattern=tls_clienthello_www_google_com_2:ip_id=zero:strategy=1" \
        "--lua-desync=multidisorder:pos=1:strategy=$2"
}
yt=$(previous_pool yt_tcp 42)
gv="$(previous_pool gv_tcp 40) --lua-desync=fake:payload=tls_client_hello:dir=out:blob=rdp:tcp_seq=-3000:strategy=2:fool=z2k_dynamic_ttl"
current_yt=$(sed -n '/^manual_autocircular_yt /s/^.* : nfqws2 //p' "$root/strats_new2.txt")
current_gv=$(sed -n '/^manual_autocircular_gv /s/^.* : nfqws2 //p' "$root/strats_new2.txt")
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
# v8 должна отличать ещё не обновлённый профиль от актуального.
( NFQWS2_OPT="$yt --new $gv"; _z2k_migrate_pool_renumber_v8 )
_z2k_migrate_pool_renumber_v8
cmp "$tmp/merged" "$state"
NFQWS2_OPT="$current_yt --new $current_gv"
printf '1' > "$Z2K_STATE_FALLBACK.lock"
_z2k_migrate_pool_renumber_v8
rows 0 0 1 > "$tmp/no-merged"
cmp "$tmp/no-merged" "$state"
cmp "$tmp/merged" "$Z2K_STATE_FALLBACK"
rm "$Z2K_STATE_FALLBACK.lock"
_z2k_migrate_pool_renumber_v8
_z2k_migrate_pool_renumber_v8
cmp "$tmp/no-merged" "$state"
cmp "$tmp/no-merged" "$Z2K_STATE_FALLBACK"
NFQWS2_OPT="$(printf '%s' "$current_yt" | sed 's/key=yt_tcp/key=google_tls/') $(rebase_strategy_ids "$current_gv" 41 | sed 's/^.*:key=gv_tcp:nld=2 //')"
_z2k_migrate_pool_renumber_v8
_z2k_migrate_pool_renumber_v8
cmp "$tmp/before" "$state"
cmp "$tmp/before" "$Z2K_STATE_FALLBACK"
printf '[PASS] v7 to v8 round trip, all 160 slots, both state files and delayed merge\n'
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
        # В своей части пользователь мог сохранить снятую штатную стратегию.
        printf '%s\n' '--lua-desync=circular:key=yt_tcp:nld=2 --lua-desync=multisplit:pos=1:seqovl_pattern=tls_clienthello_www_google_com_2:strategy=1' > "$custom/yt_tcp.txt"
        NFQWS2_OPT="$(sed 's/key=yt_tcp/key=google_tls/' "$custom/yt_tcp.txt") $(rebase_strategy_ids "$gv" 1 | sed 's/^.*:key=gv_tcp:nld=2 //')"
    else
        printf '%s\n' '--lua-desync=circular:key=gv_tcp:nld=2 --lua-desync=multisplit:pos=1:strategy=1' > "$custom/gv_tcp.txt"
        NFQWS2_OPT="$(printf '%s' "$yt" | sed 's/key=yt_tcp/key=google_tls/') --lua-desync=multisplit:pos=1:strategy=43"
    fi
    _z2k_migrate_pool_renumber_v7
    _z2k_migrate_pool_renumber_v7
    [ "$(awk -F '\t' 'NR==1{printf "%s,",$3} NR==2{print $3}' "$state")" = "$3" ]
    if [ "$1" = custom_yt ]; then
        NFQWS2_OPT="$(sed 's/key=yt_tcp/key=google_tls/' "$custom/yt_tcp.txt") $(rebase_strategy_ids "$current_gv" 1 | sed 's/^.*:key=gv_tcp:nld=2 //')"
    else
        NFQWS2_OPT="$(printf '%s' "$current_yt" | sed 's/key=yt_tcp/key=google_tls/') --lua-desync=multisplit:pos=1:strategy=42"
    fi
    _z2k_migrate_pool_renumber_v8
    _z2k_migrate_pool_renumber_v8
    [ "$(awk -F '\t' 'NR==1{printf "%s,",$3} NR==2{print $3}' "$state")" = "1,$2" ]
    [ "$(grep -c frozen "$state")" = 2 ]
}
mixed custom_yt 2 1,3
mixed custom_gv 42 2,43
printf '[PASS] google_tls with one user pool\n'

# Прыжок без v7, замок на удалённом варианте и штатный GV № 26.
ZAPRET_BASE=$tmp/pinned
Z2K_STATE_FALLBACK=$ZAPRET_BASE/fallback.tsv
state=$ZAPRET_BASE/extra_strats/cache/autocircular/state.tsv
mkdir -p "$(dirname "$state")" "$ZAPRET_BASE/state"
pinned() {
    printf 'gv_tcp\tgooglevideo.com|4\t%s\t101\tfrozen\trr1.googlevideo.com\n' "$1"
    printf 'gv_tcp\tgooglevideo.com|6\t1\t102\t%s\trr2.googlevideo.com\n' "$2"
    printf 'yt_tcp\tyoutube.com|4\t1\t103\t%s\n' "$2"
    printf 'google_tls\tgooglevideo.com|6\t%s\t104\t%s\n' "$3" "$2"
    printf 'google_tls\tyoutube.com|4\t1\t105\t%s\n' "$2"
}
NFQWS2_OPT="$NFQWS2_OPT --new $current_yt --new $current_gv"
pinned 26 frozen 43 > "$state"
cp "$state" "$tmp/pinned-before"
_z2k_migrate_pool_renumber_v7
_z2k_migrate_pool_renumber_v8
cmp "$tmp/pinned-before" "$state"
for key in gv_tcp yt_tcp google_tls; do
    : > "$ZAPRET_BASE/state/pool-renumber-v7-$key.done"
done
NFQWS2_OPT="$current_yt --new $current_gv --new $(printf '%s' "$current_yt" | sed 's/key=yt_tcp/key=google_tls/') $(rebase_strategy_ids "$current_gv" 41 | sed 's/^.*:key=gv_tcp:nld=2 //')"
mkdir -p "$ZAPRET_BASE/lists/custom-strategies"
printf '%s\n' '--lua-desync=circular:key=gv_tcp:nld=2 --lua-desync=multisplit:pos=1:strategy=1' > "$ZAPRET_BASE/lists/custom-strategies/gv_tcp.txt"
( NFQWS2_OPT="$current_gv"; _z2k_migrate_pool_renumber_v8 )
cmp "$tmp/pinned-before" "$state"
rm "$ZAPRET_BASE/lists/custom-strategies/gv_tcp.txt"
_z2k_migrate_pool_renumber_v8
_z2k_migrate_pool_renumber_v8
pinned 25 auto 42 > "$tmp/pinned-after"
cmp "$tmp/pinned-after" "$state"
printf '[PASS] direct update skips v8, custom pool untouched, frozen GV 26 -> 25, deleted choices unlocked\n'
# Старая v7 могла успеть обработать только один файл до обновления.
ZAPRET_BASE=$tmp/partial
Z2K_STATE_FALLBACK=$ZAPRET_BASE/fallback.tsv
state=$ZAPRET_BASE/extra_strats/cache/autocircular/state.tsv
mkdir -p "$(dirname "$state")"
rows 0 0 0 > "$state"
cp "$state" "$Z2K_STATE_FALLBACK"
printf '1' > "$Z2K_STATE_FALLBACK.lock"
NFQWS2_OPT="$gv" _z2k_migrate_pool_renumber_v7
rm "$Z2K_STATE_FALLBACK.lock"
NFQWS2_OPT="$current_gv" _z2k_migrate_pool_renumber_v8
cmp "$tmp/before" "$state"
cmp "$tmp/before" "$Z2K_STATE_FALLBACK"
printf '[PASS] partially completed v7 only reversed in migrated file\n'
