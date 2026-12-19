#!/bin/bash
# Builds a universal Vibe Scroll.app into build/ and zips it to dist/VibeScroll.zip.
# Pass --install to also copy it to /Applications and launch it.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Vibe Scroll.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" dist
cp Info.plist "$APP/Contents/Info.plist"
for arch in arm64 x86_64; do
    swiftc -O -parse-as-library -target "$arch-apple-macosx13.0" \
        Sources/VibeScroll.swift -o "build/VibeScroll-$arch"
done
lipo -create build/VibeScroll-arm64 build/VibeScroll-x86_64 -output "$APP/Contents/MacOS/VibeScroll"
rm build/VibeScroll-arm64 build/VibeScroll-x86_64
codesign --force --sign - "$APP"

rm -f dist/VibeScroll.zip
ditto -c -k --norsrc --noextattr --keepParent "$APP" dist/VibeScroll.zip
echo "Built $APP and dist/VibeScroll.zip"

if [ "${1:-}" = "--install" ]; then
    pkill -x VibeScroll 2>/dev/null || true
    rm -rf "/Applications/Vibe Scroll.app"
    cp -R "$APP" "/Applications/Vibe Scroll.app"
    open "/Applications/Vibe Scroll.app"
    echo "Installed /Applications/Vibe Scroll.app"
fi
