#!/bin/bash
# Installs Vibe Scroll into /Applications and launches it.
set -euo pipefail
URL="https://github.com/Himanshu492/vibe-scroll/raw/main/dist/VibeScroll.zip"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "Downloading Vibe Scroll..."
curl -fsSL "$URL" -o "$tmp/VibeScroll.zip"
ditto -x -k "$tmp/VibeScroll.zip" "$tmp"

pkill -x VibeScroll 2>/dev/null || true
rm -rf "/Applications/Vibe Scroll.app"
mv "$tmp/Vibe Scroll.app" "/Applications/Vibe Scroll.app"
xattr -dr com.apple.quarantine "/Applications/Vibe Scroll.app" 2>/dev/null || true
open "/Applications/Vibe Scroll.app"
echo "Vibe Scroll is running in your menu bar."
