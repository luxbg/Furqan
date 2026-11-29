#!/bin/sh
# Builds whisper.cpp (Metal, static, arm64) into vendor/whisper/{include,lib}.
# Usage: scripts/build_whisper.sh [path/to/whisper.cpp]
set -e
# Default: the patched tree with the streaming APIs: whisper.cpp 0c7be69 + scripts/whisper.cpp-streaming.patch (newer than
# careless-whisper-quran/cpp's copy: shared-weights stream states).
SRC="${1:-$HOME/Work/careless-whisper-quran/whisper.cpp}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/vendor/whisper"
B="$(mktemp -d)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

cmake -S "$SRC" -B "$B" -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DGGML_BLAS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_OSX_ARCHITECTURES=arm64 -DGGML_NATIVE=OFF
cmake --build "$B" -j8 --target whisper

mkdir -p "$OUT/include" "$OUT/lib"
cp "$SRC/include/whisper.h" "$OUT/include/"
for h in ggml ggml-cpu ggml-backend ggml-alloc gguf; do cp "$SRC/ggml/include/$h.h" "$OUT/include/"; done
cat > "$OUT/include/module.modulemap" <<'MM'
module CWhisper {
    header "whisper.h"
    link "c++"
    link framework "Accelerate"
    link framework "Metal"
    link framework "Foundation"
    export *
}
MM
libtool -static -o "$OUT/lib/libwhisper-all.a" \
  "$B/src/libwhisper.a" "$B/ggml/src/libggml.a" "$B/ggml/src/libggml-base.a" \
  "$B/ggml/src/libggml-cpu.a" "$B/ggml/src/ggml-metal/libggml-metal.a"
rm -rf "$B"
