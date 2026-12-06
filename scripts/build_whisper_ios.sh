#!/bin/sh
# Build device and simulator archives against the same patched source as the Mac.
# Usage: scripts/build_whisper_ios.sh [path/to/whisper.cpp checkout]
set -e
BASE=0c7be696371069e0baa2515ed7aa08d5a5473aa6
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/vendor/whisper"
B="$(mktemp -d)"
SRC="$(mktemp -d)"
trap 'rm -rf "$B" "$SRC"' EXIT
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [ -n "$1" ]; then
  git -C "$1" cat-file -e "$BASE^{commit}" 2>/dev/null || { echo "$1 has no commit $BASE" >&2; exit 1; }
  git -C "$1" archive "$BASE" | tar -x -C "$SRC"
else
  git clone -q https://github.com/ggml-org/whisper.cpp "$SRC"
  git -C "$SRC" checkout -q "$BASE"
fi
(cd "$SRC" && git apply "$ROOT/scripts/whisper.cpp-streaming.patch")

for sdk in iphoneos iphonesimulator; do
  archs=arm64
  if [ "$sdk" = iphonesimulator ]; then archs="arm64 x86_64"; fi
  set --
  for arch in $archs; do
    build="$B/$sdk-$arch"
    cmake -S "$SRC" -B "$build" -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR="$arch" -DCMAKE_OSX_SYSROOT="$sdk" \
      -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_OSX_ARCHITECTURES="$arch" \
      -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_NATIVE=OFF \
      -DGGML_BLAS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF \
      -DWHISPER_BUILD_SERVER=OFF -DCMAKE_BUILD_TYPE=Release
    cmake --build "$build" -j8 --target whisper
    slice="$build/libwhisper-all.a"
    xcrun libtool -static -o "$slice" \
      "$build/src/libwhisper.a" "$build/ggml/src/libggml.a" "$build/ggml/src/libggml-base.a" \
      "$build/ggml/src/libggml-cpu.a" "$build/ggml/src/ggml-metal/libggml-metal.a"
    set -- "$@" "$slice"
  done
  lib="$OUT/ios-$sdk/lib"
  mkdir -p "$lib"
  xcrun lipo -create "$@" -output "$B/$sdk.a"
  cp "$B/$sdk.a" "$lib/libwhisper-all.a"
done
