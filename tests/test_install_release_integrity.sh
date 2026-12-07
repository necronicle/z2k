#!/bin/sh
# Run the installer functions with a local transport and a disposable router.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
extract() { awk -v name="$1" '$0 ~ "^"name"\\(\\)" {p=1} p {print} p && /^[})]$/ {exit}' "$2"; }
eval "$(extract _z2k_manifest_sha "$root/z2k.sh")"
eval "$(extract z2k_fetch_manifest_hashes "$root/z2k.sh")"
eval "$(extract z2k_verify_install_release "$root/lib/install.sh")"
eval "$(extract z2k_sha256_file "$root/lib/utils.sh")"
eval "$(extract webpanel_refresh_source "$root/lib/webpanel.sh")"
eval "$(extract au_manifest_pairs "$root/lib/auto_update.sh")"
eval "$(extract au_manifest_current "$root/lib/auto_update.sh")"
print_info() { :; }
print_error() { printf '%s\n' "$*" >&2; }
WORK_DIR="$tmp/cache"
ZAPRET2_DIR="$tmp/router"
INIT_SCRIPT="$tmp/S99"
MODULES="install"
GITHUB_RAW=https://raw.githubusercontent.com/necronicle/z2k/z2k-enhanced
mkdir -p "$ZAPRET2_DIR/lib" "$ZAPRET2_DIR/lua" "$tmp/repo" "$WORK_DIR"
# Model a release and its map without relying on the checkout's release number.
manifest="$tmp/repo/release.json"
(
    printf '{\n  "current": "p-88.29",\n  "install_map": {\n'
    printf '  "webpanel/cgi/actions.sh": ["/opt/zapret2/webpanel/cgi/actions.sh"]\n  },\n'
    printf '  "files_sha256": {\n'
    sep=""
    for path in z2k.sh strats_new2.txt quic_strats.ini files/S99zapret2.new files/lua/z2k-modern-core.lua files/lua/z2k-state-persist.lua lib/install.sh webpanel/cgi/actions.sh; do
        printf '%s  "%s": "%s"' "$sep" "$path" "$(z2k_sha256_file "$root/$path")"
        sep=',
'
        case "$path" in
            files/S99zapret2.new) cp "$root/$path" "$INIT_SCRIPT" ;;
            files/lua/*) cp "$root/$path" "$ZAPRET2_DIR/lua/" ;;
            webpanel/*) ;;
            *) cp "$root/$path" "$ZAPRET2_DIR/$path" ;;
        esac
    done
    printf '\n  }\n}\n'
) > "$manifest"
z2k_fetch() {
    case "$1" in
        */UPDATES.json) cp "$tmp/repo/release.json" "$2" ;;
        */p-88.29/webpanel/cgi/actions.sh) cp "$root/webpanel/cgi/actions.sh" "$2" ;;
        *) return 1 ;;
    esac
}
z2k_fetch_manifest_hashes
[ "${GITHUB_RAW##*/}" = p-88.29 ]
z2k_verify_install_release
printf '[PASS] clean install selects the tag and validates the installed tree\n'
echo stale > "$ZAPRET2_DIR/lua/z2k-modern-core.lua"
if z2k_verify_install_release; then exit 1; fi
echo '[PASS] stale rotator fails verification'
echo p-88.29 > "$ZAPRET2_DIR/.z2k-installed-tag"
mkdir -p "$tmp/panel/cgi"
echo stale > "$tmp/panel/cgi/actions.sh"
webpanel_refresh_source "$tmp/panel"
cmp "$root/webpanel/cgi/actions.sh" "$tmp/panel/cgi/actions.sh"
echo '[PASS] menu repairs a stale local panel from the installed tag'
Z2K_AU_TARGET_TAG=p-88.30
if z2k_fetch_manifest_hashes; then exit 1; fi
echo '[PASS] mismatched requested release is rejected'
