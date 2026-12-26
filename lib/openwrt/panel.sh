#!/bin/sh /etc/rc.common
USE_PROCD=1
START=97
STOP=10
start_service() {
    local root=/opt/zapret2 addr port
    addr=$(ubus call network.interface.lan status 2>/dev/null | jsonfilter -e '@["ipv4-address"][0].address' 2>/dev/null)
    case "$addr" in
        192.168.*|10.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) ;;
        *) addr=127.0.0.1 ;;
    esac
    port=$(cat "$root/webpanel/port")
    case "$port" in ''|*[!0-9]*) return 1 ;; esac
    [ "$port" -ge 1024 ] && [ "$port" -le 65535 ] || return 1
    [ -s "$root/webpanel/httpd.conf" ] || return 1
    echo "$addr" > "$root/webpanel/bind"
    local conf="$root/webpanel/lighttpd.conf"
    mkdir -p /tmp/z2k-log
    sed -e "s|@WWW_DIR@|$root/www|g" -e "s|@PORT@|$port|g" -e "s|@BIND@|$addr|g" \
        -e '/@IPV6_SOCKET@/d' -e '/dir-listing\./d' -e '/"mod_dirlisting"/d' \
        -e 's/"mod_cgi"/"mod_auth", "mod_authn_file", "mod_cgi"/' "$conf.in" > "$conf.new" || return 1
    cat >> "$conf.new" <<'CONFIG'

server.upload-dirs = ( "/tmp" )
auth.backend = "plain"
auth.backend.plain.userfile = "/opt/zapret2/webpanel/httpd.conf"
auth.require = ( "/" => ( "method" => "basic", "realm" => "Z2K", "require" => "valid-user" ) )
CONFIG
    /usr/sbin/lighttpd -tt -f "$conf.new" || return 1
    mv "$conf.new" "$conf" || return 1
    procd_open_instance http
    procd_set_param command /usr/sbin/lighttpd -D -f "$conf"
    # procd сравнивает параметры экземпляра при reload и перечитывает файл.
    procd_set_param file "$conf" "$root/webpanel/httpd.conf"
    procd_set_param respawn 3600 5 3
    procd_set_param stderr 1
    procd_close_instance
}
