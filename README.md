# vibe scroll

your ai is thinking. you were going to open instagram anyway. or youtube. we don't judge.

a mac menu bar app that opens instagram or youtube shorts while your prompt runs, then closes it and drags you back the second the ai is done or needs you.

```bash
curl -fsSL https://github.com/Himanshu492/vibe-scroll/raw/main/install.sh | bash
```

that's the install. look for the ∞ in your menu bar.

## works with

| tool | where |
| --- | --- |
| claude code | terminal |
| claude desktop | the code tab |
| grok | the grok cli |
| chatgpt codex | the coding agent. untested on a real install, so good luck |

each one gets its own switch. regular chat apps and websites (chatgpt, claude, grok) don't work. they don't tell anyone when a reply starts or ends, so there's nothing to hook into.

## what it does

| the ai is | you get |
| --- | --- |
| working | instagram or youtube shorts |
| asking for permission or asking a question | dragged back |
| working again after you answer | back to scrolling |
| done | dragged back, tab closed |

"back" means the app the prompt was running in. yes, even if you wandered off somewhere else.

## settings

**scroll on.** instagram or youtube. youtube opens shorts, because of course it does.

**every prompt opens it.** a prompt is still running, you came back early, you send another one.

- on: back to scrolling you go.
- off: you stay put. for people with some self control.

## you need

- macos 13 or later
- claude code, the grok cli, or codex
- safari or a chromium browser (chrome, brave, edge, arc) as your default. anything else still drags you back, it just can't close the tab.

## first run

- macos will ask if vibe scroll can control your browser. click allow. that's how the tab gets closed.
- restart any claude or grok sessions that were already open.
- codex makes you approve new hooks. run `/hooks` in codex and approve the vibe scroll ones.

## fine print

- on instagram it closes every instagram tab, not just the one it opened.
- on youtube it only closes shorts tabs. your 3 hour video essay is safe. tap out of shorts into a normal video and it stays open too.
- subagents are ignored. so are headless runs like `claude -p`.
- several chats running at once: whichever finishes or needs you first pulls you back.
- off means off. the hooks stay installed and do nothing.

## what it touches

- `~/.claude/settings.json`: adds hooks. your original is saved as `settings.json.vibescroll-backup`.
- `~/.grok/hooks/vibescroll.json` and `~/.codex/hooks.json`: same idea, only if you have those tools.
- `~/.vibescroll/`: a small script and two log files.
- open at login. remove it in system settings → general → login items.

no network requests. no tracking. it has no idea what you're scrolling.

## uninstall

```bash
curl -fsSL https://github.com/Himanshu492/vibe-scroll/raw/main/uninstall.sh | bash
```

removes the app, the hooks, the login item and `~/.vibescroll`. your attention span is on you.

## how it works

claude code, grok and codex all have hooks: scripts they run when a prompt starts, a tool finishes, permission is needed, or the turn ends. each hook writes one line to `~/.vibescroll/events.log`. the app reads that file, opens instagram in your default browser, and closes the tab with applescript.

something acting up? `~/.vibescroll/app.log` says what it did.

it's one swift file: [Sources/VibeScroll.swift](Sources/VibeScroll.swift).

## build it yourself

needs the xcode command line tools.

```bash
git clone https://github.com/Himanshu492/vibe-scroll.git
cd vibe-scroll
./build.sh --install
```

the app is ad-hoc signed, not notarised. the install script handles that. download the zip by hand and macos will make you approve it in system settings → privacy & security.

## licence

[mit](LICENSE). do what you want.
