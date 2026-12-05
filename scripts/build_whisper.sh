#!/bin/sh
# Builds whisper.cpp (Metal, static, arm64) into vendor/whisper/{include,lib}.
# Usage: scripts/build_whisper.sh [path/to/whisper.cpp checkout]
# Source: upstream whisper.cpp at commit 0c7be696 (https://github.com/ggml-org/whisper.cpp) + scripts/whisper.cpp-streaming.patch.
# The patch is applied to a fresh copy of 0c7be69 (exported from the given checkout, else cloned), never to a working tree,
# so local edits or an earlier patch can't leak in. vendor/whisper/lib is gitignored: every checkout and worktree needs
# its own run (or a copy of the .a) whenever the patch changes.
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

cmake -S "$SRC" -B "$B" -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DGGML_BLAS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_OSX_ARCHITECTURES=arm64 -DGGML_NATIVE=OFF
cmake --build "$B" -j8 --target whisper

if [ -L "$OUT/lib" ]; then
  rm "$OUT/lib"
fi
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
