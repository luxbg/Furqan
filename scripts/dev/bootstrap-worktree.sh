#!/bin/sh
# The required model matches CausalWhisper.bundledURL.
set -eu

fail() {
    printf 'bootstrap-worktree: %s\n' "$*" >&2
    exit 1
}

worktree=$(git rev-parse --show-toplevel)
common_dir=$(git rev-parse --git-common-dir)
main=$(CDPATH= cd -P "$common_dir/.." && pwd -P)
worktree=$(CDPATH= cd -P "$worktree" && pwd -P)

resources=Quran/Resources
model=$resources/ggml-quran-ep3-q5_1.bin
library=vendor/whisper/lib
archive=$library/libwhisper-all.a

for asset in "$model" "$archive"; do
    [ -f "$main/$asset" ] || fail "missing required file in the main checkout: $main/$asset"
done

if [ "$worktree" = "$main" ]; then
    echo "bootstrap-worktree: this is the main checkout; nothing was linked."
    exit 0
fi

link_asset() {
    if [ -e "$2" ] || [ -L "$2" ]; then
        return
    fi
    ln -s "$1" "${2%/*}/"
}

for source in "$main/$resources"/ggml-*.bin; do
    [ -f "$source" ] || continue
    destination=$worktree/$resources/${source##*/}
    link_asset "$source" "$destination"
    [ -f "$destination" ] || fail "existing path does not resolve to a model file: $destination"
done

link_asset "$main/$library" "$worktree/$library"
[ -f "$worktree/$archive" ] || fail "existing library path lacks the required archive: $worktree/$archive"
