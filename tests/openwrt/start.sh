#!/bin/sh
set -e
mkdir -p /var/run/ubus /var/lock /tmp/empty /tmp/.uci /usr/local/bin
mv /usr/bin/curl /usr/bin/curl-real
cp /fixture/transport.sh /usr/bin/curl
chmod +x /usr/bin/curl
echo 1 >/tmp/version
ubusd >/tmp/ubusd.log 2>&1 &
sleep 1
# procd 24.10 ещё не понимает -I и -R.
mv /etc/rc.d /tmp/rc.d-stock
mkdir -p /etc/rc.d
procd -S >/tmp/procd.log 2>&1 &
ip link set lo up
ip route add default dev lo
sleep 1
ubus list service
