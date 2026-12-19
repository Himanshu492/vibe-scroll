import AppKit
import ServiceManagement
import SwiftUI

// Vibe Scroll: opens Instagram or YouTube Shorts while an AI coding tool is working on your
// prompt and closes it (returning you to the tool) when it finishes or needs you.
//
// Claude Code, Grok CLI and Codex hooks append lines of the form
// "<event> <tool> <app-bundle-id> <session-id>" to ~/.vibescroll/events.log (see the hook
// script in HookInstaller). Events:
//   start  - prompt submitted
//   pause  - the tool needs approval / is asking a question
//   resume - a tool call finished (so an approval, if any, was answered)
//   stop   - the turn finished, or the session ended

/// Where you scroll. `match` picks out its tabs when closing them; YouTube
/// only matches Shorts, so a video or music tab you had open is left alone.
enum Site: String, CaseIterable, Identifiable {
    case instagram
    case youtube

    var id: String { rawValue }

    var name: String {
        switch self {
        case .instagram: "Instagram"
        case .youtube: "YouTube"
        }
    }

    var url: URL {
        switch self {
        case .instagram: URL(string: "https://www.instagram.com/")!
        case .youtube: URL(string: "https://www.youtube.com/shorts/")!
        }
    }

    var match: String {
        switch self {
        case .instagram: "instagram.com"
        case .youtube: "youtube.com/shorts"
        }
    }
}

private let claudeDesktopBundleID = "com.anthropic.claudefordesktop"
private let home = FileManager.default.homeDirectoryForCurrentUser

/// Appends a line to ~/.vibescroll/app.log, for troubleshooting. The log is
/// started fresh each launch.
func note(_ message: String) {
    let url = home.appendingPathComponent(".vibescroll/app.log")
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    if let file = try? FileHandle(forWritingTo: url) {
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: data)
    } else {
        try? data.write(to: url)
    }
}

/// The AI tools Vibe Scroll can watch. `rawValue` is what hook.sh writes.
enum Tool: String, CaseIterable, Identifiable {
    case claudeCode = "claude-code"
    case claudeDesktop = "claude-desktop"
    case grok = "grok"
    case codex = "codex"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .grok: "Grok"
        case .codex: "ChatGPT Codex"
        }
    }

    var detail: String {
        switch self {
        case .claudeCode: "Terminal"
        case .claudeDesktop: "Code tab"
        case .grok: "Grok CLI"
        case .codex: "Coding agent"
        }
    }

    var isInstalled: Bool {
        let fm = FileManager.default
        switch self {
        case .claudeCode:
            return fm.fileExists(atPath: home.appendingPathComponent(".claude").path)
        case .claudeDesktop:
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeDesktopBundleID) != nil
        case .grok:
            return fm.fileExists(atPath: home.appendingPathComponent(".grok").path)
        case .codex:
            return fm.fileExists(atPath: home.appendingPathComponent(".codex").path)
        }
    }

    var defaultsKey: String { "tool.\(rawValue)" }
}

@MainActor
final class Controller: ObservableObject {
    private enum SessionState { case running, waiting }

    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: "enabled")
            syncEnabledFlag()
            if !enabled {
                sessions.removeAll()
                closeAndReturn()
            }
        }
    }

    /// Where to scroll.
    @Published var site: Site {
        didSet { UserDefaults.standard.set(site.rawValue, forKey: "site") }
    }

    /// When on, every prompt takes you back to scrolling, even if you had come back
    /// while an earlier prompt was still running.
    @Published var reopenEveryPrompt: Bool {
        didSet { UserDefaults.standard.set(reopenEveryPrompt, forKey: "reopenEveryPrompt") }
    }

    /// Tools the user has switched off.
    @Published private(set) var disabledTools: Set<Tool> = []
    /// The tool we are scrolling for, if any.
    @Published private(set) var scrollingFor: Tool?
    /// The site that was opened, so switching sites mid-scroll still closes it.
    private var openedSite: Site = .instagram
    let installedTools: Set<Tool>

    private let dir = home.appendingPathComponent(".vibescroll", isDirectory: true)
    private var logURL: URL { dir.appendingPathComponent("events.log") }
    private var flagURL: URL { dir.appendingPathComponent("enabled") }

    private var sessions: [String: SessionState] = [:]
    private var returnAppURL: URL?
    private var offset: UInt64 = 0
    private var timer: Timer?
    private let scriptQueue = DispatchQueue(label: "vibescroll.applescript")
    private var signalSources: [DispatchSourceSignal] = []

    /// `preview` builds a controller with no side effects, for rendering the panel.
    init(preview: Bool = false) {
        UserDefaults.standard.register(defaults: ["enabled": true, "reopenEveryPrompt": true])
        enabled = UserDefaults.standard.bool(forKey: "enabled")
        reopenEveryPrompt = UserDefaults.standard.bool(forKey: "reopenEveryPrompt")
        site = Site(rawValue: UserDefaults.standard.string(forKey: "site") ?? "") ?? .instagram
        installedTools = Set(Tool.allCases.filter(\.isInstalled))
        disabledTools = Set(Tool.allCases.filter {
            UserDefaults.standard.object(forKey: $0.defaultsKey) as? Bool == false
        })
        guard !preview else { return }

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Start from a clean log: anything written before launch is stale.
        FileManager.default.createFile(atPath: logURL.path, contents: Data())
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("app.log"))
        HookInstaller.install(into: dir)
        syncEnabledFlag()
        registerLoginItemOnce()

        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // `kill`, logout and the uninstaller end the app with a signal, which
        // skips willTerminate. Clean up the flag there too.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [flagURL] in
                try? FileManager.default.removeItem(at: flagURL)
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [flagURL] _ in
            // With the app gone the hooks should do nothing.
            try? FileManager.default.removeItem(at: flagURL)
        }
    }

    // MARK: Per-tool toggles

    func isOn(_ tool: Tool) -> Bool { !disabledTools.contains(tool) }

    func setOn(_ on: Bool, for tool: Tool) {
        UserDefaults.standard.set(on, forKey: tool.defaultsKey)
        if on {
            disabledTools.remove(tool)
        } else {
            disabledTools.insert(tool)
            let prefix = tool.rawValue + " "
            sessions = sessions.filter { !$0.key.hasPrefix(prefix) }
            if scrollingFor == tool { closeAndReturn() }
        }
    }

    // MARK: Setup

    /// The hook script only writes events while this file exists.
    private func syncEnabledFlag() {
        if enabled {
            FileManager.default.createFile(atPath: flagURL.path, contents: Data())
        } else {
            try? FileManager.default.removeItem(at: flagURL)
        }
    }

    /// Adds the app to Open at Login the first time it runs. Done once so that
    /// removing it later in System Settings sticks.
    private func registerLoginItemOnce() {
        let key = "loginItemRegistered"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        do {
            try SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: key)
        } catch {
            note("could not register login item: \(error)")
        }
    }

    // MARK: Events

    private func poll() {
        guard let file = try? FileHandle(forReadingFrom: logURL) else { return }
        defer { try? file.close() }
        let size = (try? file.seekToEnd()) ?? 0
        if size < offset { offset = 0 }  // log was truncated
        guard size > offset else { return }
        try? file.seek(toOffset: offset)
        guard let data = try? file.readToEnd(),
              let text = String(data: data, encoding: .utf8) else { return }
        // Only consume complete lines.
        guard let lastNewline = text.lastIndex(of: "\n") else { return }
        let complete = text[...lastNewline]
        offset += UInt64(complete.utf8.count)

        // Each line is "<event> <tool> <app-bundle-id> <session-id>".
        for line in complete.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3).map(String.init)
            guard parts.count == 4, let tool = Tool(rawValue: parts[1]) else { continue }
            handle(event: parts[0], tool: tool, app: parts[2], session: parts[3])
        }
        if offset > 1_000_000 {  // keep the log from growing forever
            FileManager.default.createFile(atPath: logURL.path, contents: Data())
            offset = 0
        }
    }

    private func handle(event: String, tool: Tool, app: String, session: String) {
        guard enabled, isOn(tool) else { return }
        let key = "\(tool.rawValue) \(session)"
        switch event {
        case "start":
            sessions[key] = .running
            openSite(for: tool, evenIfAlreadyOpen: reopenEveryPrompt)
        case "resume":
            // Only reopen if this session was the one waiting on the user.
            if sessions[key] == .waiting {
                sessions[key] = .running
                openSite(for: tool, evenIfAlreadyOpen: false)
            }
        case "pause":
            if sessions[key] == .running {
                sessions[key] = .waiting
                closeAndReturn(to: app)
            }
        case "stop":
            if sessions.removeValue(forKey: key) != nil {
                closeAndReturn(to: app)
            }
        default:
            break
        }
    }

    // MARK: Browser

    /// The default browser: whatever opens https links.
    private var browserURL: URL? { NSWorkspace.shared.urlForApplication(toOpen: Site.instagram.url) }
    private var browserID: String? { browserURL.flatMap { Bundle(url: $0)?.bundleIdentifier } }

    private func openSite(for tool: Tool, evenIfAlreadyOpen: Bool) {
        if scrollingFor == nil {
            if let front = NSWorkspace.shared.frontmostApplication,
               front.bundleIdentifier != browserID,
               front.bundleIdentifier != Bundle.main.bundleIdentifier,
               let url = front.bundleURL {
                returnAppURL = url
            }
            scrollingFor = tool
            openedSite = site
            NSWorkspace.shared.open(site.url)
        } else if evenIfAlreadyOpen {
            // A tab was opened for an earlier prompt and the user has since
            // wandered off. Bring the existing tab back rather than piling up tabs;
            // if it is gone (or the browser can't be scripted), open a new one.
            scrollingFor = tool
            let site = openedSite
            guard let browserID else { NSWorkspace.shared.open(site.url); return }
            let source = Self.focusScript(browserID: browserID, match: site.match)
            scriptQueue.async {
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                if error == nil, result?.booleanValue == true { return }
                DispatchQueue.main.async { NSWorkspace.shared.open(site.url) }
            }
        }
    }

    /// Closes the scrolling tab if it is open and brings the AI tool's app to the front.
    /// `appID` is the bundle id of the app the finished prompt was running in;
    /// without one (the toggle was switched off) this only acts if a tab is open.
    private func closeAndReturn(to appID: String? = nil) {
        let wasOpen = scrollingFor != nil
        guard wasOpen || appID != nil else { return }
        scrollingFor = nil

        let browserID = browserID
        var target: URL?
        if let appID, appID != "-", appID != browserID {
            target = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID)
        }
        target = target ?? returnAppURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeDesktopBundleID)
        if let target {
            Self.activate(target)
            // macOS does not always let a background app hand focus over on the
            // first try, and the browser can pop back up while a tab closes or
            // a just-opened page finishes loading. Keep nudging for a few
            // seconds, but only while the browser is still the app in front, so
            // anyone who has already moved on to something else is left alone.
            for delay in [0.5, 1.2, 2.5, 4.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.scrollingFor == nil,
                          let browserID,
                          NSWorkspace.shared.frontmostApplication?.bundleIdentifier == browserID
                    else { return }
                    Self.activate(target)
                }
            }
        }

        guard wasOpen, let browserID else { return }
        closeTabs(site: openedSite, browserID: browserID, attemptsLeft: 3, thenActivate: target)
    }

    private static func activate(_ app: URL) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: app, configuration: config)
    }

    /// Closes every tab of `site`. If none is found the tab may simply not have
    /// loaded yet (a prompt that finished in under a second), so try again
    /// shortly, unless it has been reopened for a new prompt meanwhile.
    ///
    /// The browser can also steal focus back after we return: its launch may
    /// still be in flight, or an earlier "bring the tab forward" script may
    /// still be running. Scripts run one at a time, so re-activating `target`
    /// after each close attempt lands after all of that.
    private func closeTabs(site: Site, browserID: String, attemptsLeft: Int, thenActivate target: URL?) {
        let source = Self.closeScript(browserID: browserID, match: site.match)
        scriptQueue.async { [weak self] in
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error { note("close tab failed: \(error)") }
            let closed = result?.int32Value ?? 0
            note("closed \(closed) \(site.name) tab(s)")
            DispatchQueue.main.async {
                guard let self, self.scrollingFor == nil else { return }
                // Only if the browser came back to the front meanwhile.
                if let target,
                   NSWorkspace.shared.frontmostApplication?.bundleIdentifier == browserID {
                    Self.activate(target)
                }
                guard error == nil, closed == 0, attemptsLeft > 1 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    guard self.scrollingFor == nil else { return }
                    self.closeTabs(site: site, browserID: browserID, attemptsLeft: attemptsLeft - 1, thenActivate: target)
                }
            }
        }
    }

    /// Selects an existing tab whose URL contains `match` and brings the browser forward.
    /// Returns true if a tab was found.
    private static func focusScript(browserID: String, match: String) -> String {
        let select = browserID == "com.apple.Safari"
            ? "set current tab of w to tab i of w"
            : "set active tab index of w to i"
        // One request per window for all its URLs; asking tab by tab is slow
        // for people with a lot of tabs.
        return """
        if application id "\(browserID)" is not running then return false
        tell application id "\(browserID)"
            repeat with w in (every window)
                try
                    set urls to (URL of every tab of w)
                    repeat with i from 1 to (count of urls)
                        if (item i of urls) contains "\(match)" then
                            \(select)
                            set index of w to 1
                            activate
                            return true
                        end if
                    end repeat
                end try
            end repeat
        end tell
        return false
        """
    }

    /// Returns the number of tabs it closed.
    private static func closeScript(browserID: String, match: String) -> String {
        // Safari and Chromium-family browsers (Chrome, Brave, Edge, Arc, ...)
        // share this tab model. Other browsers just fail quietly.
        """
        set closed to 0
        if application id "\(browserID)" is running then
            tell application id "\(browserID)"
                repeat with w in (every window)
                    try
                        set matches to (every tab of w whose URL contains "\(match)")
                        set closed to closed + (count of matches)
                        repeat with t in matches
                            close t
                        end repeat
                    end try
                end repeat
            end tell
        end if
        return closed
        """
    }
}

/// Writes the hook script and registers it in Claude Code's settings, so the
/// app works after being dropped into /Applications with no other setup.
enum HookInstaller {
    private static let script = #"""
    #!/bin/bash
    # Hook for Vibe Scroll. Usage: hook.sh <start|pause|resume|stop> [codex]
    # Called by Claude Code, Grok CLI and Codex hooks. Appends "<event> <tool> <app> <session-id>"
    # to ~/.vibescroll/events.log, which the app reads.
    # Does nothing unless the app is running with the toggle on.
    D="$HOME/.vibescroll"
    [ -f "$D/enabled" ] || exit 0
    # Headless runs (claude -p, the Agent SDK, scheduled jobs) are not you
    # sitting there waiting on a prompt.
    case "${CLAUDE_CODE_ENTRYPOINT:-}" in sdk*) exit 0 ;; esac
    [ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" = "0" ] && exit 0
    # If the app died without cleaning up, do not let the log grow forever.
    [ "$(stat -f%z "$D/events.log" 2>/dev/null || echo 0)" -gt 2000000 ] && exit 0
    input=$(cat)
    # Ignore subagents; only the main session counts. Match a real JSON key only:
    # quotes inside string values are escaped, so a backslash precedes them.
    if printf '%s' "$input" | grep -Eq '(^|[^\\])"(agent_id|subagentType)"[[:space:]]*:'; then
        exit 0
    fi
    if [ -n "${GROK_HOOK_EVENT:-}" ]; then
        tool=grok
    elif [ "${2:-}" = "codex" ]; then
        tool=codex
    elif [ "${CLAUDE_CODE_ENTRYPOINT:-}" = "claude-desktop" ]; then
        tool=claude-desktop
    else
        tool=claude-code
    fi
    # First match, so a "session_id" inside a tool's arguments cannot win.
    sid=$(printf '%s' "$input" | grep -Eo '(^|[^\\])"session_id"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
    # macOS passes the bundle id of the app we were launched from (the terminal,
    # or the Claude desktop app) down to child processes.
    app="${__CFBundleIdentifier:--}"
    printf '%s %s %s %s\n' "$1" "$tool" "${app// /}" "${sid:-unknown}" >> "$D/events.log"
    exit 0

    """#

    /// (hook event, matcher, event passed to hook.sh)
    private static let wanted: [(String, String?, String)] = [
        ("UserPromptSubmit", nil, "start"),
        ("PostToolUse", "*", "resume"),
        ("PreToolUse", "AskUserQuestion|ExitPlanMode", "pause"),
        ("PermissionRequest", "*", "pause"),
        ("Notification", "permission_prompt|elicitation_dialog", "pause"),
        ("Stop", nil, "stop"),
        ("SessionEnd", nil, "stop"),
    ]

    /// OpenAI Codex uses the same file shape with its own event list.
    private static let codexWanted: [(String, String?, String)] = [
        ("UserPromptSubmit", nil, "start"),
        ("PostToolUse", nil, "resume"),
        ("PermissionRequest", nil, "pause"),
        ("Stop", nil, "stop"),
        ("Interrupt", nil, "stop"),
        ("SessionEnd", nil, "stop"),
    ]

    static func install(into dir: URL) {
        let fm = FileManager.default
        let scriptURL = dir.appendingPathComponent("hook.sh")
        if (try? String(contentsOf: scriptURL, encoding: .utf8)) != script {
            try? script.write(to: scriptURL, atomically: true, encoding: .utf8)
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        installGrokHooks()
        mergeHooks(into: home.appendingPathComponent(".claude/settings.json"), wanted: wanted, suffix: "")
        // Codex cannot be told apart by environment, so its commands name it.
        mergeHooks(into: home.appendingPathComponent(".codex/hooks.json"), wanted: codexWanted, suffix: " codex")
    }

    /// Adds our hook commands to a Claude-style hooks file, leaving everything
    /// else in it alone. Skipped when the tool's folder does not exist.
    private static func mergeHooks(into settingsURL: URL, wanted: [(String, String?, String)], suffix: String) {
        let fm = FileManager.default
        let toolDir = settingsURL.deletingLastPathComponent()
        guard fm.fileExists(atPath: toolDir.path) else { return }  // tool not installed

        var root: [String: Any] = [:]
        let existed = fm.fileExists(atPath: settingsURL.path)
        if existed {
            // Never rewrite a settings file we cannot parse.
            guard let data = try? Data(contentsOf: settingsURL),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                note("could not read \(settingsURL.path); hooks not installed")
                return
            }
            root = object
        }
        guard root["hooks"] == nil || root["hooks"] is [String: Any] else { return }
        var hooks = root["hooks"] as? [String: Any] ?? [:]

        var changed = false
        for (event, matcher, argument) in wanted {
            guard hooks[event] == nil || hooks[event] is [[String: Any]] else { continue }
            var groups = hooks[event] as? [[String: Any]] ?? []
            let present = groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains {
                    ($0["command"] as? String ?? "").contains(".vibescroll/hook.sh")
                }
            }
            if present { continue }
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": "\"$HOME/.vibescroll/hook.sh\" \(argument)\(suffix)"]]
            ]
            if let matcher { group["matcher"] = matcher }
            groups.append(group)
            hooks[event] = groups
            changed = true
        }
        guard changed else { return }

        let backupURL = toolDir.appendingPathComponent(settingsURL.lastPathComponent + ".vibescroll-backup")
        if existed, !fm.fileExists(atPath: backupURL.path) {
            try? fm.copyItem(at: settingsURL, to: backupURL)
        }
        root["hooks"] = hooks
        guard let data = try? JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        try? data.write(to: settingsURL, options: .atomic)
    }

    private static var grokHooksURL: URL {
        home.appendingPathComponent(".grok/hooks/vibescroll.json")
    }

    /// Grok CLI uses the same hook format as Claude Code. It also reads
    /// ~/.claude/settings.json and runs an identical command only once, so this
    /// file matters mostly when Claude Code is not installed.
    private static func installGrokHooks() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: home.appendingPathComponent(".grok").path) else { return }
        func group(_ argument: String, matcher: String? = nil) -> [[String: Any]] {
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": "\"$HOME/.vibescroll/hook.sh\" \(argument)"]]
            ]
            if let matcher { group["matcher"] = matcher }
            return [group]
        }
        let hooks: [String: Any] = [
            "UserPromptSubmit": group("start"),
            "PostToolUse": group("resume"),
            "Notification": group("pause", matcher: "permission_prompt"),
            "Stop": group("stop"),
            "StopCancelled": group("stop"),
            "StopFailure": group("stop"),
            "SessionEnd": group("stop"),
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: ["hooks": hooks], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        if (try? Data(contentsOf: grokHooksURL)) == data { return }
        try? fm.createDirectory(at: grokHooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: grokHooksURL, options: .atomic)
    }

    /// Removes everything `install` added, plus the login item and state folder.
    static func uninstall() {
        let fm = FileManager.default
        try? SMAppService.mainApp.unregister()
        try? fm.removeItem(at: grokHooksURL)
        try? fm.removeItem(at: home.appendingPathComponent(".vibescroll"))
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "com.vibescroll.app")

        stripHooks(from: home.appendingPathComponent(".claude/settings.json"))
        stripHooks(from: home.appendingPathComponent(".codex/hooks.json"))
    }

    private static func stripHooks(from settingsURL: URL) {
        guard let data = try? Data(contentsOf: settingsURL),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = root["hooks"] as? [String: Any] else { return }
        var changed = false
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let kept = groups.filter { group in
                !(group["hooks"] as? [[String: Any]] ?? []).contains {
                    ($0["command"] as? String ?? "").contains(".vibescroll/hook.sh")
                }
            }
            guard kept.count != groups.count else { continue }
            changed = true
            hooks[event] = kept.isEmpty ? nil : kept
        }
        guard changed else { return }
        root["hooks"] = hooks.isEmpty ? nil : hooks
        if root.isEmpty {  // the file held nothing but our hooks
            try? FileManager.default.removeItem(at: settingsURL)
            return
        }
        guard let out = try? JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        try? out.write(to: settingsURL, options: .atomic)
    }
}

private let brand = Color(red: 0.88, green: 0.19, blue: 0.42)

struct Panel: View {
    @ObservedObject var controller: Controller

    private var status: String {
        if !controller.enabled { return "Off" }
        if let tool = controller.scrollingFor { return "Scrolling while \(tool.name) works" }
        return "Waiting for a prompt"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "infinity")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(controller.enabled ? AnyShapeStyle(brand.gradient) : AnyShapeStyle(.tertiary))
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text("Vibe Scroll").font(.system(size: 13, weight: .semibold))
                    Text(status).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("Vibe Scroll", isOn: $controller.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(brand)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            VStack(alignment: .leading, spacing: 2) {
                Text("SCROLL WHILE THESE WORK")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 4)
                ForEach(Tool.allCases) { tool in
                    ToolRow(controller: controller, tool: tool)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .disabled(!controller.enabled)
            .opacity(controller.enabled ? 1 : 0.5)

            Divider()

            HStack {
                Text("Scroll on").font(.system(size: 12))
                Spacer()
                Picker("Scroll on", selection: $controller.site) {
                    ForEach(Site.allCases) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .disabled(!controller.enabled)
            .opacity(controller.enabled ? 1 : 0.5)

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Every prompt opens \(controller.site.name)").font(.system(size: 12))
                    Spacer()
                    Toggle("Every prompt reopens the scroll", isOn: $controller.reopenEveryPrompt)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(brand)
                }
                Text(controller.reopenEveryPrompt
                     ? "If you come back early and send another prompt, you go to \(controller.site.name) again."
                     : "If you come back early and send another prompt, you stay where you are.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .disabled(!controller.enabled)
            .opacity(controller.enabled ? 1 : 0.5)

            Divider()

            HStack {
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 270)
    }
}

struct ToolRow: View {
    @ObservedObject var controller: Controller
    let tool: Tool

    var body: some View {
        let installed = controller.installedTools.contains(tool)
        HStack {
            Text(tool.name).font(.system(size: 12))
            Text(installed ? tool.detail : "Not installed")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Toggle(tool.name, isOn: Binding(
                get: { installed && controller.isOn(tool) },
                set: { controller.setOn($0, for: tool) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(brand)
            .disabled(!installed)
        }
        .frame(height: 24)
    }
}

@main
enum Main {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--uninstall") {
            HookInstaller.uninstall()
            return
        }
        // Developer aid: render the panel to a PNG without launching the app.
        if let index = arguments.firstIndex(of: "--snapshot"), arguments.count > index + 1 {
            snapshot(to: URL(fileURLWithPath: arguments[index + 1]))
            return
        }
        VibeScrollApp.main()
    }

    @MainActor
    private static func snapshot(to url: URL) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: Panel(controller: Controller(preview: true))
            .background(Color(nsColor: .windowBackgroundColor)))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

struct VibeScrollApp: App {
    @StateObject private var controller = Controller()

    var body: some Scene {
        MenuBarExtra {
            Panel(controller: controller)
        } label: {
            Image(systemName: controller.enabled ? "infinity.circle.fill" : "infinity.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
