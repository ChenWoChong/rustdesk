#!/bin/bash
# The key travels over an existing, verified SSH connection, never in argv.
set -euo pipefail
host=${1:?usage: run.sh ssh-host}
[[ "$host" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.@-]*$ ]] || exit 2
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
work=$(mktemp -d)
trap 'rm -f "$work/key"; rmdir "$work"' EXIT
mkfifo "$work/key"
bin=.local/share/rustdesk-dev/thunderbolt/nv3
ssh "${ssh_opts[@]}" "$host" "~/$bin send $viewer $sender" <"$work/key" &
pid=$!
openssl rand 32 | tee "$work/key" | "$HOME/$bin" receive "$viewer" "$sender"
wait "$pid"
