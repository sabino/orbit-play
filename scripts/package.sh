#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
app=$(realpath "${1:?Usage: package.sh APP_DIRECTORY OUTPUT_DIRECTORY}")
out=$(realpath -m "${2:?Specify an output directory}")
version=$(python3 - "$app/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as f:
    info = plistlib.load(f)
assert info['CFBundleIdentifier'] == 'pro.sabino.xcloud-ipad'
assert info['CFBundleExecutable'] == 'XboxCloud'
print(info['CFBundleShortVersionString'])
PY
)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
mkdir -p -- "$out"
stage=$(mktemp -d "$out/package.XXXXXX")
export TMPDIR="$stage"
trap 'rm -rf -- "$stage"' EXIT

deb_root=$stage/deb
app_root=$deb_root/Applications/XboxCloud.app
lic_root=$deb_root/usr/share/doc/pro.sabino.xcloud-ipad
install -d -m 0755 "$deb_root/DEBIAN" "$app_root" "$lic_root/licenses" "$stage/ipa/Payload/XboxCloud.app"
install -m 0755 "$app/XboxCloud" "$app_root/XboxCloud"
install -m 0644 "$app/"{Info.plist,OrbitStrings.plist,Orbit76.png,Orbit76@2x.png} "$app_root/"
install -m 0644 "$root/LICENSE" "$lic_root/copyright"
install -m 0644 "$root/packaging/licenses/"*.txt "$lic_root/licenses/"
install -m 0755 "$root/packaging/"{postinst,postrm} "$deb_root/DEBIAN/"
cat > "$deb_root/DEBIAN/control" <<CONTROL
Package: pro.sabino.xcloud-ipad
Name: Orbit Play
Version: $version
Architecture: iphoneos-arm
Maintainer: Sabino Software
Section: Games
Depends: firmware (>= 9.0), uikittools
Description: Open source Xbox Cloud Gaming client for 32-bit iPads.
 Uses a signed-in Xbox account and an eligible cloud game. Built for rootful iOS 9.
Homepage: https://sabino.pro/orbit-play/
Depiction: https://sabino.pro/orbit-play/
CONTROL
dpkg-deb --root-owner-group -Zgzip -z9 --build "$deb_root" "$out/orbit-play_${version}_iphoneos-arm.deb"

# This archive is an input for personal Apple signing. Strip jailbreak entitlements.
ldid_bin=${IPAD_TOOLCHAIN:?Set IPAD_TOOLCHAIN}/bin/ldid
ipa_app=$stage/ipa/Payload/XboxCloud.app
cp -R "$app_root/." "$ipa_app/"
"$ldid_bin" -r "$ipa_app/XboxCloud"
ipa=$out/orbit-play_${version}_armv7-unsigned.ipa
rm -f -- "$ipa"
(cd "$stage/ipa" && zip -qrX "$ipa" Payload)
