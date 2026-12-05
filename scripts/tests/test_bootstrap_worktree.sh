#!/bin/sh
set -eu

repo=$(CDPATH= cd "$(dirname "$0")/../.." && pwd -P)
bootstrap=$repo/scripts/dev/bootstrap-worktree.sh
temp=$(mktemp -d "${TMPDIR:-/tmp}/bootstrap-worktree.XXXXXX")
trap 'rm -rf "$temp"' 0
temp=$(CDPATH= cd -P "$temp" && pwd -P)
main="$temp/main checkout"
worktree="$temp/linked worktree"
model=Quran/Resources/ggml-quran-ep3-q5_1.bin
extra=Quran/Resources/ggml-extra.bin
library=vendor/whisper/lib
archive=$library/libwhisper-all.a

git clone --quiet --shared "$repo" "$main"
git -C "$main" worktree add --quiet --detach "$worktree" HEAD
cp "$repo/.gitignore" "$worktree/.gitignore"
before=$(git -C "$worktree" status --porcelain --untracked-files=all)

bootstrap_in() {
    (cd "$1" && sh "$bootstrap")
}

expect_missing() {
    if output=$(bootstrap_in "$worktree" 2>&1); then
        printf 'Expected bootstrap to fail for %s\n' "$1" >&2
        exit 1
    fi
    printf '%s\n' "$output" | grep -F "missing required file in the main checkout: $main/$1" >/dev/null
}

expect_missing "$model"
printf 'bundled model\n' > "$main/$model"
expect_missing "$archive"
[ ! -L "$worktree/$model" ]

mkdir -p "$main/$library"
printf 'archive\n' > "$main/$archive"
printf 'extra model\n' > "$main/$extra"
bootstrap_in "$main"
[ ! -L "$main/$model" ]
[ ! -L "$main/$library" ]

printf 'local model\n' > "$worktree/$extra"
bootstrap_in "$worktree/Quran"
bootstrap_in "$worktree"
[ "$(readlink "$worktree/$model")" = "$main/$model" ]
[ "$(readlink "$worktree/$library")" = "$main/$library" ]
[ -f "$worktree/$archive" ]
[ ! -L "$worktree/$extra" ]
[ "$(cat "$worktree/$extra")" = 'local model' ]
[ "$(git -C "$worktree" status --porcelain --untracked-files=all)" = "$before" ]

mv "$worktree/$extra" "$temp/local model"
bootstrap_in "$worktree"
[ "$(readlink "$worktree/$extra")" = "$main/$extra" ]
printf 'Bootstrap self-check passed.\n'
