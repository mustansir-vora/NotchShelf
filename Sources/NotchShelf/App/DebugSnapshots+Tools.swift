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
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfSnapshotHome")
        agents.home = home
        model.media.debugShow(nil)
        await wait(0.5)

        settings.enabledTools = center.tools.map(\.id)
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
