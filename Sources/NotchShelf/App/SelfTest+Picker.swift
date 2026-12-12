import AppKit

extension SelfTest {
    /// Opens the Convert tab's Tools menu exactly as its button does and clicks an item with
    /// events sent to this app only (the real pointer doesn't move).
    @MainActor static func pickerProbe() async {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent(".build/selftest-picker")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let md = dir.appendingPathComponent("note.md")
        try? "# Title\n\nSome *text*.\n".write(to: md, atomically: true, encoding: .utf8)

        let tool = ToolCenter.shared.convert
        let savedFiles = tool.files, savedSelection = tool.selectedID
        let notch = AppModel.shared.notch
        notch.lockInteraction()
        notch.expand(tab: .convert, pin: true)
        tool.clear()
        tool.add([md])
        tool.selectedID = "doc.docx"
        try? await Task.sleep(for: .milliseconds(500))

        let tools = tool.available.filter { $0.kind == .tool }
        let at = NSPoint(x: NSScreen.main!.frame.midX, y: NSScreen.main!.frame.maxY - 120)

        var log: [String] = []
        var step = 0
        let timer = Timer(timeInterval: 0.15, repeats: true) { timer in
            MainActor.assumeIsolated {
                step += 1
                guard let menu = tool.openMenu else { return }
                let windows = NSApp.windows.filter { $0.isVisible }.map { "\(type(of: $0)) \(NSStringFromRect($0.frame)) #\($0.windowNumber)" }
                if step == 1 { log.append("windows: \(windows)") }
                guard let menuWindow = NSApp.windows.first(where: { $0.isVisible && String(describing: type(of: $0)).contains("Menu") }) else {
                    if step > 20 { menu.cancelTracking(); timer.invalidate() }
                    return
                }
                // Find the item by moving over the menu, then click it.
                let frame = menuWindow.frame
                if step < 60 {
                    let y = frame.maxY - CGFloat(step - 1) * 6 - 4
                    let local = NSPoint(x: frame.width / 2, y: y - frame.minY)
                    if let e = NSEvent.mouseEvent(with: .mouseMoved, location: local, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: menuWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                        NSApp.postEvent(e, atStart: false)
                    }
                    let lit = menu.highlightedItem?.title ?? "-"
                    log.append("y \(Int(y)) lit \(lit)")
                    if lit.hasPrefix("Save with Windows") {
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            if let e = NSEvent.mouseEvent(with: type, location: local, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                          windowNumber: menuWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                                NSApp.postEvent(e, atStart: false)
                            }
                        }
                        log.append("clicked Save with Windows Line Endings")
                        step = 1000
                    }
                } else if step > 1003 || step == 60 {
                    menu.cancelTracking()
                    timer.invalidate()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        // A last resort so a menu can never stay on screen.
        let guardTimer = Timer(timeInterval: 12, repeats: false) { _ in MainActor.assumeIsolated { tool.openMenu?.cancelTracking() } }
        RunLoop.main.add(guardTimer, forMode: .common)
        tool.showMenu(tools, at: at)
        timer.invalidate(); guardTimer.invalidate()
        try? await Task.sleep(for: .milliseconds(400))
        for line in log { print("PROBE \(line)") }
        report("clicking a tool in the Convert tab's Tools menu chooses it", tool.selectedID == "text.crlf", "selected \(tool.selectedID ?? "nothing")")

        notch.unlockInteraction()
        notch.collapse()
        tool.clear()
        if !savedFiles.isEmpty { tool.add(savedFiles) }
        tool.selectedID = savedSelection
        try? FileManager.default.removeItem(at: dir)
    }
}
