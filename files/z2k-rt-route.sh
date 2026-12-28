#!/bin/sh
# Sourced by S96 and OpenWrt proxy.sh under the platform service lock.
# The caller supplies rt_dns bridge|fallback. Only the owner of that lock
# can change the pins or publish a sample from the current child.
RT_RUN=${RT_RUN:-/var/run}
RT_NAMES=${ZAPRET2_DIR:-/opt/zapret2}/lists/rt-domains.txt
RT_GUARD=${ZAPRET2_DIR:-/opt/zapret2}/lists/rt-bridge.txt

rt_enabled() {
    grep -q '^ENABLED=1$' "${ZAPRET2_DIR:-/opt/zapret2}/config" 2>/dev/null
}

# D2K uses equality, not a bit mask. Keep its exact value on co-installed
# routers and exempt that value in S99 as well. Else use Z2K's own mark.
rt_d2k_mark() {
    local init=/opt/etc/init.d/S99d2k mark value
    [ -x "$init" ] || return 1
    mark=$(sed -n 's/^MARK=//p' /opt/d2k/config 2>/dev/null | head -1)
    [ -n "$mark" ] || mark=$(sed -n 's/^MARK=//p' "$init" 2>/dev/null | head -1)
    case "$mark" in
        0x*|0X*) value=${mark#??}; case "$value" in ''|*[!a-fA-F0-9]*) return 1 ;; esac ;;
        ''|0*|*[!0-9]*) return 1 ;;
        *) value=$mark ;;
    esac
    case "$value" in *[!0]*) echo "$mark" ;; *) return 1 ;; esac
}

# Never rewrite user lists or the rotator database. An existing empty guard
# also tells the next supervisor to resume fallback after a restart.
rt_guard() {
    local src=/dev/null tmp
    if [ "$1" = bridge ]; then
        [ -s "$RT_NAMES" ] || return 1
        src=$RT_NAMES
    fi
    cmp -s "$src" "$RT_GUARD" 2>/dev/null && return 0
    tmp=$(mktemp "$RT_GUARD.XXXXXX") || return 1
    if cat "$src" > "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$RT_GUARD"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

rt_switch() {
    # Publish the policy before the first changed DNS answer in either
    # direction. ndmc removes the pins one at a time, not atomically.
    if [ "$1" = bridge ]; then
        rt_guard bridge || return 1
        # An explicit stop can arrive while the router is saving its config.
        rt_enabled && rt_dns bridge && rt_enabled && return 0
        rt_guard fallback && rt_dns fallback
        return 1
    fi
    rt_guard fallback && rt_dns fallback
}

# When only the listener stops, the running engine must take over. A full
# service stop keeps the previous selection for the next explicit start.
rt_release() {
    if rt_enabled; then rt_switch fallback; else rt_dns fallback; fi
}

rt_status() {
    local tmp
    tmp=$(mktemp "$RT_RUN/z2k-rt.status.XXXXXX") || return 1
    if printf '%s %s %s %s %s\n' "$1" "$2" "$3" "$4" "$(date +%s)" > "$tmp" &&
       mv -f "$tmp" "$RT_RUN/z2k-rt.status"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

rt_restore() {
    local mode=bridge
    [ ! -f "$RT_GUARD" ] || [ -s "$RT_GUARD" ] || mode=fallback
    if ! rt_enabled; then mode=fallback; fi
    rt_switch "$mode"
}

rt_sample() {
    local pid=$1 action=$2 path=$3 live=$4 total=$5 current=bridge previous=
    [ "$pid" = "$(cat "$RT_RUN/z2k-rt.child" 2>/dev/null)" ] &&
        kill -0 "$pid" 2>/dev/null && rt_enabled || return 1
    [ -s "$RT_GUARD" ] || current=fallback
    case "$action" in
        hold) action=$current ;;
        bridge|fallback) ;;
        *) return 1 ;;
    esac
    if [ -f "$RT_RUN/z2k-rt.status" ]; then
        read -r _ previous _ < "$RT_RUN/z2k-rt.status" || previous=error
    fi
    if [ "$action" != "$current" ] || [ "$previous" = error ]; then
        if ! rt_switch "$action"; then
            # Roll back a partial withdrawal only for a live worker. A
            # service stop or a dead listener must never recreate pins.
            if [ "$action" = fallback ] && [ "$current" = bridge ] &&
               kill -0 "$pid" 2>/dev/null && rt_enabled; then
                rt_switch bridge || :
            fi
            rt_status "$pid" error "$live" "$total"
            return 1
        fi
    fi
    # The latest requested route is not necessarily in effect during the
    # three-round confirmation window. Only report the applied path.
    if [ "$action" = fallback ]; then path=fallback; fi
    rt_status "$pid" "$path" "$live" "$total"
}
