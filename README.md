# Vibe Scroll

**Scroll while Claude works. Snap back the second it's done.**

Vibe Scroll is a one-toggle macOS menu bar app. Send Claude Code a prompt and Instagram opens. When Claude finishes or needs you, the tab closes and you're back in Claude.

```bash
curl -fsSL https://github.com/Himanshu492/vibe-scroll/raw/main/install.sh | bash
```

That's the whole install. Look for the ∞ icon in your menu bar.

## What happens

| Claude Code is… | Vibe Scroll… |
| --- | --- |
| working on your prompt | opens Instagram in your default browser |
| asking for permission or asking you a question | closes Instagram, brings Claude back |
| running again after you answer | reopens Instagram |
| done | closes Instagram, brings Claude back |

It works with Claude Code in the terminal and in the Code tab of the Claude desktop app. "Claude" here means whichever app you sent the prompt from, so a terminal comes back as readily as the desktop app.

## Requirements

- macOS 13 or later, Apple silicon or Intel
- [Claude Code](https://claude.com/claude-code)
- Safari or a Chromium browser (Chrome, Brave, Edge, Arc) as your default. In other browsers you still get pulled back to Claude, but the tab stays open.

## First run

The first time a prompt finishes, macOS asks whether Vibe Scroll may control your browser. Click **Allow**. That permission is how the tab gets closed.

If Claude Code sessions were already open when you installed, restart them so they pick up the hooks.

## Good to know

- **Every Instagram tab is closed**, not only the one Vibe Scroll opened.
- **Subagents are ignored.** Only your main session opens or closes anything.
- **Several sessions at once:** whenever any one of them finishes or needs you, you're brought back.
- **Toggle off means off.** The hooks stay installed but do nothing while the toggle is off or the app isn't running.

## What it changes on your Mac

Nothing is hidden. On first launch the app:

- adds hooks to `~/.claude/settings.json`, after saving a copy as `settings.json.vibescroll-backup`
- creates `~/.vibescroll/` for a small hook script and an event log
- adds itself to Open at Login (System Settings → General → Login Items to remove)

It makes no network requests of its own and collects nothing.

## Uninstall

```bash
curl -fsSL https://github.com/Himanshu492/vibe-scroll/raw/main/uninstall.sh | bash
```

Removes the app, its hooks, the login item and `~/.vibescroll`.

## How it works

Claude Code [hooks](https://code.claude.com/docs/en/hooks) fire when a prompt is submitted, when a tool finishes, when Claude asks for permission, and when it stops. Each hook appends one line to `~/.vibescroll/events.log`. The app watches that file, opens Instagram with the system's default browser, and closes the tab with AppleScript.

The whole app is one Swift file: [Sources/VibeScroll.swift](Sources/VibeScroll.swift).

## Build from source

Needs the Xcode command line tools.

```bash
git clone https://github.com/Himanshu492/vibe-scroll.git
cd vibe-scroll
./build.sh --install
```

The app is ad-hoc signed, not notarised. The install script handles that; if you download the zip by hand, macOS will ask you to approve it in System Settings → Privacy & Security.
