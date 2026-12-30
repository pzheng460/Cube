#!/bin/sh
# This launcher always execs our previously instrumented test binary. There is
# no system installation and only this one process loads the placement module.
set -eu
base=$(cd "$(dirname "$0")" && pwd)
: "${CUBE_PROBE_FILE:?Set CUBE_PROBE_FILE to the absolute CSV path}"
if [ "$#" -lt 4 ] || [ "$1" != "--config-file" ] || [ "$3" != "-e" ]; then
    echo 'Expected --config-file /path/to/solid.toml -e /absolute/child [args...]' >&2
    exit 64
fi
export HOME="$base/home" XDG_CONFIG_HOME="$base/home/config" XDG_CACHE_HOME="$base/home/cache"
export FULL_GRID=1
export DYLD_INSERT_LIBRARIES="$base/placement.dylib"
exec "$base/probe/alacritty" "$@"
