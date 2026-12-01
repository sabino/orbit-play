#!/usr/bin/env bash
set -euo pipefail

tools_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$tools_dir/../.." && pwd)

if [[ $# != 1 || $1 == --help ]]; then
    printf 'Usage: %s <Chromecast IPv4 address>\n' "$0"
    [[ ${1:-} == --help ]]
    exit
fi
toolchain=${IPAD_TOOLCHAIN:?Set IPAD_TOOLCHAIN to the ARMv7 toolchain directory}
known_hosts=${IPAD_KNOWN_HOSTS:-"$HOME/.ssh/known_hosts"}
identity=${IPAD_SSH_IDENTITY:-"$HOME/.ssh/id_rsa"}
tv=$1
python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$tv"
device=${IPAD_UDID:-$(idevice_id -l)}
[[ -n $device && $device != *$'\n'* ]] || { echo 'Connect one iPad over USB.' >&2; exit 1; }
port=${IPAD_CAST_USB_PORT:-22227}

mkdir -p "$repo/build"
scratch=$(mktemp -d "$repo/build/usb-cast.XXXXXX")
export TMPDIR="$scratch"
export PATH="$toolchain/bin:$PATH"
pids=()
cleanup() {
    if (( ${#pids[@]} )); then
        kill "${pids[@]}" 2>/dev/null || true
        wait "${pids[@]}" 2>/dev/null || true
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if ! "$toolchain/bin/armv7-apple-darwin-clang" -Os -arch armv7 -miphoneos-version-min=9.0 \
        -isysroot "$toolchain/SDK/iPhoneOS10.3.sdk" "$tools_dir/cast-usb-media.c" \
        -o "$scratch/bridge" >"$scratch/build.log" 2>&1; then
    tail -20 "$scratch/build.log"
    exit 1
fi
"$toolchain/bin/ldid" -S "$scratch/bridge"
(umask 077; openssl req -x509 -newkey rsa:2048 -nodes -subj '/CN=Orbit USB Cast' -days 1 \
    -keyout "$scratch/key.pem" -out "$scratch/cert.pem" >/dev/null 2>&1)

for listener in "$port" 18009 18012; do
    [[ -z $(ss -H -ltn "sport = :$listener") ]] || { echo "Local port $listener is already in use." >&2; exit 1; }
done
iproxy -s 127.0.0.1 -u "$device" "$port:22" >/dev/null 2>&1 &
pids+=("$!")
python3 -u "$tools_dir/cast-usb-relay.py" "$tv" "$scratch/cert.pem" "$scratch/key.pem" &
pids+=("$!")
for attempt in {1..24}; do
    if [[ -n $(ss -H -ltn "sport = :$port") && -n $(ss -H -ltn 'sport = :18012') ]]; then break; fi
    sleep .15
done

connect=(ssh -p "$port" -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=yes
    -o "HostKeyAlias=${IPAD_HOST_KEY_ALIAS:-[127.0.0.1]:$port}" -o "UserKnownHostsFile=$known_hosts" -o IdentitiesOnly=yes -i "$identity")
"${connect[@]}" -o ExitOnForwardFailure=yes -N -R '127.0.0.1:8009:127.0.0.1:18009' \
    -R '127.0.0.1:18012:127.0.0.1:18012' root@127.0.0.1 &
pids+=("$!")
sleep .7
"${connect[@]}" root@127.0.0.1 '
    set -e
    file=$(mktemp /private/var/tmp/orbit-cast.XXXXXX)
    trap "rm -f -- \"$file\"" EXIT
    cat > "$file"
    chmod 700 "$file"
    "$file"
' < "$scratch/bridge"
