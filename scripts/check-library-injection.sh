#!/bin/bash
# 実行ファイルが DYLD_INSERT_LIBRARIES で差し込んだライブラリを読まないことを確かめる。
#
# 使い方: scripts/check-library-injection.sh <実行ファイル>
# exit: 0=読まない / 1=読んだ、または比べる相手 (Hardened Runtime の無いプログラム) にも差し込めず確かめられない
set -euo pipefail

target="$1"
work="$(mktemp -d)"

cat > "$work/inject.c" <<'C'
#include <fcntl.h>
#include <stdlib.h>
__attribute__((constructor)) static void injected(void) { open(getenv("INJECTED_MARK"), O_CREAT | O_WRONLY, 0644); }
C
echo 'int main(void) { return 0; }' > "$work/plain.c"
clang -dynamiclib -o "$work/inject.dylib" "$work/inject.c"
clang -o "$work/plain" "$work/plain.c"

INJECTED_MARK="$work/plain-mark" DYLD_INSERT_LIBRARIES="$work/inject.dylib" "$work/plain"
if [ ! -e "$work/plain-mark" ]; then
    echo "Hardened Runtime の無いプログラムにも差し込めないため、確かめられない" >&2
    exit 1
fi

INJECTED_MARK="$work/target-mark" DYLD_INSERT_LIBRARIES="$work/inject.dylib" \
    "$target" -ReplyBrowserStateDirectory "$work/state" &
pid=$!
# 差し込みはアプリの処理より前に起きるため、起動が終わるのに足りる時間だけ待つ。
sleep 5
if ! kill "$pid"; then
    echo "アプリが起動していないため、確かめられない" >&2
    exit 1
fi
if [ -e "$work/target-mark" ]; then
    echo "差し込んだライブラリが読まれた: $target" >&2
    exit 1
fi
echo "差し込んだライブラリは読まれなかった: $target"
