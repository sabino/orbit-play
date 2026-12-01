#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
out=${1:-"$root/build/ios-deps"}
mkdir -p "$out/tmp"
out=$(cd "$out" && pwd)
export TMPDIR="$out/tmp"
toolchain=${IPAD_TOOLCHAIN:?Set IPAD_TOOLCHAIN to the ARMv7 toolchain directory containing bin and SDK}
export PATH="$toolchain/bin:$PATH"
sdk=$toolchain/SDK/iPhoneOS10.3.sdk
peer=$out/libpeer
opus=$out/opus
if [[ -n ${ORBIT_DEPS_SOURCE:-} ]]; then
    test -f "$ORBIT_DEPS_SOURCE/libpeer/CMakeLists.txt"
    test -f "$ORBIT_DEPS_SOURCE/opus/CMakeLists.txt"
    if [[ ! -d $peer ]]; then cp -R "$ORBIT_DEPS_SOURCE/libpeer" "$peer"; fi
    if [[ ! -d $opus ]]; then cp -R "$ORBIT_DEPS_SOURCE/opus" "$opus"; fi
elif [[ ! -e $peer/.git ]]; then
    mkdir -p "$peer"
    git -C "$peer" init -q
    git -C "$peer" remote add origin https://github.com/sepfy/libpeer.git
fi
if [[ -z ${ORBIT_DEPS_SOURCE:-} ]]; then
    if ! git -C "$peer" rev-parse HEAD >/dev/null 2>&1; then
        git -C "$peer" fetch --depth 1 origin 9319aa434cb9e893faed0293ba9d2a21eca59c8b
        git -C "$peer" checkout --detach FETCH_HEAD
    fi
    test "$(git -C "$peer" rev-parse HEAD)" = 9319aa434cb9e893faed0293ba9d2a21eca59c8b
    git -C "$peer" submodule update --init --depth 1 third_party/{mbedtls,libsrtp,usrsctp}
    if [[ ! -e $opus/.git ]]; then
        git clone --depth 1 --branch v1.5.2 https://github.com/xiph/opus.git "$opus"
    fi
    test "$(git -C "$opus" rev-parse HEAD)" = ddbe48383984d56acd9e1ab6a090c54ca6b735a6
fi
export GIT_CEILING_DIRECTORIES="$out"
patch="$root/deps/patches/libpeer-switch.patch"
if (cd "$peer" && git apply --check --exclude='third_party/*' "$patch") 2>/dev/null; then
    (cd "$peer" && git apply --exclude='third_party/*' "$patch")
else
    (cd "$peer" && git apply --reverse --check --exclude='third_party/*' "$patch")
fi
unset GIT_CEILING_DIRECTORIES

# Keep mbedTLS's POSIX entropy source on iOS. The Switch entropy shim is
# platform-specific. The WebRTC SRTP extension is the only config change.
sed -i 's@^//#define MBEDTLS_SSL_DTLS_SRTP$@#define MBEDTLS_SSL_DTLS_SRTP@'     "$peer/third_party/mbedtls/include/mbedtls/mbedtls_config.h"
cat > "$out/toolchain.cmake" <<TOOLCHAIN
set(CMAKE_SYSTEM_NAME Darwin)
set(CMAKE_SYSTEM_PROCESSOR armv7)
set(CMAKE_C_COMPILER "$toolchain/bin/armv7-apple-darwin-clang")
set(CMAKE_CXX_COMPILER "$toolchain/bin/armv7-apple-darwin-clang++")
set(CMAKE_AR "$toolchain/bin/armv7-apple-darwin-ar")
set(CMAKE_RANLIB "$toolchain/bin/armv7-apple-darwin-ranlib")
set(CMAKE_C_FLAGS_INIT "-arch armv7 -miphoneos-version-min=9.0 -isysroot $sdk")
set(CMAKE_CXX_FLAGS_INIT "-arch armv7 -miphoneos-version-min=9.0 -isysroot $sdk")
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
TOOLCHAIN
prefix=$out/install
build() {
    local name=$1 source=$2
    shift 2
    cmake -S "$source" -B "$out/obj/$name" \
        -DCMAKE_TOOLCHAIN_FILE="$out/toolchain.cmake" -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_PREFIX_PATH="$prefix" \
        -DBUILD_SHARED_LIBS=OFF "$@"
    cmake --build "$out/obj/$name" -j "${IPAD_BUILD_JOBS:-4}"
    cmake --install "$out/obj/$name"
}
build mbedtls "$peer/third_party/mbedtls" -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF -DMBEDTLS_FATAL_WARNINGS=OFF -DGEN_FILES=OFF
build usrsctp "$peer/third_party/usrsctp" -Dsctp_werror=OFF -Dsctp_build_programs=OFF -Dsctp_debug=OFF
build srtp "$peer/third_party/libsrtp" -DENABLE_MBEDTLS=ON -DMBEDTLS_ROOT_DIR="$prefix" -DTEST_APPS=OFF
build peer "$peer" -DCMAKE_C_FLAGS="-arch armv7 -miphoneos-version-min=9.0 -isysroot $sdk -I$prefix/include -DLOG_LEVEL=0"
build opus "$opus" -DOPUS_BUILD_TESTING=OFF -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_FIXED_POINT=ON
