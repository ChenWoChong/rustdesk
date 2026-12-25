#!/bin/bash
set -eu
out=${1:?usage: build.sh output-path [--sender-app|--display-test]}
[[ "$out" == /* ]] || out="$PWD/$out"
cd "$(dirname "$0")"
if [[ -n "${SODIUM_PREFIX:-}" ]]; then
    sodium=(-I"$SODIUM_PREFIX/include" "$SODIUM_PREFIX/lib/libsodium.a")
else
    sodium=($(pkg-config --cflags --libs libsodium))
fi
experiment=()
if [[ "${2:-}" == --display-test ]]; then
    experiment=(-DRD_DISPLAY_TEST metal_viewer.m -framework Metal -framework QuartzCore)
fi
xcrun clang -O3 -fobjc-arc -fblocks -Wall -Wextra -mmacosx-version-min=13.0 \
    -framework Foundation -framework CoreVideo -framework CoreMedia \
    -framework AppKit -framework AVFoundation -framework ScreenCaptureKit \
    stream.m media.m wire.m -framework VideoToolbox "${sodium[@]}" "${experiment[@]}" -o "$out"
[[ "${2:-}" == --sender-app ]] || exit 0

# A dedicated identity keeps screen recording approval separate from SSH.
dir=$(dirname "$out")
app="$dir/RustDesk NV12.app"
mkdir -p "$app/Contents/MacOS"
cp "$out" "$app/Contents/MacOS/RustDeskNV12"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>RustDeskNV12</string>
<key>CFBundleIdentifier</key><string>dev.rustdesk.thunderbolt.nv12</string>
<key>CFBundleName</key><string>RustDesk NV12</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
<key>NSScreenCaptureUsageDescription</key><string>Share this screen over an authenticated Thunderbolt connection.</string>
</dict></plist>
PLIST
sign_id=${MACOS_CODESIGN_IDENTITY:-}
if [[ -z "$sign_id" ]] && grep -Fq '"RustDesk Local Dev"' < <(security find-identity -v -p codesigning 2>/dev/null); then
    sign_id="RustDesk Local Dev"
fi
codesign --force --sign "${sign_id:--}" "$app"
install -m 755 send-live.sh "$dir/send-live.sh"
