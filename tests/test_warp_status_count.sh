#!/bin/sh
# WARP status preserves its counts across ipset versions and skips member dumps when possible.
set -e

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"

export IPSET_CALLS="$work/calls" IPSET_HEADERS="$work/headers" IPSET_NAMES="$work/names"
export Z2K_STUB_PATH="$work/bin" ZAPRET2_DIR="$work"
export WARP_STATUS="$work/status.json" WARP_DOMAIN_STATUS="$work/domain-status.json"
export WARP_BIN="$work/warpd" WARP_DEVICE="$work/device.json" WARP_IP6TABLES=false
export WARP_IPSET=warp_destination WARP_IPSET_SRC=warp_source GAME_WARP_ENABLED_OVERRIDE=0

cat > "$work/bin/ipset" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$IPSET_CALLS"
case "$*" in
    'list -t')
        cat "$IPSET_HEADERS"
        exit "${IPSET_HEADER_RC:-0}"
        ;;
    'list -n') cat "$IPSET_NAMES" ;;
    'list warp_destination') printf 'Members:\n192.0.2.0/24\n\n198.51.100.1\n' ;;
    'list warp_source') printf 'Members:\n192.168.1.10\n' ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$work/bin/ipset"

check_status() {
    : > "$IPSET_CALLS"
    status=$(sh "$repo/files/z2k-warp.sh" status)
    case " $status " in
        *" entries=$2 devices=$3 "*) ;;
        *) printf '[FAIL] %s expected entries=%s devices=%s, got %s\n' "$1" "$2" "$3" "$status" >&2; exit 1 ;;
    esac
    calls=$(cat "$IPSET_CALLS")
    if [ "$calls" != "$4" ]; then
        printf '[FAIL] %s expected ipset calls\n%s\ngot\n%s\n' "$1" "$4" "$calls" >&2
        exit 1
    fi
    printf '[PASS] %s\n' "$1"
}

cat > "$IPSET_HEADERS" <<'EOF'
Name: warp_source
Number of entries: 3

Name: warp_destination
Number of entries: 23456

Name: warp_destination_new
Number of entries: 5
EOF
check_status 'Modern headers with custom set names' 23456 3 'list -t'

printf 'Name: warp_destination\nNumber of entries: 0\n' > "$IPSET_HEADERS"
check_status 'Empty destination and missing source' 0 0 'list -t'

: > "$IPSET_HEADERS"
: > "$IPSET_NAMES"
check_status 'No sets in the kernel' 0 0 'list -t
list -n'

printf 'Name: warp_source\nNumber of entries: 9\nName: warp_destination\n' > "$IPSET_HEADERS"
check_status 'Legacy header lacks a count' 2 9 'list -t
list warp_destination'

printf 'Name: warp_source\nNumber of entries: 7?\nName: warp_destination\nNumber of entries: 0\n' > "$IPSET_HEADERS"
check_status 'Malformed count affects only its own set' 0 1 'list -t
list warp_source'

fallback_calls='list -t
list warp_destination
list warp_source'
printf 'Name: warp_destination\nNumber of entries: 456\n' > "$IPSET_HEADERS"
(IPSET_HEADER_RC=1 check_status 'Failed header command discards partial output' 2 1 "$fallback_calls")

printf 'Unrecognized headers\n' > "$IPSET_HEADERS"
check_status 'Unrecognized header response' 2 1 "$fallback_calls"

: > "$IPSET_HEADERS"
printf 'warp_destination\nwarp_source\n' > "$IPSET_NAMES"
check_status 'Successful empty header response with existing sets' 2 1 'list -t
list -n
list warp_destination
list warp_source'
