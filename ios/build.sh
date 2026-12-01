#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
toolchain=${IPAD_TOOLCHAIN:?Set IPAD_TOOLCHAIN to the ARMv7 toolchain directory containing bin and SDK}
out=${1:-"$root/build/ios"}
mkdir -p "$out"/{tmp,XboxCloud.app}
out=$(cd "$out" && pwd)
export TMPDIR="$out/tmp"
export PATH="$toolchain/bin:$PATH"
cxx=$toolchain/bin/armv7-apple-darwin-clang++
sdk9=$toolchain/SDK/iPhoneOS9.3.sdk
sdk10=$toolchain/SDK/iPhoneOS10.3.sdk
target=(-arch armv7 -miphoneos-version-min=9.0)
flags=("${target[@]}" -Os -std=c++17 -DGNX_IOS -D_LIBCPP_DISABLE_AVAILABILITY
       -isysroot "$sdk9" -isystem "$sdk10/usr/include/c++/v1")
deps=${IPAD_XCLOUD_DEPS:-"$root/build/ios-deps/install"}
flags+=(-I "$deps/include")
objects=()
for source in "$root"/src/core/{auth,catalog,session,xcloud_protocol}.cpp "$root"/src/switch/stream/{engine,video_jitter,audio_jitter}.cpp \
              "$root"/ios/*.mm; do
    object="$out/$(basename "${source%.*}").o"
    objects+=("$object")
    if [[ ! -f $object || $source -nt $object ]] ||
        [[ -n $(find "$root/src/core" "$root/src/switch/stream" "$root/ios" -name '*.hpp' -newer "$object" -print -quit) ]]; then
        arc=()
        [[ $source != *.mm ]] || arc=(-fobjc-arc)
        "$cxx" "${flags[@]}" "${arc[@]}" -c "$source" -o "$object"
    fi
done
app="$out/XboxCloud.app"
"$cxx" "${target[@]}" -isysroot "$sdk10" -Wl,-segalign,0x4000 "${objects[@]}" \
    -lc++ -lc++abi -L"$deps/lib" -lpeer -lsrtp2 -lusrsctp -lmbedtls -lmbedx509 -lmbedcrypto -lopus \
    -framework Foundation -framework UIKit -framework Security -framework CoreFoundation \
    -framework QuartzCore -framework AVFoundation -framework CoreMedia -framework AudioToolbox \
    -framework GameController -o "$app/XboxCloud"
install -m 0644 "$root/ios/Info.plist" "$app/Info.plist"
install -m 0644 "$root/ios/assets/OrbitStrings.plist" "$app/"
install -m 0644 "$root/ios/assets/Orbit76.png" "$root/ios/assets/Orbit76@2x.png" "$app/"
"$toolchain/bin/ldid" -S"$root/ios/entitlements.plist" "$app/XboxCloud"
file "$app/XboxCloud"
