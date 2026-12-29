#!/bin/sh
# При выключении Preflight снимаются и прежние, и текущие правила.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^z2k_gvsub_dns_rule()/,/^}/p; /^z2k_gvsub_fw_stop()/,/^}/p' files/S99zapret2.new > "$tmp/cleanup"
. "$tmp/cleanup"
Z2K_GVSUB_QUEUE=210
z2k_gvsub_legacy_purge() { :; }
iptablesw() { echo "4 $*" >> "$tmp/log"; return 1; }
ip6tablesw() { echo "6 $*" >> "$tmp/log"; return 1; }
z2k_gvsub_fw_stop
for family in 4 6; do
    for chain in FORWARD OUTPUT; do
        for value in googlevideo '016307796f757475626503636f6d00' '046776743103636f6d00'; do
            [ "$(grep -c "^$family -t mangle -D $chain .*$value.*--queue-num 210 --queue-bypass" "$tmp/log")" = 2 ]
        done
    done
done
echo 'PASS: cleanup of legacy DNS rules for both families'
