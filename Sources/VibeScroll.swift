import AppKit
import ServiceManagement
import SwiftUI

// Vibe Scroll: opens Instagram while a Claude Code prompt is running and
// closes it (returning to Claude) when the prompt finishes or needs you.
//
// Claude Code hooks append lines of the form "<event> <session-id>" to
// ~/.vibescroll/events.log (see hook.sh). Events:
//   start  - prompt submitted
//   pause  - Claude needs approval / is asking a question
//   resume - a tool finished (so an approval, if any, was answered)
//   stop   - Claude finished, or the session ended

private let instagramURL = URL(string: "https://www.instagram.com/")!
private let claudeDesktopBundleID = "com.anthropic.claudefordesktop"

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

    private let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".vibescroll", isDirectory: true)
    private var logURL: URL { dir.appendingPathComponent("events.log") }
    private var flagURL: URL { dir.appendingPathComponent("enabled") }

    private var sessions: [String: SessionState] = [:]
    private var instagramOpen = false
    private var returnAppURL: URL?
    private var offset: UInt64 = 0
    private var timer: Timer?
    private let scriptQueue = DispatchQueue(label: "vibescroll.applescript")

    init() {
        UserDefaults.standard.register(defaults: ["enabled": true])
        enabled = UserDefaults.standard.bool(forKey: "enabled")

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Start from a clean log: anything written before launch is stale.
        FileManager.default.createFile(atPath: logURL.path, contents: Data())
        HookInstaller.install(into: dir)
        syncEnabledFlag()
        registerLoginItemOnce()

        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [flagURL] _ in
            // With the app gone the hooks should do nothing.
            try? FileManager.default.removeItem(at: flagURL)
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
            NSLog("Vibe Scroll: could not register login item: \(error)")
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

        for line in complete.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard let event = parts.first else { continue }
            handle(event: String(event), session: parts.count > 1 ? String(parts[1]) : "unknown")
        }
        if offset > 1_000_000 {  // keep the log from growing forever
            FileManager.default.createFile(atPath: logURL.path, contents: Data())
            offset = 0
        }
    }

    private func handle(event: String, session: String) {
        guard enabled else { return }
        switch event {
        case "start":
            sessions[session] = .running
            openInstagram()
        case "resume":
            // Only reopen if this session was the one waiting on the user.
            if sessions[session] == .waiting {
                sessions[session] = .running
                openInstagram()
            }
        case "pause":
            if sessions[session] == .running {
                sessions[session] = .waiting
                closeAndReturn()
            }
        case "stop":
            if sessions.removeValue(forKey: session) != nil {
                closeAndReturn()
            }
        default:
            break
        }
    }

    // MARK: Browser

    private var browserURL: URL? { NSWorkspace.shared.urlForApplication(toOpen: instagramURL) }

    private func openInstagram() {
        guard !instagramOpen else { return }
        let browserID = browserURL.flatMap { Bundle(url: $0)?.bundleIdentifier }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != browserID,
           front.bundleIdentifier != Bundle.main.bundleIdentifier,
           let url = front.bundleURL {
            returnAppURL = url
        }
        instagramOpen = true
        NSWorkspace.shared.open(instagramURL)
    }

    private func closeAndReturn() {
        guard instagramOpen else { return }
        instagramOpen = false

        let target = returnAppURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeDesktopBundleID)
        if let target {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: target, configuration: config)
        }

        guard let browserURL, let browserID = Bundle(url: browserURL)?.bundleIdentifier else { return }
        let source = Self.closeScript(browserID: browserID)
        scriptQueue.async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error { NSLog("Vibe Scroll: close tab failed: \(error)") }
        }
    }

    private static func closeScript(browserID: String) -> String {
        // Safari and Chromium-family browsers (Chrome, Brave, Edge, Arc, ...)
        // share this tab model. Other browsers just fail quietly.
        """
        if application id "\(browserID)" is running then
            tell application id "\(browserID)"
                repeat with w in (every window)
                    try
                        close (every tab of w whose URL contains "instagram.com")
                    end try
                end repeat
            end tell
        end if
        """
    }
}

/// Writes the hook script and registers it in Claude Code's settings, so the
/// app works after being dropped into /Applications with no other setup.
enum HookInstaller {
    private static let script = #"""
    #!/bin/bash
    # Claude Code hook for Vibe Scroll. Usage: hook.sh <start|pause|resume|stop>
    # Appends "<event> <session-id>" to ~/.vibescroll/events.log, which the app reads.
    # Does nothing unless the app is running with the toggle on.
    D="$HOME/.vibescroll"
    [ -f "$D/enabled" ] || exit 0
    input=$(cat)
    # Ignore tool calls made by subagents; only the main session counts.
    case "$input" in *'"agent_id"'*) exit 0 ;; esac
    sid=$(printf '%s' "$input" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
    printf '%s %s\n' "$1" "${sid:-unknown}" >> "$D/events.log"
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

    static func install(into dir: URL) {
        let fm = FileManager.default
        let scriptURL = dir.appendingPathComponent("hook.sh")
        if (try? String(contentsOf: scriptURL, encoding: .utf8)) != script {
            try? script.write(to: scriptURL, atomically: true, encoding: .utf8)
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let claudeDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        guard fm.fileExists(atPath: claudeDir.path) else { return }  // Claude Code not installed
        let settingsURL = claudeDir.appendingPathComponent("settings.json")

        var root: [String: Any] = [:]
        let existed = fm.fileExists(atPath: settingsURL.path)
        if existed {
            // Never rewrite a settings file we cannot parse.
            guard let data = try? Data(contentsOf: settingsURL),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                NSLog("Vibe Scroll: could not read \(settingsURL.path); hooks not installed")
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
                "hooks": [["type": "command", "command": "\"$HOME/.vibescroll/hook.sh\" \(argument)"]]
            ]
            if let matcher { group["matcher"] = matcher }
            groups.append(group)
            hooks[event] = groups
            changed = true
        }
        guard changed else { return }

        let backupURL = claudeDir.appendingPathComponent("settings.json.vibescroll-backup")
        if existed, !fm.fileExists(atPath: backupURL.path) {
            try? fm.copyItem(at: settingsURL, to: backupURL)
        }
        root["hooks"] = hooks
        guard let data = try? JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        try? data.write(to: settingsURL, options: .atomic)
    }

    /// Removes everything `install` added, plus the login item and state folder.
    static func uninstall() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        try? SMAppService.mainApp.unregister()
        try? fm.removeItem(at: home.appendingPathComponent(".vibescroll"))
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "com.vibescroll.app")

        let settingsURL = home.appendingPathComponent(".claude/settings.json")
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
        guard let out = try? JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        try? out.write(to: settingsURL, options: .atomic)
    }
}

struct TogglePanel: View {
    @ObservedObject var controller: Controller

    var body: some View {
        Toggle("Vibe Scroll", isOn: $controller.enabled)
            .toggleStyle(.switch)
            .font(.headline)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(width: 200)
    }
}

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--uninstall") {
            HookInstaller.uninstall()
            return
        }
        VibeScrollApp.main()
    }
}

struct VibeScrollApp: App {
    @StateObject private var controller = Controller()

    var body: some Scene {
        MenuBarExtra {
            TogglePanel(controller: controller)
        } label: {
            Image(systemName: controller.enabled ? "infinity.circle.fill" : "infinity.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
