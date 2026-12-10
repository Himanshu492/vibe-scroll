#!/bin/bash
# Removes Vibe Scroll, its Claude Code hooks, its login item and ~/.vibescroll.
APP="/Applications/Vibe Scroll.app"
pkill -x VibeScroll 2>/dev/null || true
[ -x "$APP/Contents/MacOS/VibeScroll" ] && "$APP/Contents/MacOS/VibeScroll" --uninstall
rm -rf "$APP" "$HOME/.vibescroll"
echo "Vibe Scroll removed."
