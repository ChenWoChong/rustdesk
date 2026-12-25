#!/bin/bash
# Build against the existing Release artifacts. Do not touch the SDK or plugin cache.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=${1:?supply a new absolute build directory}
[[ "$work" == /* && ! -e "$work" ]] || exit 2
mkdir -m 700 "$work"
release=flutter/build/macos/Build/Products/Release
objects=flutter/build/macos/Build/Intermediates.noindex/Pods.build/Release/texture_rgba_renderer.build/Objects-normal/x86_64
src=flutter/macos/Flutter/ephemeral/.symlinks/plugins/texture_rgba_renderer/macos/Classes
sed -e '/public func markFrameAvaliable(pixelBuffer: CVPixelBuffer) -> Bool {/a\
        if SessionProbe.present(pixelBuffer) { return true; }
' -e '/consumed &+= 1/a\
            if let frame = data { SessionProbe.mark(frame, "texture") }
' "$src/TextRgba.swift" > "$work/TextRgba.swift"
[[ $(grep -c 'SessionProbe\.' "$work/TextRgba.swift") == 2 ]]
app="$work/RustDesk.app"
ditto "$release/RustDesk.app" "$app"
framework=texture_rgba_renderer.framework/Versions/A/texture_rgba_renderer
xcrun swiftc -swift-version 5 -O -target x86_64-apple-macos13.0 -emit-library \
    -module-name texture_rgba_renderer -F "$release" -framework FlutterMacOS \
    -Xlinker -install_name -Xlinker "@rpath/$framework" \
    "$work/TextRgba.swift" "$src/TextureRgbaRendererPlugin.swift" \
    res/macos-nv12/SessionProbe.swift "$objects/TextureRgbaApi.o" \
    -o "$app/Contents/Frameworks/$framework"
sign_id=${MACOS_CODESIGN_IDENTITY:-}
if [[ -z "$sign_id" ]] && grep -Fq '"RustDesk Local Dev"' < <(security find-identity -v -p codesigning 2>/dev/null); then
    sign_id="RustDesk Local Dev"
fi
sign_id=${sign_id:--}
codesign -d --entitlements - --xml "$release/RustDesk.app" > "$work/rights.plist"
codesign -f -s "$sign_id" "$app/Contents/Frameworks/texture_rgba_renderer.framework"
codesign -f -s "$sign_id" --entitlements "$work/rights.plist" "$app"
codesign --verify --deep --strict "$app"
