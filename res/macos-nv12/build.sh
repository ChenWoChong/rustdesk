#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [[ -n "${SODIUM_PREFIX:-}" ]]; then
    sodium=(-I"$SODIUM_PREFIX/include" "$SODIUM_PREFIX/lib/libsodium.a")
else
    sodium=($(pkg-config --cflags --libs libsodium))
fi
xcrun clang -O3 -fobjc-arc -fblocks -Wall -Wextra -framework Foundation -framework CoreVideo stream.m "${sodium[@]}" -o "${1:?output path}"
