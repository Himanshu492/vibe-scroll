# Vibe Scroll

A tiny macOS menu bar app with one toggle. While Claude Code is working on your prompt, it opens Instagram. The moment Claude finishes or needs your approval, it closes the tab and brings you back to Claude.

## Install

```bash
curl -fsSL https://github.com/Himanshu492/vibe-scroll/raw/main/install.sh | bash
```

This puts `Vibe Scroll.app` in `/Applications` and launches it. Requires macOS 13 or later (Apple silicon or Intel).

The first time a prompt finishes, macOS asks whether Vibe Scroll may control your browser. Click **Allow**; that is how it closes the Instagram tab.

## How it works

- Click the infinity icon in the menu bar and flip the toggle.
- Submitting a prompt in Claude Code (terminal or the Claude desktop app's Code tab) opens Instagram in your default browser.
- When Claude finishes, asks for permission, or asks you a question, every Instagram tab is closed and the app you were in comes back to the front.
- If you approve a permission request, Instagram reopens until Claude is done.

Tab closing works in Safari and Chromium browsers (Chrome, Brave, Edge, Arc). In other browsers you are still brought back to Claude, but the tab stays open.

## What it changes on your Mac

On first launch the app:

- adds hooks to `~/.claude/settings.json` (a copy of the original is saved as `settings.json.vibescroll-backup`),
- writes a small hook script and event log to `~/.vibescroll/`,
- adds itself to Open at Login (remove it any time in System Settings → General → Login Items).

The hooks do nothing while the toggle is off or the app is not running. Already-open Claude Code sessions may need a restart to pick the hooks up.

## Uninstall

```bash
curl -fsSL https://github.com/Himanshu492/vibe-scroll/raw/main/uninstall.sh | bash
```

Removes the app, its hooks, the login item and `~/.vibescroll`.

## Build from source

Needs the Xcode command line tools.

```bash
./build.sh --install
```
