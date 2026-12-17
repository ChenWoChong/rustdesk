#!/bin/bash
# Launch via LaunchServices so permission belongs to this app, not the SSH host.
set -euo pipefail
read -r viewer _ sender _ <<< "$SSH_CONNECTION"
[[ "$viewer" == "$1" && "$sender" == "$2" ]] || exit 2
case "$3" in live|live5|live5rgb|live4096|session4|session4096|session5|session5rgb|session4rgb|session4096rgb) ;; *) exit 2 ;; esac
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
    --stdout "$work/out" --stderr "$work/err" --args send "$1" "$2" "$3"
cat "$work/err" >&2
cat "$work/out"
if [[ "$3" == live* ]]; then grep -q '^tx .*frames=600 ' "$work/out"; fi
