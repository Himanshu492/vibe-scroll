# Vibe Scroll

**Scroll while your AI works. Snap back the second it's done.**

Vibe Scroll is a tiny macOS menu bar app. Send Claude Code, Grok or Codex a prompt and Instagram opens. When the AI finishes or needs you, the tab closes and you're back where you were.

```bash
curl -fsSL https://github.com/Himanshu492/vibe-scroll/raw/main/install.sh | bash
```

That's the whole install. Look for the ∞ icon in your menu bar.

## Works with

| Tool | Where |
| --- | --- |
| Claude Code | terminal |
| Claude Desktop | the Code tab |
| Grok | the Grok CLI |
| ChatGPT Codex | OpenAI's coding agent (not yet tested against a real Codex install) |

Each one has its own switch in the menu, under the main toggle. Regular chats in the ChatGPT, Claude or Grok apps and websites are not supported: they give other apps no signal for when a reply starts or ends.

## What happens

| The AI is… | Vibe Scroll… |
| --- | --- |
| working on your prompt | opens Instagram in your default browser |
| asking for permission or asking you a question | closes Instagram, brings you back |
| running again after you answer | reopens Instagram |
| done | closes Instagram, brings you back |

"Back" means the app the prompt was running in, so a terminal comes back as readily as the Claude desktop app, even if you had wandered off to something else.

### The "Every prompt opens Instagram" setting

Say a prompt is still running, you come back early, and you send another prompt.

- **On (default):** you go to Instagram again.
- **Off:** you stay where you are.

## Requirements

- macOS 13 or later, Apple silicon or Intel
- [Claude Code](https://claude.com/claude-code), the Grok CLI or OpenAI Codex
- Safari or a Chromium browser (Chrome, Brave, Edge, Arc) as your default. In other browsers you still get pulled back, but the tab stays open.

## First run

The first time a prompt finishes, macOS asks whether Vibe Scroll may control your browser. Click **Allow**. That permission is how the tab gets closed.

If Claude Code or Grok sessions were already open when you installed, restart them so they pick up the hooks. Codex asks you to review and trust new hooks before it runs them: open `/hooks` in Codex and approve the Vibe Scroll entries.

## Good to know

- **Every Instagram tab is closed**, not only the one Vibe Scroll opened.
- **Subagents are ignored.** Only your main session opens or closes anything.
- **Several sessions at once:** whenever any one of them finishes or needs you, you're brought back to it.
- **Toggle off means off.** The hooks stay installed but do nothing while the toggle is off or the app isn't running.

## What it changes on your Mac

Nothing is hidden. On first launch the app:

- adds hooks to `~/.claude/settings.json`, after saving a copy as `settings.json.vibescroll-backup`
- adds `~/.grok/hooks/vibescroll.json` if the Grok CLI is installed
- adds hooks to `~/.codex/hooks.json` if Codex is installed
- creates `~/.vibescroll/` for a small hook script and an event log
- adds itself to Open at Login (System Settings → General → Login Items to remove)

It makes no network requests of its own and collects nothing.

## Uninstall

```bash
curl -fsSL https://github.com/Himanshu492/vibe-scroll/raw/main/uninstall.sh | bash
```

Removes the app, its hooks, the login item and `~/.vibescroll`.

## How it works

Claude Code [hooks](https://code.claude.com/docs/en/hooks) fire when a prompt is submitted, when a tool finishes, when Claude asks for permission, and when it stops. The Grok CLI and Codex support the same hook format. Each hook appends one line to `~/.vibescroll/events.log`. The app watches that file, opens Instagram with the system's default browser, and closes the tab with AppleScript.

The whole app is one Swift file: [Sources/VibeScroll.swift](Sources/VibeScroll.swift).

## Build from source

Needs the Xcode command line tools.

```bash
git clone https://github.com/Himanshu492/vibe-scroll.git
cd vibe-scroll
./build.sh --install
```

The app is ad-hoc signed, not notarised. The install script handles that; if you download the zip by hand, macOS will ask you to approve it in System Settings → Privacy & Security.

## Licence

[MIT](LICENSE)
