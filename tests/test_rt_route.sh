#!/bin/sh
# Exercise the router's generator and route hook. Only the platform DNS API
# is substituted here. The init scripts are tested separately.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
ZAPRET2_DIR=$tmp/z
RT_RUN=$tmp/run
export ZAPRET2_DIR
. "$ROOT/lib/utils.sh" >/dev/null 2>&1
. "$ROOT/lib/config_official.sh" >/dev/null 2>&1
set -e
n=0
ok() { n=$((n+1)); echo "[PASS] $1"; }
fail() { echo "[FAIL] $1"; printf '\nPASSED: %d\nFAILED: 1\n' "$n"; exit 1; }
z=$ZAPRET2_DIR
mkdir -p "$z/lists" "$z/extra_strats/TCP/RKN" "$z/ipset" "$z/state" "$RT_RUN"
printf 'ENABLED=1\nZ2K_AUTOHOSTLIST=1\n' > "$z/config"
printf 'rutracker.org\n' > "$z/lists/extra-domains.txt"
printf 'bank.example\n' > "$z/lists/whitelist.txt"
printf 'other.example\n' > "$z/extra_strats/TCP/RKN/List.txt"
printf 'rutracker.org\n' > "$z/ipset/zapret-hosts-auto.txt"
printf 'rkn_tcp\trutracker.org|4\t17\t12345\tfrozen\t\n' > "$z/state/state.tsv"
printf '%s\n' '--filter-tcp=443 --filter-l7=tls --lua-desync=circular:fails=3:time=60:key=rkn_tcp --lua-desync=fake:payload=tls_client_hello:dir=out:blob=fake_default_tls:repeats=6:strategy=1' > "$z/extra_strats/TCP/RKN/Strategy.txt"
domains=$z/lists/rt-domains.txt
guard=$z/lists/rt-bridge.txt
if [ -f "$ROOT/files/lists/rt-domains.txt" ]; then cp "$ROOT/files/lists/rt-domains.txt" "$domains"; fi
gen() { generate_nfqws2_opt_from_strategies 2>/dev/null > "$tmp/opt" || fail "cannot generate options"; }
gen
for key in rkn_tcp http_rkn quic; do
    grep -F "key=$key" "$tmp/opt" | grep -F -- "--hostlist=$domains" | grep -qF -- "--hostlist-exclude=$guard" || fail "$key must accept five names only when the bridge releases them"
done
grep -F -- '--hostlist-auto=' "$tmp/opt" | grep -qF -- "--hostlist-exclude=$guard" || fail "auto detection can interfere with the bridge"
[ -f "$guard" ] || fail "nfqws2 cannot start before the first health sample"
ok "RKN, HTTP, QUIC and auto detector honour the bridge exclusion"
sed -n 's/^DOMAINS="\([^"]*\)"/\1/p' "$ROOT/files/init.d/S96z2k-rt-proxy" | tr ' ' '\n' | sed 's/^/^/' | sort > "$tmp/expected"
sort "$domains" > "$tmp/actual"
cmp "$tmp/expected" "$tmp/actual" || fail "strategy domains must match the five DNS pins exactly"
ok "only the exact names, without alias or sibling domains"
preserved() {
    cksum "$z/state/state.tsv" "$z/lists/extra-domains.txt" "$z/lists/whitelist.txt" "$z/ipset/zapret-hosts-auto.txt" "$z/extra_strats/TCP/RKN/List.txt"
}
before=$(preserved)
. "$ROOT/files/z2k-rt-route.sh"
rt_dns() {
    echo "$1" >> "$tmp/calls"
    case "$1" in
        bridge) cmp -s "$domains" "$guard" || fail "pin before exclusion" ;;
    esac
    [ "$broken" != "$1" ] || return 1
    echo "$1" > "$tmp/dns"
}
broken=
echo $$ > "$RT_RUN/z2k-rt.child"
rt_restore || fail "initial bridge state"
[ "$(cat "$tmp/dns")" = bridge ] || fail "initial pin"
rt_sample $$ hold down 0 5
rt_sample $$ hold direct 0 5
rt_sample $$ bridge proxy 4 5
[ "$(wc -l < "$tmp/calls")" -eq 1 ] || fail "steady probes write configuration"
ok "transient outage, direct, then proxy leave DNS unchanged"
rt_sample $$ fallback down 0 5
[ ! -s "$guard" ] && [ "$(cat "$tmp/dns")" = fallback ] || fail "fallback"
rt_sample $$ hold proxy 1 5
[ ! -s "$guard" ] || fail "one sample restored DNS"
gen
[ ! -s "$guard" ] || fail "config regeneration restored DNS"
rt_restore
[ "$(cat "$tmp/dns")" = fallback ] || fail "service restart restored DNS"
ok "fallback survives a short recovery, config regeneration and service restart"
rt_sample $$ bridge direct 0 5
[ "$(cat "$tmp/dns")" = bridge ] && cmp -s "$domains" "$guard" || fail "direct did not restore exclusions"
[ "$(preserved)" = "$before" ] || fail "changed user lists or frozen strategy"
ok "restoration keeps state, manual lists and strategy lock intact"
broken=fallback
if rt_sample $$ fallback down 0 5; then fail "DNS failure was hidden"; fi
cmp -s "$domains" "$guard" || fail "strategy applied while DNS is pinned"
grep -q ' error ' "$RT_RUN/z2k-rt.status" || fail "DNS failure reported as success"
broken=
rt_sample $$ fallback down 0 5
[ ! -s "$guard" ] || fail "DNS failure not retried"
broken=bridge
if rt_sample $$ bridge proxy 3 5; then fail "failed restore was hidden"; fi
[ ! -s "$guard" ] && [ "$(cat "$tmp/dns")" = fallback ] || fail "partial restore stranded clients"
ok "platform failures preserve the last usable path and are retried"
broken=
rt_sample 12345 bridge proxy 1 5 || :
[ ! -s "$guard" ] || fail "stale child restored DNS"
echo ENABLED=0 > "$z/config"
rt_sample $$ bridge proxy 1 5 || :
[ ! -s "$guard" ] && [ "$(cat "$tmp/dns")" = fallback ] || fail "late health sample ignored stop"
ok "stale and disabled workers cannot restore a pin"
echo 'Z2K_CATEGORY_RKN=0' > "$z/config"
gen
if grep -qF -- "--hostlist=$domains" "$tmp/opt";then fail "re-enabled disabled RKN category";fi
ok "explicit RKN disable wins"
printf '\nPASSED: %d\nFAILED: 0\n' "$n"
