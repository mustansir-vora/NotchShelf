import AppKit
import SwiftUI

/// A coding agent NotchShelf can follow through its hook system.
enum AgentKind: String, CaseIterable, Identifiable {
    case claude, codex, cursor, antigravity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
        }
    }

    var symbol: String {
        switch self {
        case .claude: return "asterisk"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .cursor: return "cursorarrow.rays"
        case .antigravity: return "atom"
        }
    }

    /// Apps to bring forward when a session is clicked.
    var appBundleIDs: [String] {
        switch self {
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .codex: return []
        case .cursor: return ["com.todesktop.230313mzl4w4u92"]
        case .antigravity: return ["com.google.antigravity", "com.google.antigravity-ide"]
        }
    }

    /// The user-level hooks file NotchShelf adds its entries to.
    func configFile(home: URL) -> URL {
        switch self {
        case .claude: return home.appendingPathComponent(".claude/settings.json")
        case .codex: return home.appendingPathComponent(".codex/hooks.json")
        case .cursor: return home.appendingPathComponent(".cursor/hooks.json")
        case .antigravity: return home.appendingPathComponent(".gemini/config/hooks.json")
        }
    }

    private func configFolder(home: URL) -> URL {
        switch self {
        case .claude: return home.appendingPathComponent(".claude")
        case .codex: return home.appendingPathComponent(".codex")
        case .cursor: return home.appendingPathComponent(".cursor")
        case .antigravity: return home.appendingPathComponent(".gemini")
        }
    }

    func isInstalled(home: URL) -> Bool {
        FileManager.default.fileExists(atPath: configFolder(home: home).path)
            || appBundleIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    /// Hook events NotchShelf listens to. Only events where a hook that prints nothing (or "{}")
    /// leaves the agent's behaviour unchanged.
    var events: [String] {
        switch self {
        case .claude:
            return ["SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse",
                    "Notification", "Stop", "StopFailure", "SessionEnd"]
        case .codex:
            return ["SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "SessionEnd"]
        case .cursor:
            return ["sessionStart", "postToolUse", "stop", "sessionEnd"]
        case .antigravity:
            return ["SessionStart", "PreInvocation", "Stop"]
        }
    }

    /// Anything the user has to do after connecting.
    var connectNote: String? {
        switch self {
        case .codex: return "Codex runs new hooks only after you approve them: open Codex and type /hooks once."
        default: return nil
        }
    }
}

// MARK: - Hook files

/// Adds and removes NotchShelf's entries in agents' hook files. Everything else in a file is
/// kept; a file that can't be parsed is never touched; and the first time a file is changed a
/// copy of the original is saved beside it.
enum AgentHooks {
    /// Every command NotchShelf adds contains this, which is how its entries are found again.
    static let marker = "notchshelf-hook"

    static func forwarderURL(support: URL = Paths.support) -> URL {
        support.appendingPathComponent("notchshelf-hook")
    }

    /// The program hooks run. It hands the event to NotchShelf's local server in the
    /// background and exits at once, prints nothing (Claude Code would add printed text to
    /// the conversation) except "{}" for Antigravity, which reads hook output as JSON, and
    /// never changes what the agent does.
    static let forwarderScript = """
    #!/bin/sh
    # Written by NotchShelf. Passes a coding agent's hook event to NotchShelf so the notch can
    # show the agent's status. It never blocks or changes what the agent does.
    agent="$1"
    event="$2"
    body=$(cat)
    [ "$agent" = "antigravity" ] && printf '{}'
    dir="$HOME/Library/Application Support/NotchShelf"
    port=$(cat "$dir/server-port" 2>/dev/null)
    token=$(cat "$dir/server-token" 2>/dev/null)
    if [ -n "$port" ] && [ -n "$token" ]; then
      printf '%s' "$body" | /usr/bin/curl -s -m 2 -o /dev/null -X POST \\
        -H "X-NotchShelf-Token: $token" -H "Content-Type: application/json" \\
        --data-binary @- "http://127.0.0.1:$port/agent/$agent/$event" >/dev/null 2>&1 &
    fi
    exit 0

    """

    /// Writes the forwarder unless it's already there unchanged: macOS checks a new
    /// executable the first time it runs, so rewriting it would slow the next hook down.
    static func writeForwarder(to url: URL = forwarderURL()) throws {
        let data = Data(forwarderScript.utf8)
        let fm = FileManager.default
        if (try? Data(contentsOf: url)) != data {
            try data.write(to: url, options: .atomic)
        }
        if (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int != 0o755 {
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    static func command(_ agent: AgentKind, event: String, forwarder: URL) -> String {
        "\"\(forwarder.path)\" \(agent.rawValue) \(event)"
    }

    // MARK: JSON

    static func installing(_ agent: AgentKind, into original: [String: Any], forwarder: URL) -> [String: Any] {
        var json = uninstalling(agent, from: original)
        switch agent {
        case .claude, .codex:
            var hooks = json["hooks"] as? [String: Any] ?? [:]
            for event in agent.events {
                var groups = hooks[event] as? [Any] ?? []
                groups.append(["hooks": [["type": "command",
                                          "command": command(agent, event: event, forwarder: forwarder),
                                          "timeout": 5]]])
                hooks[event] = groups
            }
            json["hooks"] = hooks
        case .cursor:
            if json["version"] == nil { json["version"] = 1 }
            var hooks = json["hooks"] as? [String: Any] ?? [:]
            for event in agent.events {
                var list = hooks[event] as? [Any] ?? []
                list.append(["command": command(agent, event: event, forwarder: forwarder)])
                hooks[event] = list
            }
            json["hooks"] = hooks
        case .antigravity:
            // Antigravity's file is keyed by hook name; NotchShelf's entry is "notchshelf".
            var entry: [String: Any] = [:]
            for event in agent.events {
                entry[event] = [["type": "command", "command": command(agent, event: event, forwarder: forwarder),
                                 "timeout": 5]]
            }
            json["notchshelf"] = entry
        }
        return json
    }

    static func uninstalling(_ agent: AgentKind, from original: [String: Any]) -> [String: Any] {
        var json = original
        if agent == .antigravity {
            json.removeValue(forKey: "notchshelf")
            return json
        }
        guard var hooks = json["hooks"] as? [String: Any] else { return json }
        for (event, value) in hooks {
            guard let list = value as? [Any] else { continue }
            let kept: [Any] = list.compactMap { item in
                guard var entry = item as? [String: Any] else { return item }
                if let command = entry["command"] as? String {
                    return command.contains(marker) ? nil : item
                }
                if let inner = entry["hooks"] as? [Any] {
                    let others = inner.filter { !((($0 as? [String: Any])?["command"] as? String) ?? "").contains(marker) }
                    if others.count == inner.count { return item }
                    if others.isEmpty { return nil }
                    entry["hooks"] = others
                    return entry
                }
                return item
            }
            if kept.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = kept }
        }
        if hooks.isEmpty { json.removeValue(forKey: "hooks") } else { json["hooks"] = hooks }
        return json
    }

    static func isInstalled(_ agent: AgentKind, in json: [String: Any]) -> Bool {
        let part: Any? = agent == .antigravity ? json["notchshelf"] : json["hooks"]
        guard let part, JSONSerialization.isValidJSONObject(part),
              let data = try? JSONSerialization.data(withJSONObject: part),
              let text = String(data: data, encoding: .utf8) else { return false }
        return text.contains(marker)
    }

    // MARK: Files

    struct UnreadableFile: LocalizedError {
        let url: URL
        var errorDescription: String? {
            "\(url.path) isn't valid JSON, so NotchShelf left it alone. Fix or remove it and try again."
        }
    }

    /// The file's JSON, an empty object when it doesn't exist, or an error when it can't be parsed.
    static func read(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ [0x20, 0x0A, 0x0D, 0x09].contains($0) }) { return [:] }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UnreadableFile(url: url)
        }
        return json
    }

    static func backupURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".notchshelf-backup")
    }

    static func isConnected(_ agent: AgentKind, home: URL) -> Bool {
        (try? read(agent.configFile(home: home))).map { isInstalled(agent, in: $0) } ?? false
    }

    static func install(_ agent: AgentKind, home: URL, forwarder: URL = forwarderURL()) throws {
        let url = agent.configFile(home: home)
        let current = try read(url)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = backupURL(for: url)
        if fm.fileExists(atPath: url.path) && !fm.fileExists(atPath: backup.path) {
            try fm.copyItem(at: url, to: backup)
        }
        try write(installing(agent, into: current, forwarder: forwarder), to: url)
    }

    static func uninstall(_ agent: AgentKind, home: URL) throws {
        let url = agent.configFile(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let current = try read(url)
        guard isInstalled(agent, in: current) else { return }
        let remaining = uninstalling(agent, from: current)
        // A file NotchShelf created (no backup of an original) that's now empty goes away.
        let trivial = remaining.isEmpty || (remaining.count == 1 && remaining["version"] != nil)
        if trivial && !FileManager.default.fileExists(atPath: backupURL(for: url).path) {
            try FileManager.default.removeItem(at: url)
        } else {
            try write(remaining, to: url)
        }
    }

    private static func write(_ json: [String: Any], to url: URL) throws {
        var data = try JSONSerialization.data(withJSONObject: json,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        try data.write(to: url, options: .atomic)
        if let permissions = attributes?[.posixPermissions] {
            try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }
}

// MARK: - Sessions

struct AgentSession: Identifiable, Equatable {
    enum State: Equatable {
        /// Started, no prompt yet.
        case ready
        case working
        /// Asking for permission or a reply; the text says which.
        case needsYou(String)
        /// Finished its turn a while ago and is waiting for the next prompt.
        case waiting
        case done
        case failed
    }

    let id: String
    let agent: AgentKind
    var project: String
    var state: State
    var stateSince: Date
    var lastEvent: Date

    var label: String {
        switch state {
        case .ready: return "Ready"
        case .working: return "Working"
        case .needsYou(let reason): return reason
        case .waiting: return "Waiting for you"
        case .done: return "Done"
        case .failed: return "Stopped with an error"
        }
    }

    var tint: Color {
        switch state {
        case .ready, .waiting: return .white.opacity(0.55)
        case .working: return .cyan
        case .needsYou: return .orange
        case .done: return .green
        case .failed: return .red
        }
    }

    /// Order in the list: what needs you first, then what's running, then the rest.
    var rank: Int {
        switch state {
        case .needsYou: return 0
        case .working: return 1
        case .failed: return 2
        case .done: return 3
        case .waiting: return 4
        case .ready: return 5
        }
    }
}

enum AgentEvents {
    /// Applies one hook event to the sessions. Returns the session's new state, or nil when
    /// the session ended or the event changes nothing.
    @discardableResult
    static func apply(agent: AgentKind, event: String, payload: [String: Any],
                      to sessions: inout [AgentSession], now: Date) -> AgentSession.State? {
        let key = sessionKey(agent: agent, payload: payload)
        let index = sessions.firstIndex { $0.id == key }
        let name = event.lowercased()

        if name == "sessionend" {
            if let index { sessions.remove(at: index) }
            return nil
        }

        let current = index.map { sessions[$0].state }
        let next: AgentSession.State?
        switch name {
        case "sessionstart":
            next = .ready
        case "userpromptsubmit", "preinvocation", "posttooluse", "pretooluse", "beforesubmitprompt":
            next = .working
        case "permissionrequest":
            if let tool = payload["tool_name"] as? String, !tool.isEmpty {
                next = .needsYou("Wants to use \(tool)")
            } else {
                next = .needsYou("Wants permission")
            }
        case "notification":
            switch payload["notification_type"] as? String ?? "" {
            case "permission_prompt": next = .needsYou("Wants permission")
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input": next = .needsYou("Has a question")
            case "idle_prompt": next = current == .working ? nil : .waiting
            default: next = nil
            }
        case "stop", "agent-turn-complete":
            if (payload["fullyIdle"] as? Bool) == false {
                next = .working
            } else if (payload["status"] as? String) == "error" || payload["error"].map({ !($0 is NSNull) && "\($0)" != "" }) == true {
                next = .failed
            } else if (payload["status"] as? String) == "aborted" {
                next = .waiting
            } else {
                next = .done
            }
        case "stopfailure":
            next = .failed
        default:
            next = nil
        }

        let project = projectName(payload: payload) ?? agent.title
        if let index {
            sessions[index].lastEvent = now
            if !sessions[index].project.isEmpty, sessions[index].project == agent.title { sessions[index].project = project }
            if let next, next != sessions[index].state {
                sessions[index].state = next
                sessions[index].stateSince = now
            }
            return next
        }
        guard let next else { return nil }
        sessions.append(AgentSession(id: key, agent: agent, project: project, state: next, stateSince: now, lastEvent: now))
        return next
    }

    static func sessionKey(agent: AgentKind, payload: [String: Any]) -> String {
        for field in ["session_id", "conversation_id", "conversationId", "thread-id"] {
            if let value = payload[field] as? String, !value.isEmpty { return "\(agent.rawValue):\(value)" }
        }
        return "\(agent.rawValue):default"
    }

    static func projectName(payload: [String: Any]) -> String? {
        let paths = [payload["cwd"] as? String,
                     (payload["workspace_roots"] as? [String])?.first,
                     (payload["workspacePaths"] as? [String])?.first]
        guard let path = paths.compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? nil : name
    }
}

// MARK: - Tool

/// Shows what your coding agents are doing: working, waiting for permission or an answer, or
/// done. Each agent reports through its own hook system to NotchShelf's local server.
@MainActor
final class AgentStatusTool: NotchTool {
    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var connected: Set<AgentKind> = []
    /// The agent that just finished, shown with a tick for a few seconds.
    private var finished: (agent: AgentKind, until: Date)?
    private var cleanup: Timer?
    private var flashWork: DispatchWorkItem?
    /// Where agents keep their settings; self-tests point this at a temporary folder.
    var home = FileManager.default.homeDirectoryForCurrentUser
    var now: () -> Date = Date.init
    private let settings = AppSettings.shared
    /// How long a finished agent's tick stays beside the notch.
    var flashDuration: TimeInterval = 4

    init() {
        super.init(id: "agentStatus", title: "Coding agents", symbol: "sparkles.rectangle.stack",
                   summary: "See when Claude Code, Codex, Cursor or Antigravity is working, needs you, or is done.")
    }

    override func start() {
        super.start()
        LocalServer.shared.route("/agent/") { [weak self] path, body in
            self?.receive(path: path, body: body)
        }
        LocalServer.shared.acquire(id)
        try? AgentHooks.writeForwarder()
        refreshConnections()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeStale() }
        }
        RunLoop.main.add(timer, forMode: .common)
        cleanup = timer
        update()
    }

    override func stop() {
        LocalServer.shared.release(id)
        LocalServer.shared.removeRoute("/agent/")
        cleanup?.invalidate()
        cleanup = nil
        flashWork?.cancel()
        sessions = []
        finished = nil
        super.stop()
    }

    override func settingsChanged() { update() }

    /// Switching the tool off also takes NotchShelf's hooks back out of the agents' files.
    override func switchedOff() { disconnectAll() }

    func disconnectAll() {
        var removed: [String] = []
        for agent in connected {
            if (try? AgentHooks.uninstall(agent, home: home)) != nil { removed.append(agent.title) }
        }
        refreshConnections()
        if !removed.isEmpty {
            HUDCenter.shared.message("Removed NotchShelf's hooks from \(removed.sorted().joined(separator: ", "))",
                                     symbol: "link.badge.plus", duration: 2.5)
        }
    }

    func refreshConnections() {
        let now = Set(AgentKind.allCases.filter { AgentHooks.isConnected($0, home: home) })
        if now != connected { connected = now }
    }

    func connect(_ agent: AgentKind) throws {
        try AgentHooks.writeForwarder()
        try AgentHooks.install(agent, home: home)
        refreshConnections()
    }

    func disconnect(_ agent: AgentKind) throws {
        try AgentHooks.uninstall(agent, home: home)
        refreshConnections()
    }

    /// One event from the local server: the path is "<agent>/<event>".
    func receive(path: String, body: Data) {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, let agent = AgentKind(rawValue: parts[0]) else { return }
        let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let state = AgentEvents.apply(agent: agent, event: parts[1], payload: payload, to: &sessions, now: now())
        if state == .done {
            finished = (agent, now().addingTimeInterval(flashDuration))
            flashWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.finished = nil
                    self?.update()
                }
            }
            flashWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + flashDuration, execute: work)
        } else if case .needsYou? = state {
            Haptics.play(.levelChange)
        }
        update()
    }

    /// Sessions sorted for display.
    var sortedSessions: [AgentSession] {
        sessions.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.lastEvent > $1.lastEvent }
    }

    private func removeStale() {
        let current = now()
        let kept = sessions.filter { session in
            let age = current.timeIntervalSince(session.lastEvent)
            switch session.state {
            case .working, .needsYou: return age < 3 * 3600
            default: return age < 30 * 60
            }
        }
        if kept != sessions { sessions = kept }
        update()
    }

    private func update() {
        guard isRunning, settings.agentsShowInNotch else {
            if liveActivity != nil { liveActivity = nil }
            return
        }
        let next: LiveActivity?
        let needing = sessions.filter { if case .needsYou = $0.state { return true } else { return false } }
        let working = sessions.filter { $0.state == .working }
        if let first = needing.max(by: { $0.stateSince < $1.stateSince }) {
            next = LiveActivity(toolID: id, priority: ActivityPriority.agentNeedsYou,
                                leading: .symbol(first.agent.symbol, .orange),
                                trailing: .symbol("hand.raised.fill", .orange, pulse: true))
        } else if let finished, finished.until > now() {
            next = LiveActivity(toolID: id, priority: ActivityPriority.agentFinished,
                                leading: .symbol(finished.agent.symbol, .green),
                                trailing: .symbol("checkmark.circle.fill", .green))
        } else if let first = working.first {
            next = LiveActivity(toolID: id, priority: ActivityPriority.agentWorking,
                                leading: .symbol(first.agent.symbol, .white.opacity(0.85)),
                                trailing: working.count > 1 ? .text("\(working.count)", .cyan) : .dot(.cyan, pulse: true))
        } else {
            next = nil
        }
        if next != liveActivity { liveActivity = next }
    }

    func open(_ session: AgentSession) {
        for bundle in session.agent.appBundleIDs {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first {
                app.activate()
                return
            }
        }
    }

    override func makePanel() -> AnyView { AnyView(AgentStatusPanel(tool: self)) }
    override func makeSettings() -> AnyView? { AnyView(AgentStatusSettings(tool: self)) }
}

private struct AgentStatusPanel: View {
    @ObservedObject var tool: AgentStatusTool

    var body: some View {
        VStack(spacing: 6) {
            ToolTileHeader(symbol: "sparkles.rectangle.stack", title: "Coding agents") {
                if !tool.sessions.isEmpty {
                    Text("\(tool.sessions.count)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            if tool.sessions.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: tool.connected.isEmpty ? "link" : "moon.zzz")
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(0.3))
                    Text(tool.connected.isEmpty ? "Connect your agents in Settings › Tools" : "No agent sessions right now")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 3) {
                        ForEach(tool.sortedSessions) { session in
                            AgentRow(session: session) { tool.open(session) }
                        }
                    }
                }
            }
        }
    }
}

private struct AgentRow: View {
    let session: AgentSession
    let action: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: session.agent.symbol)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(session.tint)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(session.project)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(session.label)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(session.tint)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(session.stateSince, style: .relative)
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.35))
                    .lineLimit(1)
                    .frame(maxWidth: 54, alignment: .trailing)
            }
            .padding(.horizontal, 6)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(session.tint.opacity(hovering ? 0.18 : 0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(session.agent.title) · \(session.project)")
    }
}

private struct AgentStatusSettings: View {
    @ObservedObject var tool: AgentStatusTool
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        ForEach(AgentKind.allCases) { agent in
            let connected = tool.connected.contains(agent)
            let installed = agent.isInstalled(home: tool.home)
            HStack(spacing: 10) {
                Image(systemName: agent.symbol)
                    .frame(width: 22)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.title)
                    Text(connected ? "Connected" : (installed ? "Not connected" : "Not found on this Mac"))
                        .font(.caption)
                        .foregroundStyle(connected ? .green : .secondary)
                }
                Spacer()
                if connected {
                    Button("Disconnect") { run { try tool.disconnect(agent) } }
                } else {
                    Button("Connect…") { confirmConnect(agent) }
                }
            }
        }
        Toggle("Show agent status beside the notch", isOn: $settings.agentsShowInNotch)
        Text("Connecting adds a few hook entries to the agent's own settings file, which pass each event to NotchShelf on this Mac. They don't change what the agent does. Disconnecting, or switching this tool off, takes them out again.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func confirmConnect(_ agent: AgentKind) {
        let file = agent.configFile(home: tool.home)
        let alert = NSAlert()
        alert.messageText = "Connect \(agent.title)?"
        var text = "NotchShelf will add hooks for \(agent.events.joined(separator: ", ")) to \(file.path.replacingOccurrences(of: tool.home.path, with: "~"))."
        text += " Everything else in the file stays as it is"
        text += FileManager.default.fileExists(atPath: file.path) ? ", and a copy of the original is saved beside it." : "."
        if let note = agent.connectNote { text += "\n\n" + note }
        alert.informativeText = text
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run { try tool.connect(agent) }
    }

    private func run(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            FileActions.showError(error)
        }
    }
}
