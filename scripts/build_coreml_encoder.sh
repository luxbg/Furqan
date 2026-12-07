#!/bin/sh
# The iPhone's Core ML encoder (int8) into vendor/coreml/ios-int8 (gitignored, ~620 MB); an iOS device build copies it
# into the app. Rebuild whenever the model or the converter changes. Needs uv, Xcode, and the model in Quran/Resources.
# Usage: scripts/build_coreml_encoder.sh [model.bin]
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODEL="${1:-$ROOT/Quran/Resources/ggml-quran-ep3-q5_1.bin}"
OUT="$ROOT/vendor/coreml/ios-int8"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
uv venv -q -p 3.12 "$T/venv"
uv pip install -q -p "$T/venv/bin/python" coremltools==9.0 numpy
"$T/venv/bin/python" "$ROOT/scripts/coreml/convert_encoder.py" "$MODEL" "$T/int8" --int8
rm -rf "$OUT"
mkdir -p "$OUT"
for p in "$T"/int8/enc*.mlpackage; do
  xcrun coremlcompiler compile "$p" "$OUT" --platform ios --deployment-target 18.0 >/dev/null
done
cp "$T/int8/pos.f16" "$OUT/"
du -sh "$OUT"
