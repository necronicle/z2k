#!/bin/sh
set -e
cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
. ./common/ipt.sh
eval "$(sed -n '/^z2k_wan_queue()/,/^}/p; /^fw_nfqws_[a-z]*[46]()/,/^}/p' files/S99zapret2.new)"
get_wan_ifaces4() { echo wan4; }
get_wan_ifaces6() { echo wan6; }
export QNUM=200
ipt_port_ipset() { :; }
ipset() { :; }
_fw_nfqws_post4() { echo "4 out $2"; }
_fw_nfqws_post6() { echo "6 out $2"; }
_fw_nfqws_pre4() { echo "4 in $2"; }
_fw_nfqws_pre6() { echo "6 in $2"; }
rules() {
    export NFQWS2_PORTS_UDP="$3"
    ipt_do_nfqws_in_out "$1" "$2" "$3" 8 1 zport
    ipt_do_nfqws_in_out "$1" "$2" "$3" 8 0 zport
}
voice=$(sed -n 's/^Z2K_VOICE_PORTS="\(.*\)"/\1/p' lib/config_official.sh)
test -n "$voice"
ports="443,$voice"
active=$(rules 1 udp "$ports")
test "$active" = "$(rules 0 udp "$ports")"
for family in 4 6; do
    echo "$active" | grep "^$family in " | grep -F 'zport_udp src' | grep -F -- '--connbytes-dir=reply' | grep -F -- '! --dports 4500,19132:19133'
    echo "$active" | grep "^$family out " | grep -F 'zport_udp dst' | grep -F -- '--connbytes-dir=original' | grep -F -- '! --sports 4500,19132:19133'
done
test "$(echo "$active" | grep -Eo -- '--(s|d)port' | wc -l)" -eq 4
tcp=$(rules 1 tcp "$ports")
test "$(echo "$tcp" | wc -l)" -eq 4
case "$tcp" in *4500*|*19132*) exit 1;; esac
test "$(rules 1 udp 443)" = "$(rules 0 udp 443)"
for plain in "$(rules 1 udp 443)" "$(Z2K_CATEGORY_DISCORD_VOICE=0 rules 1 udp "$ports")"; do
    test "$(echo "$plain" | wc -l)" -eq 4
    for family in 4 6; do
        echo "$plain" | grep "^$family in " | grep -F -- '! --dport 4500'
        echo "$plain" | grep "^$family out " | grep -F -- '! --sport 4500'
    done
    case "$plain" in *19132*) exit 1;; esac
done
echo 'PASS: 4500 and Bedrock UDP local ports, both directions and families'
