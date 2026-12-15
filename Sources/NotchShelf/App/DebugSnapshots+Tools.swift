import AppKit
import SwiftUI

/// `NOTCHSHELF_SNAPSHOT_DIR=… NOTCHSHELF_SNAPSHOT_SET=tools NotchShelf` renders the Tools
/// framework: live activities beside the notch, the Tools tab, the new clipboard rows and the
/// Tools and Privacy settings. Agent sessions come from made-up events (no hooks are
/// installed) and the clipboard rows from a temporary demo history.
extension DebugSnapshots {
    static func toolSnapshots(model: AppModel, dir: URL) async {
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        let notch = model.notch
        let settings = AppSettings.shared
        let center = ToolCenter.shared
        let agents = center.agents
        let timer = center.focusTimer
        let savedEnabled = settings.enabledTools
        let savedStats = settings.statsShowInNotch
        let savedHome = agents.home
        let savedWatch = settings.captureWatchScreenshots
        settings.captureWatchScreenshots = false
        defer { settings.captureWatchScreenshots = savedWatch }
        let older = [center.focusTimer, center.stats, center.agents].map(\.id)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfSnapshotHome")
        agents.home = home
        model.media.debugShow(nil)
        await wait(0.5)

        settings.enabledTools = older
        center.sync()
        await wait(0.3)
        func event(_ agent: String, _ name: String, _ payload: [String: Any]) {
            let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
            agents.receive(path: "\(agent)/\(name)", body: body)
        }
        event("claude", "UserPromptSubmit", ["session_id": "1", "cwd": "/Users/me/Projects/notchshelf"])
        event("cursor", "postToolUse", ["conversation_id": "2", "workspace_roots": ["/Users/me/Sites/website"]])
        event("antigravity", "PreInvocation", ["conversationId": "3", "workspacePaths": ["/Users/me/research"]])
        event("antigravity", "Stop", ["conversationId": "3", "fullyIdle": true])
        event("cursor", "PermissionRequest", ["conversation_id": "2", "tool_name": "Shell"])
        await wait(0.5)

        timer.announces = false
        timer.resume()
        await wait(1.2)
        snap(notch.debugContentView, to: dir, name: "20-collapsed-focus-timer")

        notch.expand(tab: .tools, pin: true)
        notch.lockInteraction()
        await wait(1.2)
        snap(notch.debugContentView, to: dir, name: "21-expanded-tools")
        center.stats.isVisible = true
        await wait(2.5)
        snap(notch.debugContentView, to: dir, name: "21b-expanded-tools-later")
        notch.unlockInteraction()
        notch.collapse()
        await wait(0.8)

        timer.reset()
        // NOTCHSHELF_SNAPSHOT_HOLD=seconds keeps this state on screen longer, for a real screenshot.
        await wait(Double(ProcessInfo.processInfo.environment["NOTCHSHELF_SNAPSHOT_HOLD"] ?? "") ?? 2)
        snap(notch.debugContentView, to: dir, name: "22-collapsed-agent-needs-you")
        event("cursor", "postToolUse", ["conversation_id": "2"])
        await wait(0.6)
        snap(notch.debugContentView, to: dir, name: "23-collapsed-agent-working")
        event("claude", "Stop", ["session_id": "1"])
        await wait(0.4)
        snap(notch.debugContentView, to: dir, name: "24-collapsed-agent-done")

        // Without agents: the stats readout and a file job's progress ring.
        settings.enabledTools = [center.stats.id]
        settings.statsShowInNotch = true
        center.sync()
        await wait(1.5)
        snap(notch.debugContentView, to: dir, name: "25-collapsed-stats")
        center.setJobProgress(0.4, symbol: "film")
        await wait(0.6)
        snap(notch.debugContentView, to: dir, name: "26-collapsed-file-job")
        center.setJobProgress(nil)

        settings.statsShowInNotch = savedStats
        settings.enabledTools = savedEnabled
        center.sync()
        agents.home = savedHome
        timer.announces = true
        model.media.debugResume()

        // Clipboard rows from a demo history.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfSnapshotClips-\(UUID().uuidString.prefix(4))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let demo = ClipboardStore(folder: folder)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("NotchShelfSnapshot"))
        func copy(_ text: String, app: String, rtf: Bool = false) {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            if rtf {
                let styled = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
                if let data = styled.rtf(from: NSRange(location: 0, length: styled.length), documentAttributes: [:]) {
                    pasteboard.setData(data, forType: .rtf)
                }
            }
            demo.capture(pasteboard, types: pasteboard.types ?? [], appName: app, bundleID: "demo.\(app)")
        }
        copy("Meeting notes: ship the Tools tab on Friday", app: "Notes", rtf: true)
        copy("https://github.com/mustansir-vora/NotchShelf", app: "Safari")
        copy("rgb(255, 128, 0)", app: "Figma")
        copy("#1E90FF", app: "Xcode")
        copy("git push origin main", app: "Terminal")
        if let pin = demo.items.first(where: { $0.text == "#1E90FF" }) { demo.togglePin(pin) }
        pasteboard.releaseGlobally()
        let list = ClipboardList(store: demo, state: ClipboardBrowserState()) { _ in }
            .padding(10)
            .frame(width: 420, height: 240)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        render(list, size: NSSize(width: 420, height: 240), to: dir, name: "27-clipboard-rows")

        render(ToolsSettings().frame(width: 640, height: 900), size: NSSize(width: 640, height: 900), to: dir, name: "28-settings-tools")
        settings.enabledTools = center.tools.map(\.id)
        center.sync()
        render(ToolsSettings().frame(width: 640, height: 1500), size: NSSize(width: 640, height: 1500), to: dir, name: "28b-settings-tools-on")
        render(PrivacySettings().frame(width: 640, height: 600), size: NSSize(width: 640, height: 600), to: dir, name: "29-settings-privacy")
        settings.enabledTools = savedEnabled
        center.sync()
    }

    /// `NOTCHSHELF_SNAPSHOT_SET=phase2`: the Phase 2 tiles, Home with lyrics, the new
    /// activities beside the notch and their settings. Lyrics come from a made-up song served
    /// offline; nothing is recorded, captured or listened to.
    static func phase2Snapshots(model: AppModel, dir: URL) async {
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        let notch = model.notch
        let settings = AppSettings.shared
        let center = ToolCenter.shared
        let savedEnabled = settings.enabledTools
        let savedWatch = settings.captureWatchScreenshots
        settings.captureWatchScreenshots = false

        let lrc = "[00:00.00]Headlights on the empty road\n[00:04.00]Counting every passing sign\n[00:08.00]Radio low and windows down\n[00:12.00]Leaving all the noise behind"
        MockLyricsProtocol.handler = { _ in (200, (try? JSONSerialization.data(withJSONObject: ["syncedLyrics": lrc])) ?? Data()) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLyricsProtocol.self]
        let lyricsFolder = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfSnapshotLyrics")
        try? FileManager.default.createDirectory(at: lyricsFolder, withIntermediateDirectories: true)
        let savedClient = center.lyrics.client
        let savedCache = center.lyrics.cache
        center.lyrics.client = LyricsClient(session: URLSession(configuration: config))
        center.lyrics.cache = LyricsCache(folder: lyricsFolder)
        model.media.debugShow(NowPlaying(title: "Night Drive", artist: "The Testers", album: "Roads", duration: 200,
                                         elapsed: 5, timestamp: Date(), rate: 1, isPlaying: true, bundleID: "com.apple.Music"))

        // Every tool on: the four larger ones get a tab each, right of the camera.
        settings.enabledTools = center.tools.map(\.id)
        center.sync()
        center.dictation.debugSetRecent(["Let's move the review to Thursday at ten.",
                                         "Remember to send the slides before the call."])
        notch.lockInteraction()
        let savedAccent = settings.hudMatchAccent
        settings.hudMatchAccent = true
        for (index, tab) in [NotchTab.capture, .windows, .dictation, .meeting, .tools].enumerated() {
            notch.expand(tab: tab, pin: true)
            await wait(1.2)
            snap(notch.debugContentView, to: dir, name: "30\(["a", "b", "c", "d", "e"][index])-tab-\(tab.rawValue)")
        }
        // With "Use the system accent colour" off, highlights are red.
        settings.hudMatchAccent = false
        notch.expand(tab: .capture, pin: true)
        await wait(1.0)
        snap(notch.debugContentView, to: dir, name: "30f-tab-capture-accent-off")
        settings.hudMatchAccent = savedAccent
        let zoom = MeetingApp.catalogue[0]
        center.meeting.debugShow(.init(app: zoom, pid: 1, started: Date().addingTimeInterval(-754), muted: true, cameraOn: true))
        notch.expand(tab: .meeting, pin: true)
        await wait(1.0)
        snap(notch.debugContentView, to: dir, name: "31-tab-meeting-in-call")
        if let faceTime = MeetingApp.catalogue.first(where: { $0.name == "FaceTime" }) {
            center.meeting.debugShow(.init(app: faceTime, pid: 1, started: Date().addingTimeInterval(-95), muted: false, cameraOn: true))
            await wait(0.6)
            snap(notch.debugContentView, to: dir, name: "31b-tab-meeting-facetime")
        }
        center.meeting.debugShow(nil)
        center.dictation.debugSetRecent([])
        settings.enabledTools = [center.lyrics].map(\.id)
        center.sync()
        notch.expand(tab: .home, pin: true)
        await wait(1.2)
        snap(notch.debugContentView, to: dir, name: "32-home-lyrics")
        notch.unlockInteraction()
        notch.collapse()
        await wait(0.8)

        settings.enabledTools = [center.capture, center.dictation, center.meeting].map(\.id)
        center.sync()
        await wait(0.3)
        center.capture.liveActivity = LiveActivity(toolID: "capture", priority: ActivityPriority.recording,
                                                   leading: .dot(.red, pulse: true), trailing: .text("1:24", .white),
                                                   sideWidth: 50, handlesClick: true)
        await wait(0.8)
        snap(notch.debugContentView, to: dir, name: "33-collapsed-recording")
        center.capture.liveActivity = nil
        center.dictation.liveActivity = LiveActivity(toolID: "dictation", priority: ActivityPriority.dictation,
                                                     leading: .symbol("mic.fill", .red, pulse: true),
                                                     trailing: .symbol("waveform", .white.opacity(0.85), pulse: true))
        await wait(0.8)
        snap(notch.debugContentView, to: dir, name: "34-collapsed-dictation")
        HUDCenter.shared.message(DictationTool.tail(of: "so the plan is to ship the capture tool first and then window snapping"),
                                 symbol: "mic.fill", duration: 5)
        await wait(0.8)
        snap(notch.debugContentView, to: dir, name: "34b-dictation-words")
        HUDCenter.shared.dismiss()
        center.dictation.liveActivity = nil
        center.meeting.liveActivity = LiveActivity(toolID: "meeting", priority: ActivityPriority.call,
                                                   leading: .symbol("phone.fill", .green), trailing: .symbol("mic.slash.fill", .red))
        await wait(0.8)
        snap(notch.debugContentView, to: dir, name: "35-collapsed-meeting-muted")
        center.meeting.liveActivity = nil

        settings.enabledTools = [center.capture, center.snap, center.dictation, center.meeting, center.lyrics].map(\.id)
        center.sync()
        render(ToolsSettings().frame(width: 640, height: 2000), size: NSSize(width: 640, height: 2000), to: dir, name: "36-settings-phase2")

        settings.enabledTools = savedEnabled
        settings.captureWatchScreenshots = savedWatch
        center.sync()
        center.lyrics.client = savedClient
        center.lyrics.cache = savedCache
        try? FileManager.default.removeItem(at: lyricsFolder)
        model.media.debugResume()
    }

    /// Draws a SwiftUI view in an off-screen window and saves it as a PNG.
    static func render<Content: View>(_ view: Content, size: NSSize, to dir: URL, name: String) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        }
        window.orderOut(nil)
    }
}
