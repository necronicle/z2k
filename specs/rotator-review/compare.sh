#!/bin/sh
# Usage: sh compare.sh /path/to/p-88.21 /path/to/zapret2-z2k-fork
set -eu
suite=$(cd "$(dirname "$0")" && pwd)
candidate=$(cd "$suite/../.." && pwd)
release=$(cd "${1:?provide a p-88.21 checkout}" && pwd)
Z2K_FORK_DIR=$(cd "${2:?provide the engine fork checkout}" && pwd)
export Z2K_FORK_DIR
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
git -C "$Z2K_FORK_DIR" show v1.0.8:lua/zapret-auto.lua > "$tmp/original.lua"
REPLAY_SCRIPT=$suite/replay.lua
ORIGINAL_SOURCE=$tmp/original.lua
REPLAY_LUA=${LUA:-lua}
export REPLAY_SCRIPT ORIGINAL_SOURCE REPLAY_LUA
cat > "$tmp/run" <<'RUN'
#!/bin/sh
exec "$REPLAY_LUA" "$REPLAY_SCRIPT" "$REPLAY_MODE" "$Z2K_PROFILE_FIXTURE" "$ORIGINAL_SOURCE"
RUN
chmod +x "$tmp/run"
for REPLAY_MODE in original release candidate; do
    export REPLAY_MODE
    tree=$release
    if [ "$REPLAY_MODE" = candidate ]; then tree=$candidate; fi
    echo "$REPLAY_MODE"
    (cd "$tree" && LUA="$tmp/run" sh tests/test_profile_observation.sh)
done
