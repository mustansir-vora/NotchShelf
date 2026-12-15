import AppKit
import Carbon.HIToolbox

/// Self-tests for the Tools framework: focus timer, system stats, shortcuts, the local
/// server, and coding-agent hooks. Agent hook files are only ever written in temporary
/// folders here, never in the real ~/.claude, ~/.codex, ~/.cursor or ~/.gemini.
extension SelfTest {
    static func toolTests() async {
        focusTimerTests()
        await systemStatsTests()
        await shortcutTests()
        await localServerTests()
        agentHookFileTests()
        agentEventTests()
        await agentEndToEndTests()
    }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// Runs a shell command off the main thread (the local server answers on it).
    private static func shell(_ command: String, stdin: String = "") async -> (status: Int32, output: String, seconds: Double) {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let start = Date()
            do { try process.run() } catch { return (-1, "", 0) }
            input.fileHandleForWriting.write(Data(stdin.utf8))
            try? input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self), Date().timeIntervalSince(start))
        }.value
    }

    private static func text(of piece: LiveActivity.Piece?) -> String? {
        if case .text(let value, _)? = piece { return value }
        return nil
    }

    // MARK: Focus timer

    private static func focusTimerTests() {
        let settings = AppSettings.shared
        let timer = FocusTimerTool()
        timer.announces = false
        var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)
        timer.now = { clock }
        timer.start()
        let work = timer.duration(of: .work)
        report("focus timer starts paused at the full focus length, with nothing beside the notch",
               !timer.ticking && timer.remaining == work && timer.liveActivity == nil)

        timer.resume()
        clock += 61
        timer.tick()
        let shown = timer.liveActivity
        report("it counts down from its end time and shows a ring and the time beside the notch",
               abs(timer.remaining - (work - 61)) < 0.01 && shown?.priority == ActivityPriority.timer
                   && text(of: shown?.trailing) == FocusTimerTool.clock(work - 61),
               text(of: shown?.trailing) ?? "nothing shown")

        timer.pause()
        clock += 300
        timer.tick()
        report("pausing holds the time", abs(timer.remaining - (work - 61)) < 0.01 && !timer.ticking && timer.liveActivity != nil)

        timer.resume()
        clock += 6 * 3600  // e.g. the Mac slept through the end
        timer.tick()
        report("a focus session that runs out (even across sleep) counts and moves to a short break",
               timer.phase == .shortBreak && timer.completed == 1 && timer.ticking == settings.focusAutoStart)
        timer.pause()
        timer.skip()
        report("skipping a break goes back to focus at full length", timer.phase == .work && timer.remaining == work)

        let rounds = max(1, settings.focusSessionsPerRound)
        for _ in 1..<rounds {
            timer.resume()
            clock += 6 * 3600
            timer.tick()
            timer.pause()
            if timer.phase == .shortBreak { timer.skip() }
        }
        report("after \(rounds) focus sessions comes a long break", timer.phase == .longBreak && timer.completed == rounds)
        timer.skip()
        timer.resume()
        clock += 10
        timer.skip()
        report("skipping a focus session part-way doesn't count it", timer.phase == .shortBreak && timer.completed == 0)

        timer.stop()
        report("switching the timer off clears it", !timer.isRunning && timer.liveActivity == nil && timer.phase == .work)
    }

    // MARK: System stats

    private static func systemStatsTests() async {
        let sampler = SystemSampler()
        let first = sampler.sample()
        await wait(0.6)
        let second = sampler.sample()
        report("system stats: CPU and memory readings are sensible",
               first.cpu == 0 && (0...1).contains(second.cpu) && second.memoryUsed > 0 && second.memoryUsed < second.memoryTotal,
               String(format: "CPU %.0f%%, memory %@ of %@", second.cpu * 100,
                      SystemSampler.bytes(Int64(second.memoryUsed)), SystemSampler.bytes(Int64(second.memoryTotal))))
        report("network and disk counters are readable",
               SystemSampler.networkBytes() != nil && second.diskTotal > 0 && second.diskFree > 0 && second.diskFree < second.diskTotal,
               "\(SystemSampler.bytes(second.diskFree)) free of \(SystemSampler.bytes(second.diskTotal)), ↓ \(SystemSampler.rate(second.downRate))")
        report("rates read naturally",
               SystemSampler.rate(999) == "999 B/s" && SystemSampler.rate(1_500) == "1.5 KB/s"
                   && SystemSampler.rate(150_000) == "150 KB/s" && SystemSampler.rate(2_340_000) == "2.3 MB/s")

        let stats = SystemStatsTool()
        stats.start()
        let readout = AppSettings.shared.statsShowInNotch
        let idle = stats.isSampling == readout
        stats.isVisible = true
        let sampling = stats.isSampling && stats.sample != nil
        stats.isVisible = false
        let after = stats.isSampling == readout
        stats.stop()
        report("stats sample only while the tile is on screen (or the readout is on)",
               idle && sampling && after && !stats.isSampling)
    }

    // MARK: Shortcuts

    private static func shortcutTests() async {
        func key(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags) -> Shortcut? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters,
                             isARepeat: false, keyCode: UInt16(code)).flatMap(Shortcut.init(event:))
        }
        let commandShiftK = key(kVK_ANSI_K, "k", [.command, .shift])
        report("a recorded shortcut reads like a menu item",
               commandShiftK?.display == "⇧⌘K" && commandShiftK?.modifiers == cmdKey | shiftKey
                   && key(kVK_Space, " ", [.control, .option])?.display == "⌃⌥Space",
               commandShiftK?.display ?? "nil")
        report("a bare letter is refused; a function key alone is fine",
               key(kVK_ANSI_K, "k", []) == nil && key(kVK_F5, "\u{F708}", [])?.display == "F5")

        let center = ShortcutCenter.shared
        let id = "selftest.shortcut"
        let hyper = cmdKey | optionKey | controlKey | shiftKey
        var fired = 0
        center.register(.init(id: id, title: "Self-test", defaultShortcut: Shortcut(keyCode: kVK_F19, modifiers: hyper, display: "⌃⌥⇧⌘F19"),
                              isActive: { true }, handler: { fired += 1 }))
        let liveByDefault = center.isLive(id)
        // Use the clipboard's shortcut as it is now: the person may have changed it.
        let clash = center.shortcut(for: "clipboard.panel").flatMap { center.owner(of: $0, except: id)?.id }
        center.setShortcut(Shortcut(keyCode: kVK_F18, modifiers: hyper, display: "⌃⌥⇧⌘F18"), for: id)
        let changed = center.shortcut(for: id)?.keyCode == kVK_F18 && center.isLive(id)

        // Press the shortcut for real, as a keyboard would (function keys carry the Fn flag),
        // then change it to a letter and press that. Posting key events needs Accessibility,
        // which only the copy in /Applications has, launched with `open`.
        var presses: [Int]?
        if !realInputAllowed {
            skip("pressing a shortcut runs its action once", realInputReason)
        } else if CGPreflightPostEventAccess() {
            func press(_ code: Int, _ flags: CGEventFlags) async -> Int {
                let before = fired
                let source = CGEventSource(stateID: .hidSystemState)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
                    event?.flags = flags
                    event?.post(tap: .cghidEventTap)
                }
                await wait(0.5)
                return fired - before
            }
            let hyperFlags: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
            let functionKey = await press(kVK_F18, hyperFlags.union(.maskSecondaryFn))
            center.setShortcut(Shortcut(keyCode: kVK_ANSI_J, modifiers: hyper, display: "⌃⌥⇧⌘J"), for: id)
            let letter = await press(kVK_ANSI_J, hyperFlags)
            presses = [functionKey, letter]
        }

        center.setShortcut(nil, for: id)
        let cleared = center.shortcut(for: id) == nil && !center.isLive(id)
        center.resetShortcut(for: id)
        let reset = center.shortcut(for: id)?.keyCode == kVK_F19
        center.unregister(id)
        center.resetShortcut(for: id)

        report("shortcuts register, change, clear and go back to their default",
               liveByDefault && changed && cleared && reset)
        report("Settings can tell when a shortcut is already taken", clash == "clipboard.panel", clash ?? "no owner found")
        if let presses {
            report("pressing a shortcut runs its action once, after a change too", presses == [1, 1],
                   "⌃⌥⇧⌘F18 ran \(presses[0])×, ⌃⌥⇧⌘J ran \(presses[1])×")
        } else if realInputAllowed {
            skip("pressing a shortcut runs its action", "this copy can't post key events (run the installed app with open)")
        }
        let clipboardOn = AppSettings.shared.clipboardEnabled && AppSettings.shared.clipboardHotkey
        report("the clipboard shortcut still follows its switch", center.isLive("clipboard.panel") == clipboardOn)
    }

    // MARK: Local server

    private static func localServerTests() async {
        let partial = HTTPRequest(Data("POST /x HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc".utf8))
        let whole = HTTPRequest(Data("POST /x HTTP/1.1\r\nContent-Length: 3\r\nX-A: b\r\n\r\nabc".utf8))
        report("requests are read only once they've fully arrived",
               partial == nil && whole?.body == Data("abc".utf8) && whole?.headers["x-a"] == "b" && whole?.path == "/x")

        let server = LocalServer.shared
        var received: [(path: String, body: Data)] = []
        server.route("/selftest/") { path, body in received.append((path, body)) }
        server.acquire("selftest")
        for _ in 0..<30 where server.port == nil { await wait(0.1) }
        guard let port = server.port else {
            report("local server starts", false)
            return
        }
        let savedPort = try? String(contentsOf: LocalServer.portFile, encoding: .utf8)
        let permissions = (try? FileManager.default.attributesOfItem(atPath: LocalServer.tokenFile.path))?[.posixPermissions] as? Int
        report("local server listens on 127.0.0.1 and saves its port and a private token",
               savedPort == String(port) && permissions == 0o600 && server.token.count >= 32, "port \(port)")

        let base = "http://127.0.0.1:\(port)"
        func status(_ arguments: String) async -> String {
            await shell("/usr/bin/curl -s -m 3 -o /dev/null -w '%{http_code}' \(arguments)").output
        }
        let header = "-H 'X-NotchShelf-Token: \(server.token)'"
        let good = await status("-X POST \(header) --data-binary '{\"a\":1}' \(base)/selftest/ping")
        let noToken = await status("-X POST --data-binary x \(base)/selftest/ping")
        let wrongToken = await status("-X POST -H 'X-NotchShelf-Token: nope' --data-binary x \(base)/selftest/ping")
        let get = await status("\(header) \(base)/selftest/ping")
        let unknown = await status("-X POST \(header) --data-binary x \(base)/elsewhere")
        report("only POSTs carrying the token get through",
               good == "204" && noToken == "401" && wrongToken == "401" && get == "405" && unknown == "404",
               "\(good) \(noToken) \(wrongToken) \(get) \(unknown)")
        report("a request reaches its handler with its body",
               received.count == 1 && received.first?.path == "ping" && received.first?.body == Data("{\"a\":1}".utf8))

        let address = await shell("/usr/sbin/ipconfig getifaddr en0 || /usr/sbin/ipconfig getifaddr en1").output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty {
            let outside = await status("-X POST \(header) --data-binary x http://\(address):\(port)/selftest/ping")
            report("the server can't be reached from the network", outside == "000", "\(address) → \(outside)")
        }

        server.release("selftest")
        server.removeRoute("/selftest/")
        let othersNeedIt = ToolCenter.shared.agents.isRunning
        report("the server stops when nothing needs it",
               othersNeedIt || (!server.isRunning && !FileManager.default.fileExists(atPath: LocalServer.portFile.path)))
    }

    // MARK: Agent hook files

    private static func agentHookFileTests() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("NotchShelfHooks-\(UUID().uuidString.prefix(6))")
        defer { try? fm.removeItem(at: root) }
        let forwarder = URL(fileURLWithPath: "/Users/Someone/Library/Application Support/NotchShelf/notchshelf-hook")
        func count(_ text: String, in url: URL) -> Int {
            ((try? String(contentsOf: url, encoding: .utf8)) ?? "").components(separatedBy: text).count - 1
        }

        // Fresh homes: every agent's file is created with one entry per event.
        let fresh = root.appendingPathComponent("fresh")
        var created = true
        for agent in AgentKind.allCases {
            do { try AgentHooks.install(agent, home: fresh, forwarder: forwarder) } catch { created = false }
        }
        let claude = (try? AgentHooks.read(AgentKind.claude.configFile(home: fresh))) ?? [:]
        let claudeHooks = claude["hooks"] as? [String: Any] ?? [:]
        let stop = ((claudeHooks["Stop"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first
        report("Claude Code gets one command hook per event, with the path quoted",
               created && claudeHooks.count == AgentKind.claude.events.count && stop?["type"] as? String == "command"
                   && stop?["command"] as? String == "\"\(forwarder.path)\" claude Stop" && stop?["timeout"] as? Int == 5,
               stop?["command"] as? String ?? "missing")
        let codex = (try? AgentHooks.read(AgentKind.codex.configFile(home: fresh))) ?? [:]
        let cursor = (try? AgentHooks.read(AgentKind.cursor.configFile(home: fresh))) ?? [:]
        let cursorStop = ((cursor["hooks"] as? [String: Any])?["stop"] as? [[String: Any]])?.first
        let gemini = (try? AgentHooks.read(AgentKind.antigravity.configFile(home: fresh))) ?? [:]
        let geminiStart = ((gemini["notchshelf"] as? [String: Any])?["SessionStart"] as? [[String: Any]])?.first
        report("Codex, Cursor and Antigravity get entries in their own formats",
               (codex["hooks"] as? [String: Any])?.count == AgentKind.codex.events.count
                   && cursor["version"] as? Int == 1 && cursorStop?["command"] as? String == "\"\(forwarder.path)\" cursor stop"
                   && geminiStart?["type"] as? String == "command"
                   && (geminiStart?["command"] as? String)?.hasSuffix("antigravity SessionStart") == true)
        report("files NotchShelf created get no backup",
               AgentKind.allCases.allSatisfy { !fm.fileExists(atPath: AgentHooks.backupURL(for: $0.configFile(home: fresh)).path) })
        for agent in AgentKind.allCases { try? AgentHooks.uninstall(agent, home: fresh) }
        report("disconnecting removes files NotchShelf created",
               AgentKind.allCases.allSatisfy { !fm.fileExists(atPath: $0.configFile(home: fresh).path) })

        // A home with the user's own settings: nothing of theirs changes.
        let existingHome = root.appendingPathComponent("existing")
        let settingsURL = AgentKind.claude.configFile(home: existingHome)
        let original: [String: Any] = [
            "model": "opus",
            "permissions": ["allow": ["Bash(ls:*)"]],
            "hooks": ["Stop": [["matcher": "", "hooks": [["type": "command", "command": "say done"]]]]],
        ]
        try? fm.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let originalData = try? JSONSerialization.data(withJSONObject: original, options: .prettyPrinted)
        try? originalData?.write(to: settingsURL)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)
        try? AgentHooks.install(.claude, home: existingHome, forwarder: forwarder)
        try? AgentHooks.install(.claude, home: existingHome, forwarder: forwarder)
        let merged = (try? AgentHooks.read(settingsURL)) ?? [:]
        let stopGroups = ((merged["hooks"] as? [String: Any])?["Stop"] as? [Any])?.count
        report("connecting keeps the user's settings and hooks, and twice adds nothing twice",
               merged["model"] as? String == "opus" && stopGroups == 2
                   && count(AgentHooks.marker, in: settingsURL) == AgentKind.claude.events.count)
        let backup = AgentHooks.backupURL(for: settingsURL)
        report("the original file is backed up once", (try? Data(contentsOf: backup)) == originalData)
        try? AgentHooks.uninstall(.claude, home: existingHome)
        let restored = (try? AgentHooks.read(settingsURL)) ?? [:]
        let permissions = (try? fm.attributesOfItem(atPath: settingsURL.path))?[.posixPermissions] as? Int
        report("disconnecting leaves exactly the user's settings, with the file's permissions",
               NSDictionary(dictionary: restored).isEqual(to: original) && permissions == 0o600)

        // One group holding both a user hook and NotchShelf's: only NotchShelf's goes.
        let mixed: [String: Any] = ["hooks": ["Stop": [["hooks": [
            ["type": "command", "command": "say hi"],
            ["type": "command", "command": "\"/x/notchshelf-hook\" claude Stop"],
        ]]]]]
        let cleaned = AgentHooks.uninstalling(.claude, from: mixed)
        let left = (((cleaned["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])
        report("a shared hook group keeps the user's command", left?.count == 1 && left?.first?["command"] as? String == "say hi")

        // Antigravity: other named hooks stay.
        let antigravity: [String: Any] = ["mine": ["Stop": [["type": "command", "command": "echo hi"]]]]
        let withOurs = AgentHooks.installing(.antigravity, into: antigravity, forwarder: forwarder)
        let without = AgentHooks.uninstalling(.antigravity, from: withOurs)
        report("Antigravity's other hooks are left alone",
               withOurs.count == 2 && NSDictionary(dictionary: without).isEqual(to: antigravity))

        // A file that isn't valid JSON is never touched.
        let brokenHome = root.appendingPathComponent("broken")
        let cursorURL = AgentKind.cursor.configFile(home: brokenHome)
        try? fm.createDirectory(at: cursorURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("{ \"version\": 1, oops".utf8).write(to: cursorURL)
        var threw = false
        do { try AgentHooks.install(.cursor, home: brokenHome, forwarder: forwarder) } catch { threw = true }
        report("a hooks file that isn't valid JSON is left untouched",
               threw && (try? String(contentsOf: cursorURL, encoding: .utf8)) == "{ \"version\": 1, oops")
    }

    // MARK: Agent sessions

    private static func agentEventTests() {
        var sessions: [AgentSession] = []
        let now = Date()
        func send(_ agent: AgentKind, _ event: String, _ payload: [String: Any]) -> AgentSession.State? {
            AgentEvents.apply(agent: agent, event: event, payload: payload, to: &sessions, now: now)
        }
        let id = ["session_id": "a"]
        var trail: [String] = []
        func note(_ state: AgentSession.State?) { trail.append(state.map { "\($0)" } ?? "nil") }
        note(send(.claude, "SessionStart", ["session_id": "a", "cwd": "/Users/x/Projects/alpha"]))
        let started = sessions.first?.state == .ready && sessions.first?.project == "alpha"
        note(send(.claude, "UserPromptSubmit", id))
        let working = sessions.first?.state == .working
        note(send(.claude, "PermissionRequest", ["session_id": "a", "tool_name": "Bash"]))
        let asking = sessions.first?.state == .needsYou("Wants to use Bash")
        note(send(.claude, "PostToolUse", id))
        let resumed = sessions.first?.state == .working
        note(send(.claude, "Stop", id))
        let done = sessions.first?.state == .done
        note(send(.claude, "Notification", ["session_id": "a", "notification_type": "idle_prompt"]))
        let idle = sessions.first?.state == .waiting
        note(send(.claude, "Notification", ["session_id": "a", "notification_type": "elicitation_dialog"]))
        let question = sessions.first?.state == .needsYou("Has a question")
        note(send(.claude, "StopFailure", id))
        let failed = sessions.first?.state == .failed
        _ = send(.claude, "SessionEnd", id)
        report("a Claude Code session goes ready → working → needs you → working → done → waiting, and ends",
               started && working && asking && resumed && done && idle && question && failed && sessions.isEmpty,
               trail.joined(separator: " → "))

        _ = send(.cursor, "postToolUse", ["conversation_id": "c", "workspace_roots": ["/w/beta"]])
        let cursorWorking = sessions.first { $0.agent == .cursor }
        _ = send(.cursor, "stop", ["conversation_id": "c", "status": "error"])
        let cursorFailed = sessions.first { $0.agent == .cursor }?.state == .failed
        _ = send(.antigravity, "PreInvocation", ["conversationId": "g", "workspacePaths": ["/w/gamma"]])
        _ = send(.antigravity, "Stop", ["conversationId": "g", "fullyIdle": false])
        let stillGoing = sessions.first { $0.agent == .antigravity }?.state == .working
        _ = send(.antigravity, "Stop", ["conversationId": "g", "fullyIdle": true])
        let gamma = sessions.first { $0.agent == .antigravity }
        report("Cursor and Antigravity sessions are tracked separately, with their project names",
               cursorWorking?.project == "beta" && cursorWorking?.state == .working && cursorFailed
                   && stillGoing && gamma?.state == .done && gamma?.project == "gamma" && sessions.count == 2)
        let ignored = send(.codex, "Notification", ["session_id": "z", "notification_type": "something_else"])
        report("an event that says nothing new doesn't create a session", ignored == nil && sessions.count == 2)
    }

    // MARK: End to end

    /// Turns the agent tool on with hooks in a temporary home, runs a hook exactly as an agent
    /// would, and checks the event reaches the notch. Restores everything afterwards.
    private static func agentEndToEndTests() async {
        let fm = FileManager.default
        let settings = AppSettings.shared
        let center = ToolCenter.shared
        let agents = center.agents
        let timer = center.focusTimer
        let notch = AppModel.shared.notch
        let savedEnabled = settings.enabledTools
        let savedHome = agents.home
        let savedFlash = agents.flashDuration
        let home = fm.temporaryDirectory.appendingPathComponent("NotchShelfAgentHome-\(UUID().uuidString.prefix(6))")
        defer { try? fm.removeItem(at: home) }

        agents.home = home
        agents.flashDuration = 1
        // A real call in progress would outrank the agent here; the meeting tool comes back
        // with the rest of the switched-on tools at the end.
        if settings.enabledTools.contains(center.meeting.id) {
            settings.enabledTools.removeAll { $0 == center.meeting.id }
            center.sync()
        }
        if !settings.enabledTools.contains(agents.id) { center.setEnabled(agents, true) }
        for _ in 0..<30 where LocalServer.shared.port == nil { await wait(0.1) }
        report("switching coding agents on starts the local server", agents.isRunning && LocalServer.shared.isRunning)

        do { try agents.connect(.claude) } catch { report("connect Claude Code (temporary home)", false, "\(error)") }
        report("connecting Claude Code adds its hooks", agents.connected == [.claude])

        let json = (try? AgentHooks.read(AgentKind.claude.configFile(home: home))) ?? [:]
        func command(_ event: String) -> String? {
            ((((json["hooks"] as? [String: Any])?[event] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        }
        func session() -> AgentSession? { agents.sessions.first { $0.id == "claude:e2e" } }
        func notchTool() -> LiveActivity? {
            if case .tool(let activity) = notch.vm.activity { return activity }
            return nil
        }
        let timing = home.appendingPathComponent("hook-time")
        /// Runs the hook as the agent would. `seconds` is how long the hook itself took,
        /// timed by the shell (launching a process from here adds its own delay).
        func fire(_ event: String, _ extra: String = "") async -> (status: Int32, output: String, seconds: Double) {
            guard let command = command(event) else { return (-1, "", 0) }
            let body = "{\"session_id\":\"e2e\",\"cwd\":\"/tmp/notchshelf-demo\",\"hook_event_name\":\"\(event)\"\(extra)}"
            let result = await shell("TIMEFORMAT=%R; { time \(command) ; } 2>\"\(timing.path)\"", stdin: body)
            let seconds = (try? String(contentsOf: timing, encoding: .utf8))
                .flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 99
            return (result.status, result.output, seconds)
        }
        func waitFor(_ condition: () -> Bool) async {
            for _ in 0..<30 where !condition() { await wait(0.1) }
        }

        // The first run of a script can include macOS checking it; time the ones after.
        let firstRun = await fire("SessionStart")
        let prompt = await fire("UserPromptSubmit")
        report("the hook prints nothing and returns at once",
               firstRun.output.isEmpty && prompt.status == 0 && prompt.output.isEmpty && prompt.seconds < 0.1,
               String(format: "%.0f ms (first run %.0f ms)", prompt.seconds * 1000, firstRun.seconds * 1000))
        await waitFor { session()?.state == .working }
        report("the event reaches NotchShelf: the session is working", session()?.state == .working && session()?.project == "notchshelf-demo")

        _ = await fire("PermissionRequest", ",\"tool_name\":\"Bash\"")
        await waitFor { notchTool()?.priority == ActivityPriority.agentNeedsYou }
        let asking = notchTool()
        report("a permission request shows beside the notch", asking?.toolID == agents.id && asking?.priority == ActivityPriority.agentNeedsYou,
               "\(notch.vm.activity)")

        // The focus timer outranks an agent that's working.
        _ = await fire("PostToolUse")
        if !settings.enabledTools.contains(timer.id) { center.setEnabled(timer, true) }
        await wait(0.2)
        timer.announces = false
        timer.resume()
        await waitFor { notchTool()?.toolID == timer.id }
        let timerShown = notchTool()?.toolID == timer.id
        timer.reset()
        await waitFor { notchTool()?.toolID == agents.id }
        let musicPlaying = settings.mediaEnabled && settings.mediaLiveActivity && AppModel.shared.media.isPlaying
        report("the notch shows the most urgent activity: a running timer over a working agent",
               timerShown && (notchTool()?.toolID == agents.id || musicPlaying),
               musicPlaying ? "music playing, so it shows after the timer" : "")
        timer.announces = true

        _ = await fire("Stop")
        await waitFor { notchTool()?.priority == ActivityPriority.agentFinished }
        let finished = notchTool()?.priority == ActivityPriority.agentFinished
        await wait(1.4)
        report("a finished agent shows a tick for a moment, then the notch clears",
               finished && session()?.state == .done && notchTool()?.toolID != agents.id)

        let antigravity = await shell("\"\(AgentHooks.forwarderURL().path)\" antigravity Stop", stdin: "{\"conversationId\":\"x\"}")
        report("Antigravity's hook prints the empty JSON it expects", antigravity.output == "{}" && antigravity.status == 0)

        // Switching the tool off takes the hooks back out.
        center.setEnabled(agents, false)
        await wait(0.2)
        report("switching coding agents off removes its hooks and stops the server",
               !fm.fileExists(atPath: AgentKind.claude.configFile(home: home).path) && !agents.isRunning
                   && !LocalServer.shared.isRunning)

        agents.home = savedHome
        agents.flashDuration = savedFlash
        settings.enabledTools = savedEnabled
        center.sync()
    }
}
