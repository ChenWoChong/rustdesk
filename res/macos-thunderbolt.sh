#!/bin/sh
# Start a separate viewer process with a session-only preset.
set -eu
if [ "$#" != 2 ]; then
    echo "Usage: $0 /path/to/RustDesk.app peer-ipv4" >&2
    exit 2
fi
case "$2" in
    ''|*[!0-9.]*) echo "Expected a numeric IPv4 address" >&2; exit 2 ;;
esac
bridge=$(/usr/sbin/networksetup -listallhardwareports | awk '
    /^Hardware Port: Thunderbolt Bridge$/ {getline; print $2; exit}')
device=$(/sbin/route -n get -inet "$2" | awk '/interface:/ {print $2; exit}')
if [ -z "$bridge" ] || [ "$device" != "$bridge" ]; then
    echo "The destination does not use Thunderbolt Bridge" >&2
    exit 1
fi
export RUSTDESK_THUNDERBOLT_PEER="$2"
exec "$1/Contents/MacOS/RustDesk" --connect "$2"
