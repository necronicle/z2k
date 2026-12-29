#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ZAPRET_BASE=$tmp/router
Z2K_STATE_FALLBACK=$tmp/fallback.tsv
state=$ZAPRET_BASE/extra_strats/cache/autocircular/state.tsv
custom=$ZAPRET_BASE/lists/custom-strategies/discord_udp.txt
mkdir -p "$(dirname "$state")" "$(dirname "$custom")"
. "$root/lib/strategies.sh"
awk '/^_z2k_migrate_pool_renumber(_v6)?\(\)/,/^}/' "$root/files/S99zapret2.new" > "$tmp/migration"
. "$tmp/migration"
# Exercise the guard using the shipped profile as the generator assembles it.
eval "$(sed -n '/^Z2K_VOICE_PORTS=/p; /^    discord_udp="--filter-udp=/,/^$/p' "$root/lib/config_official.sh")"
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do
    printf 'discord_udp\th%s\t%s\t123\tfrozen\tname\n' "$n" "$n"
done > "$state"
printf 'rkn_tcp\tother\t12\t123\tfrozen\tname\n' >> "$state"
cp "$state" "$tmp/before"
printf 'discord_udp\tnohost\t11\t456\tauto\t\n' > "$Z2K_STATE_FALLBACK"
NFQWS2_OPT=''
_z2k_migrate_pool_renumber_v6
cmp "$tmp/before" "$state"
NFQWS2_OPT=$discord_udp
printf '%s\n' '--filter-udp=443' > "$custom"
_z2k_migrate_pool_renumber_v6
cmp "$tmp/before" "$state"
[ ! -f "$ZAPRET_BASE/state/pool-renumber-v6.done" ]
printf '# no override\n' > "$custom"
_z2k_migrate_pool_renumber_v6
awk -F '\t' '
    BEGIN { split("1 2 3 4 5 6 1 1 3 1 2 5", ids, " ") }
    $1 == "discord_udp" {
        n = substr($2,2)+0
        mode = (n==7 || n==8 || n==10) ? "auto" : "frozen"
        if ($3 != ids[n] || $4 != 123 || $5 != mode || $6 != "name") exit 1
        count++
    }
    $1 == "rkn_tcp" && $3==12 && $5=="frozen" { other++ }
    END { if (count!=12 || other!=1) exit 1 }
' "$state"
[ "$(cut -f3-5 "$Z2K_STATE_FALLBACK")" = "$(printf '2\t456\tauto')" ]
cmp "$tmp/before" "$state.pre-renumber-v6"
cp "$state" "$tmp/once"
_z2k_migrate_pool_renumber_v6
cmp "$tmp/once" "$state"
printf '[PASS] Discord Voice: v6 migration, old pins, custom profiles and fallback state\n'
