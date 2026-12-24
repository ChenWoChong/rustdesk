#!/bin/bash
# The key travels over an existing, verified SSH connection, never in argv.
set -euo pipefail
host=${1:?usage: run.sh ssh-host}
mode=${2:-bench}
case "$mode" in bench|bench4|display|display4|live|live5|live5rgb|live4096|resize|verify|connect) ;; *) exit 2 ;; esac
[[ "$host" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.@-]*$ ]] || exit 2
bin=.local/share/rustdesk-dev/thunderbolt/nv5/nv3
receiver="$HOME/$bin"
if [[ "$mode" != connect && $# -gt 2 ]]; then
    [[ $# == 4 && "$3" == --receiver && "$4" == /* && -f "$4" && -x "$4" ]] || exit 2
    receiver=$4
fi
ssh_opts=(-T -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=5)
read -r viewer _ sender _ < <(ssh "${ssh_opts[@]}" "$host" 'echo "$SSH_CONNECTION"' | tail -1)
for ip in "$viewer" "$sender"; do
    [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
done
bridge=$(/usr/sbin/networksetup -listallhardwareports | awk '/^Hardware Port: Thunderbolt Bridge$/ {getline;print $2;exit}')
dev=$(/sbin/route -n get -inet "$sender"|awk '/interface:/ {print $2;exit}')
[[ -n "$bridge" && "$dev" == "$bridge" && "$(ipconfig getifaddr "$dev")" == "$viewer" ]] || {
    echo "SSH must use the Thunderbolt Bridge IPv4 route" >&2
    exit 2
}
if [[ "$mode" == connect ]]; then
    export RUSTDESK_NV12_SSH="$host" RUSTDESK_NV12_LOCAL="$viewer"
    export RUSTDESK_NV12_RGB="${RUSTDESK_NV12_RGB:-0}"
    export RUSTDESK_NV12_FULLSCREEN="${RUSTDESK_NV12_FULLSCREEN:-1}"
    exec "$(dirname "$0")/../macos-thunderbolt.sh" "${3:?provide the NV12-enabled RustDesk.app path}" "$sender" 100
fi
work=$(mktemp -d)
trap 'rm -f "$work/key"; rmdir "$work"' EXIT
mkfifo "$work/key"
remote="~/$bin send $viewer $sender $mode"
if [[ "$mode" == live* ]]; then
    remote="~/${bin%/*}/send-live.sh $viewer $sender $mode"
fi
ssh "${ssh_opts[@]}" "$host" "$remote" <"$work/key" &
pid=$!
rc=0
openssl rand 32 | tee "$work/key" | "$receiver" receive "$viewer" "$sender" "$mode" || rc=$?
wait "$pid" || rc=$?
exit "$rc"
