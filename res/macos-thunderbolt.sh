#!/bin/sh
# Start a separate viewer process with a session-only preset.
set -eu
if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
    echo "Usage: $0 /path/to/RustDesk.app peer-ipv4 [50|100|150|200]" >&2
    exit 2
fi
case "${3-50}" in
    50|100|150|200) export RUSTDESK_THUNDERBOLT_MBPS="${3-50}" ;;
    *) echo "Expected a 4K HEVC target of 50, 100, 150 or 200 Mbps" >&2; exit 2 ;;
esac
if ! printf '%s\n' "$2" | awk -F. '
    NF != 4 {exit 1}
    {for (i=1; i<=4; i++) if ($i !~ /^(0|[1-9][0-9]?[0-9]?)$/ || $i+0>255) exit 1}
    END {if (NR != 1) exit 1}'; then
    echo "Expected a numeric IPv4 address" >&2
    exit 2
fi
bridge=$(/usr/sbin/networksetup -listallhardwareports | awk '
    /^Hardware Port: Thunderbolt Bridge$/ {getline; print $2; exit}')
device=$(/sbin/route -n get -inet "$2" | awk '/interface:/ {print $2; exit}')
if [ -z "$bridge" ] || [ "$device" != "$bridge" ]; then
    echo "The destination does not use Thunderbolt Bridge" >&2
    exit 1
fi
export RUSTDESK_THUNDERBOLT_PEER="$2"
exec "$1/Contents/MacOS/RustDesk" --connect "$2"
