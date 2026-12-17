#!/bin/bash
# Launch via LaunchServices so permission belongs to this app, not the SSH host.
set -euo pipefail
work=$(mktemp -d)
cleanup() {
    rm -f "$work/key" "$work/out" "$work/err"
    rmdir "$work"
}
trap cleanup EXIT
mkfifo "$work/key"
# Keep both ends open across the LaunchServices handoff.
exec 3<>"$work/key"
cat >&3
touch "$work/out" "$work/err"
open -n -W "$(dirname "$0")/RustDesk NV12.app" --stdin "$work/key" \
    --stdout "$work/out" --stderr "$work/err" --args send "$1" "$2" live
cat "$work/err" >&2
cat "$work/out"
grep -q '^tx .*frames=600 ' "$work/out"
