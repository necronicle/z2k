#!/bin/sh
# shellcheck disable=SC2218 # the function is sourced from S99zapret2 above; the wrapper below only replaces it later
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
awk '/^_z2k_migrate_rotator_sld\(\)/,/^}/' "$ROOT/files/S99zapret2.new" > "$TMP/migrate.sh"
. "$TMP/migrate.sh"
ZAPRET_BASE=$TMP/base
Z2K_STATE_FALLBACK=$TMP/fallback.tsv
export ZAPRET_BASE Z2K_STATE_FALLBACK
mkdir -p "$ZAPRET_BASE/extra_strats/cache/autocircular"
STATE=$ZAPRET_BASE/extra_strats/cache/autocircular/state.tsv
printf 'rkn_tcp\tapi.discord.com|4\t2\t100\tfrozen\tgood.example\nrkn_tcp\tcdn.discord.com|4\t4\t200\tauto\t\nrkn_tcp\tapi.discord.com|6\t5\t110\tauto\t\nquic\tcdn.discord.com|4\t3\t200\tauto\t\ndiscord_udp\tnohost\t1\t200\tfrozen\t\nrkn_tcp\t1.2.3.4|4\t1\t200\tauto\t\n' > "$STATE"
printf 'rkn_tcp\tapi.discord.com|4\t6\t150\tfrozen\tnew.example\n' > "$Z2K_STATE_FALLBACK"
printf 'gv_tcp\trr1.googlevideo.com|4\t2\t110\tauto\ngv_tcp\trr2.googlevideo.com|4\t4\t170\tfrozen\nyt_tcp\tshop.alpha.co.uk|4\t2\t190\tauto\nyt_tcp\tshop.beta.co.uk|4\t3\t200\tauto\n' >> "$STATE"
# Already upgraded through 86.2, then accumulated exact-host records on 88.22.
mkdir -p "$ZAPRET_BASE/state"
# Reproduce an 88.28 marker alongside state written by the 88.24 core.
: > "$ZAPRET_BASE/state/domain-sld-v2.done"
printf 'yt_tcp\ti.ytimg.com|4\t3\t1796655797\tauto\nquic\tyt3.ggpht.com|4\t1\t1796655025\tauto\n' >> "$STATE"
printf 'yt_tcp\ti.ytimg.com|4\t1\t1796655148\tauto\nyt_tcp\tyt3.ggpht.com|4\t1\t1796655028\tauto\n' >> "$Z2K_STATE_FALLBACK"
printf 'rkn_tcp\tdiscord.com|4\t3\t80\tfrozen\tkeep.example\nquic\tdiscord.com|4\t2\t90\tauto\nquic\tapi.discord.com|4\t7\t210\tfrozen\n' >> "$STATE"
# A newer unfreeze of the domain in the fallback must survive an older lock.
printf 'yt_tcp\tkeep.net|4\t1\t100\tfrozen\n' >> "$STATE"
printf 'yt_tcp\tkeep.net|4\t2\t110\tauto\n' >> "$Z2K_STATE_FALLBACK"
cp "$STATE" "$TMP/original"
_z2k_migrate_rotator_sld
awk -F '\t' '$1=="rkn_tcp" && $2=="discord.com|4" && $3==3 && $5=="frozen" && $6=="keep.example" {ok=1} END{exit !ok}' "$STATE"
awk -F '\t' '$1=="quic" && $2=="discord.com|4" && $3==2 && $5=="auto" {ok=1} END{exit !ok}' "$STATE"
[ "$(awk '!/^#/ && NF{n++} END{print n}' "$STATE")" = 11 ]
awk -F '\t' '$1=="gv_tcp" && $2=="googlevideo.com|4" && $3==4 && $5=="auto"{ok=1} END{exit !ok}' "$STATE"
awk -F '\t' '$1=="yt_tcp" && $2=="keep.net|4" && $3==2 && $5=="auto"{ok=1} END{exit !ok}' "$STATE"
grep -Fq 'co.uk|4' "$STATE"
if grep -Eq '(api[.]discord|shop[.]|rr[12][.]googlevideo)' "$STATE"; then exit 1; fi
awk -F '\t' '$1=="yt_tcp" && $2=="ytimg.com|4" && $3==3 {yt=1}
    $2=="ggpht.com|4" {pool[$1]=1} END {exit !(yt && pool["quic"] && pool["yt_tcp"])}' "$STATE"
cmp "$STATE" "$Z2K_STATE_FALLBACK"
cmp "$TMP/original" "$STATE.pre-sld-v3"
grep -q '1.2.3.4|4' "$STATE"
cp "$STATE" "$TMP/once"
_z2k_migrate_rotator_sld
cmp "$TMP/once" "$STATE"
# A lock held by the panel must prevent both migration and completion marker.
rm "$ZAPRET_BASE/state/domain-sld-v3.done"
printf '%s' "$(date +%s)" > "$STATE.lock"
if _z2k_migrate_rotator_sld; then echo '[FAIL] ignored state lock'; exit 1; fi
[ ! -e "$ZAPRET_BASE/state/domain-sld-v3.done" ]
cmp "$TMP/once" "$STATE"
# Exercise the real startup order: preparation must not erase the panel lock,
# A failed SLD migration must not launch either daemon.
awk '/^ensure_autocircular_files\(\)/,/^}/; /^start_daemons\(\)/,/^}/' "$ROOT/files/S99zapret2.new" > "$TMP/start.sh"
. "$TMP/start.sh"
z2k_daemon_fail_reset() { :; }
stop_all_nfqws() { :; }
_z2k_migrate_pool_renumber_v6() { :; }
_z2k_migrate_pool_renumber_v7() { :; }
_z2k_migrate_pool_renumber_v8() { :; }
_z2k_migrate_broad_udp_removal_v1() { :; }
_z2k_cleanup_retired_role() { :; }
standard_mode_daemons() { touch "$TMP/started"; }
custom_runner() { touch "$TMP/started"; }
eval "$(awk '/^_z2k_migrate_rotator_sld\(\)/,/^}/' "$ROOT/files/S99zapret2.new" | sed 's/^_z2k_migrate_rotator_sld()/_z2k_migrate_rotator_sld_actual()/')"
_z2k_migrate_rotator_sld() { touch "$TMP/gate-reached"; _z2k_migrate_rotator_sld_actual; }
if start_daemons; then echo '[FAIL] startup accepted failed migration'; exit 1; fi
[ ! -e "$TMP/started" ]
[ -f "$TMP/gate-reached" ]
[ -f "$STATE.lock" ]
cmp "$TMP/once" "$STATE"
# A stale timestamp can be recovered; a running old daemon cannot be migrated.
printf '1' > "$STATE.lock"
PIDDIR=$TMP/pids; mkdir -p "$PIDDIR"
printf '%s' "$$" > "$PIDDIR/nfqws2_test.pid"
if _z2k_migrate_rotator_sld; then echo '[FAIL] migrated a running daemon'; exit 1; fi
rm "$PIDDIR/nfqws2_test.pid"
_z2k_migrate_rotator_sld
[ -f "$ZAPRET_BASE/state/domain-sld-v3.done" ]
rm "$ZAPRET_BASE/state/domain-sld-v3.done"
: > "$STATE.lock"
_z2k_migrate_rotator_sld
[ ! -e "$STATE.lock" ]
[ -f "$ZAPRET_BASE/state/domain-sld-v3.done" ]
printf '[PASS] merge keeps frozen strategy, family, pool, IP, SNI, backup and lock; idempotent\nPASSED: 1\nFAILED: 0\n'
