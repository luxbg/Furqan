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

mkdir "$temp/bin"
cat > "$temp/bin/git" <<'STUB'
#!/bin/sh
set -eu
if [ "$1" = clone ]; then
    mkdir -p "$4/include" "$4/ggml/include"
    touch "$4/include/whisper.h"
    for header in ggml ggml-cpu ggml-backend ggml-alloc gguf; do
        touch "$4/ggml/include/$header.h"
    done
fi
STUB
printf '#!/bin/sh\nexit 0\n' > "$temp/bin/cmake"
cat > "$temp/bin/libtool" <<'STUB'
#!/bin/sh
printf 'rebuilt archive\n' > "$3"
STUB
chmod +x "$temp/bin/git" "$temp/bin/cmake" "$temp/bin/libtool"
cp "$repo/scripts/build_whisper.sh" "$worktree/scripts/build_whisper.sh"
PATH="$temp/bin:$PATH" sh "$worktree/scripts/build_whisper.sh"
[ "$(cat "$main/$archive")" = 'archive' ]
[ ! -L "$worktree/$library" ]
[ "$(cat "$worktree/$archive")" = 'rebuilt archive' ]
printf 'Bootstrap self-check passed.\n'
