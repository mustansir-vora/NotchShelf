import AppKit
import ApplicationServices
import SwiftUI

/// Opt-in (`meetinglive`): tests meeting controls on the calls in progress right now. For
/// each call app using the microphone it checks NotchShelf finds the call, then presses the
/// tool's own mute and camera buttons twice each, timing when the notch and then the app
/// change, and checking they agree afterwards. NOTCHSHELF_MEETING_ACTIONS also tries the
/// app's extra buttons (captions, sharing, adding people); NOTCHSHELF_MEETING_SCREEN
/// photographs the open notch just after each press; NOTCHSHELF_MEETING_WINDOWS presses
/// mute and camera with the call window behind another app, minimised and hidden;
/// NOTCHSHELF_MEETING_ACTION=<button title> presses just that button and closes what opened;
/// NOTCHSHELF_MEETING_PAGE presses Google Meet's buttons from the notch with its window behind,
/// in the Dock and hidden; NOTCHSHELF_MEETING_WEBPROBE (with NOTCHSHELF_MEETING_DIR) lists the
/// controls in Safari web apps' pages, NOTCHSHELF_MEETING_WEBPRESS="label|label" presses them by
/// label, NOTCHSHELF_MEETING_AXWINDOWS lists the Meet browser's windows and prompts, and
/// NOTCHSHELF_MEETING_SHAREPROBE (only with the person's go-ahead, in their own call) shares the
/// screen from the notch for a few seconds and stops it, and NOTCHSHELF_MEETING_PICKERCANCEL
/// closes macOS's sharing picker with Cancel, for exploring; NOTCHSHELF_MEETING_SHAREDRY=own|meet|as-is
/// presses Share Screen from the notch and closes macOS's picker with Cancel once its whole-screen
/// choice is found, sharing nothing; NOTCHSHELF_MEETING_REACT sends a 👍 from the notch with Meet
/// behind, in the Dock and hidden; NOTCHSHELF_MEETING_RENDER=<folder> draws Meet's notch buttons
/// and emoji row to PNGs; NOTCHSHELF_MEETING_ELEMENT="words" lists the page's elements whose label
/// starts with them (NOTCHSHELF_MEETING_ELEMENTPRESS=<role> presses those of that role); NOTCHSHELF_MEETING_DOCKFIRST with
/// NOTCHSHELF_MEETING_PAGE starts in the Dock, for a call whose captions menu hasn't been opened;
/// NOTCHSHELF_MEETING_COVER opens and closes macOS's call panel under the cover, pressing nothing
/// in it, and checks the cover hides it; NOTCHSHELF_MEETING_LOOKOUT makes the running tool miss the call once and checks it finds
/// it again by itself; NOTCHSHELF_MEETING_ADDCENTRE presses Add People with the call window in the Dock, behind
/// and hidden, checking its sheet comes up on its own in the middle of the screen and the window
/// goes back afterwards; NOTCHSHELF_MEETING_FRAME=x,y,w,h puts the call window at that place;
/// NOTCHSHELF_MEETING_PANEL presses the camera and Add People through macOS's Audio and Video
/// Controls panel; NOTCHSHELF_MEETING_FOCUS shares and stops through it with the test's own
/// empty window picked; NOTCHSHELF_MEETING_PHOTO photographs the open Meeting tab; NOTCHSHELF_MEETING_SHARESTOP shares the whole screen through the notch for a
/// few seconds and stops it with Stop Sharing, then shares an empty test window of its own from
/// the call app itself.
/// NOTCHSHELF_MEETING_DIR gets a screenshot after each press and each app's menus;
/// NOTCHSHELF_MEETING_APP limits the run to one app; NOTCHSHELF_MEETING_READONLY only lists
/// each call's controls, pressing nothing.
extension SelfTest {
    static func meetingLiveTests() async {
        let env = ProcessInfo.processInfo.environment
        let folder = env["NOTCHSHELF_MEETING_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        report("NotchShelf may use Accessibility", AXIsProcessTrusted())
        let users = MicrophoneUsers.current()
        print("SELFTEST NOTE using the microphone: "
              + (users.isEmpty ? "nothing" : users.map { "\($0.bundleID.isEmpty ? "?" : $0.bundleID) (\($0.pid))" }.joined(separator: ", ")))
        // The tool's own refresh would swap the call under the test; the test sets the call.
        let tool = ToolCenter.shared.meeting
        if tool.isRunning { tool.stop() }
        if env["NOTCHSHELF_MEETING_WEBPROBE"] != nil, let folder {
            webProbe(folder: folder)
            return
        }
        if let front = env["NOTCHSHELF_MEETING_SHAREDRY"] {
            // Share Screen from the notch up to macOS's picker, which is then closed with Cancel:
            // nothing is shared. NOTCHSHELF_MEETING_SHAREDRY=meet starts with Meet in front,
            // =own with NotchShelf in front, anything else as it is.
            await shareDryRun(front: front)
            return
        }
        if let wanted = env["NOTCHSHELF_MEETING_ELEMENT"], let app = MeetingTool.meetBrowser(),
           let window = MeetingTool.meetWindow(pid: app.processIdentifier) {
            // Every element in the Meet page whose label or title starts with these words.
            func walk(_ e: AXUIElement, _ d: Int) {
                let desc = (AXHelpers.attribute(e, kAXDescriptionAttribute) as? String) ?? ""
                let title = AXHelpers.title(e) ?? ""
                if desc.hasPrefix(wanted) || title.hasPrefix(wanted) {
                    let role = (AXHelpers.attribute(e, kAXRoleAttribute) as? String) ?? "-"
                    let value = AXHelpers.attribute(e, kAXValueAttribute).map { "\($0)" } ?? "-"
                    let frame = AXHelpers.frame(e).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "-"
                    var names: CFArray?
                    AXUIElementCopyActionNames(e, &names)
                    print("SELFTEST NOTE \(role) '\(desc)' value \(value) at \(frame) actions \((names as? [String])?.joined(separator: ",") ?? "-")")
                    if let pressing = env["NOTCHSHELF_MEETING_ELEMENTPRESS"], pressing == role {
                        report("\(role) '\(desc)' is pressed", AXUIElementPerformAction(e, kAXPressAction as CFString) == .success)
                    }
                }
                guard d < 40 else { return }
                for c in AXHelpers.children(e) { walk(c, d + 1) }
            }
            walk(window, 0)
            return
        }
        if let folder = env["NOTCHSHELF_MEETING_RENDER"], let meet = MeetingApp.catalogue.first(where: { $0.inBrowser }) {
            // The notch's Meet buttons and its emoji row, drawn off screen at the notch's width.
            func save<V: View>(_ view: V, _ name: String) {
                let renderer = ImageRenderer(content: view.padding(14).frame(width: 720).background(Color.black))
                renderer.scale = 2
                guard let image = renderer.cgImage,
                      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    return report("\(name) is drawn", false)
                }
                try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
                report("\(name) is drawn", true)
            }
            save(HStack(spacing: 6) { ForEach(meet.actions) { MeetingActionButton(action: $0, isOn: false) {} } }, "buttons")
            save(MeetingReactionRow(choices: meet.reactions?.standard ?? [], close: {}, send: { _ in }), "emoji")
            return
        }
        if env["NOTCHSHELF_MEETING_PICKERCANCEL"] != nil {
            // Closes macOS's sharing picker with its Cancel button, sharing nothing.
            guard let picker = SharingPicker.window() else { return report("macOS's sharing picker is open", false) }
            let cancel = SharingPicker.cancelButton(in: picker)
            report("the picker's Cancel is pressed", cancel.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false)
            for _ in 0..<50 where SharingPicker.window() != nil { await pause(0.05) }
            report("the picker is closed", SharingPicker.window() == nil)
            return
        }
        if env["NOTCHSHELF_MEETING_AXWINDOWS"] != nil, let app = MeetingTool.meetBrowser() {
            // Every window and top-level element of the Meet browser, outside its pages.
            let root = AXUIElementCreateApplication(app.processIdentifier)
            func describe(_ e: AXUIElement) -> String {
                let role = (AXHelpers.attribute(e, kAXRoleAttribute) as? String) ?? "-"
                let sub = (AXHelpers.attribute(e, kAXSubroleAttribute) as? String) ?? "-"
                var title = AXHelpers.title(e) ?? ""
                if title.hasPrefix("Meet") { title = "Meet…" }
                var desc = (AXHelpers.attribute(e, kAXDescriptionAttribute) as? String) ?? ""
                if role == "AXStaticText", let value = AXHelpers.attribute(e, kAXValueAttribute) as? String { desc = value }
                let frame = AXHelpers.frame(e).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? ""
                return "\(role)/\(sub) '\(title)' '\(desc)' \(frame)"
            }
            func walk(_ e: AXUIElement, depth: Int) {
                let role = (AXHelpers.attribute(e, kAXRoleAttribute) as? String) ?? ""
                print("SELFTEST NOTE " + String(repeating: "  ", count: depth) + describe(e))
                if role == "AXWebArea" {
                    // What the page says, briefly: its texts and the roles of what's in it.
                    var texts: [String] = []
                    var roles: [String: Int] = [:]
                    func scan(_ n: AXUIElement, _ d: Int) {
                        let r = (AXHelpers.attribute(n, kAXRoleAttribute) as? String) ?? "-"
                        roles[r, default: 0] += 1
                        if r == "AXStaticText", let v = AXHelpers.attribute(n, kAXValueAttribute) as? String, !v.isEmpty, texts.count < 25 {
                            texts.append(String(v.prefix(60)))
                        }
                        if r == "AXButton" {
                            texts.append("[button '\(AXHelpers.title(n) ?? "")' '\((AXHelpers.attribute(n, kAXDescriptionAttribute) as? String) ?? "")']")
                        }
                        guard d < 40 else { return }
                        for c in AXHelpers.children(n) { scan(c, d + 1) }
                    }
                    scan(e, 0)
                    print("SELFTEST NOTE page roles: \(roles.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
                    print("SELFTEST NOTE page texts: \(texts.joined(separator: " | "))")
                }
                guard depth < 7, role != "AXWebArea", role != "AXMenuBar" else { return }
                for child in AXHelpers.children(e) { walk(child, depth: depth + 1) }
            }
            print("SELFTEST NOTE windows: \(AXHelpers.windows(pid: app.processIdentifier).count)")
            for child in AXHelpers.children(root) where (AXHelpers.attribute(child, kAXRoleAttribute) as? String) != "AXMenuBar" {
                walk(child, depth: 0)
            }
            return
        }
        if let labels = env["NOTCHSHELF_MEETING_WEBPRESS"] {
            await webPress(labels.split(separator: "|").map(String.init))
            return
        }

        var tested = 0
        let only = env["NOTCHSHELF_MEETING_APP"]
        for app in MeetingApp.catalogue where only.map({ app.name.localizedCaseInsensitiveContains($0) }) ?? true {
            let running = NSWorkspace.shared.runningApplications.filter { candidate in
                candidate.activationPolicy == .regular
                    && app.bundlePrefixes.contains { (candidate.bundleIdentifier ?? "").hasPrefix($0) }
            }
            guard !running.isEmpty else { continue }
            if app.inBrowser && MeetingTool.meetBrowser() == nil { continue }
            if let folder {
                for process in running where !app.inBrowser {
                    try? menuText(pid: process.processIdentifier)
                        .write(to: folder.appendingPathComponent("\(app.name) menus.txt"), atomically: true, encoding: .utf8)
                }
            }
            let mine = users.filter { MeetingApp.matching(bundleID: $0.bundleID) == app }
            guard !mine.isEmpty else {
                skip("\(app.name) call", "the app is open, but nothing of it is using the microphone")
                continue
            }
            tested += 1
            let found = MeetingTool.detect(users: mine)
            report("\(app.name): the call is found", found?.app == app,
                   mine.map { "\($0.bundleID) (\($0.pid))" }.joined(separator: ", "))
            guard let found else { continue }
            let picked = MeetingTool.detect(users: users)?.app.name ?? "nothing"
            if picked != app.name { print("SELFTEST NOTE with every app using the mic, \(picked) is the call shown") }

            tool.debugShow(.init(app: app, pid: found.pid, started: Date()))
            let state = MeetingTool.menuState(of: app, pid: found.pid)
            if app.muteMenu != nil { report("\(app.name): its menus say whether it's muted", state.muted != nil) }
            if app.cameraMenu != nil { report("\(app.name): its menus say whether the camera is on", state.cameraOn != nil) }
            _ = controls(of: app, pid: found.pid)   // Electron apps build their tree on first ask
            await pause(1)
            print("SELFTEST NOTE \(app.name) controls: " + controls(of: app, pid: found.pid).joined(separator: " | "))
            if env["NOTCHSHELF_MEETING_READONLY"] != nil {
                for window in AXHelpers.windows(pid: found.pid) {
                    var frame = CGRect.zero
                    if let position = AXHelpers.attribute(window, kAXPositionAttribute) { AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin) }
                    if let size = AXHelpers.attribute(window, kAXSizeAttribute) { AXValueGetValue(size as! AXValue, .cgSize, &frame.size) }
                    print("SELFTEST NOTE \(app.name) window: \(AXHelpers.title(window) ?? "untitled"), "
                          + "\(AXHelpers.attribute(window, kAXSubroleAttribute) as? String ?? "?"), minimised \(AXHelpers.isMinimized(window)), "
                          + "frame \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height)), "
                          + "hidden \(NSRunningApplication(processIdentifier: found.pid)?.isHidden ?? false)")
                }
                if let folder { dumpAccessibility(app: app, pid: found.pid, to: folder) }
                if let folder, let names = env["NOTCHSHELF_MEETING_EXPLORE"] {
                    for name in names.split(separator: ",") { await explore(pid: found.pid, button: String(name), folder: folder) }
                }
                continue
            }
            if env["NOTCHSHELF_MEETING_MINIMIZE"] != nil {
                // Sends the call window back to the Dock after testing, with the person's app in front.
                let previous = MeetingTool.frontApp(other: found.pid)
                if let window = AXHelpers.windows(pid: found.pid).first(where: { !AXHelpers.isMinimized($0) }) {
                    MeetingTool.activate(found.pid)
                    await pause(0.5)
                    report("\(app.name)'s window goes back to the Dock",
                           await MeetingTool.minimize(window, pid: found.pid, reveal: app.revealControls))
                }
                if let previous { MeetingTool.activate(previous.processIdentifier) }
                continue
            }
            if env["NOTCHSHELF_MEETING_PHOTO"] != nil, let folder {
                // The open Meeting tab, pressing nothing.
                tool.debugShow(nil)
                if !tool.isRunning { tool.start() }
                tool.refresh()
                let notch = AppModel.shared.notch
                notch.expand(tab: .meeting, pin: true)
                notch.lockInteraction()
                await pause(1.2)
                let frame = NSScreen.main?.frame ?? .zero
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-x", "-R\(Int(frame.midX) - 470),0,940,250", folder.appendingPathComponent("meeting tab.png").path]
                try? process.run()
                process.waitUntilExit()
                notch.unlockInteraction()
                notch.collapse()
                tool.stop()
                continue
            }
            if let text = env["NOTCHSHELF_MEETING_FRAME"], let window = AXHelpers.windows(pid: found.pid).first {
                // Puts the call window back at a given place and size: x,y,width,height.
                let numbers = text.split(separator: ",").compactMap { Double($0) }
                if numbers.count == 4 {
                    AXHelpers.setFrame(window, CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
                    await pause(0.4)
                    // FaceTime rounds its window's height by a point or two.
                    let wanted = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
                    report("\(app.name)'s window is at \(text)", AXHelpers.frame(window).map {
                        abs($0.minX - wanted.minX) <= 3 && abs($0.minY - wanted.minY) <= 3 && abs($0.width - wanted.width) <= 3 && abs($0.height - wanted.height) <= 3
                    } ?? false, "\(AXHelpers.frame(window).map { "\($0)" } ?? "-")")
                }
            }
            if env["NOTCHSHELF_MEETING_PAGE"] != nil {
                await pageChecks(app, tool: tool)
                continue
            }
            if env["NOTCHSHELF_MEETING_REACT"] != nil {
                await reactChecks(app, tool: tool)
                continue
            }
            if env["NOTCHSHELF_MEETING_SHAREPROBE"] != nil {
                await shareProbe(app, tool: tool, inDock: env["NOTCHSHELF_MEETING_SHAREDOCK"] != nil)
                continue
            }
            if env["NOTCHSHELF_MEETING_COVER"] != nil {
                await coverChecks(app)
                continue
            }
            if env["NOTCHSHELF_MEETING_LOOKOUT"] != nil {
                await lookoutChecks(app, tool: tool)
                continue
            }
            if env["NOTCHSHELF_MEETING_ADDCENTRE"] != nil {
                await addCentreChecks(app, pid: found.pid, tool: tool)
                continue
            }
            if env["NOTCHSHELF_MEETING_FOCUS"] != nil {
                await shareFocusCheck(app, pid: found.pid, tool: tool)
                continue
            }
            if env["NOTCHSHELF_MEETING_PANEL"] != nil {
                await panelChecks(app, pid: found.pid, tool: tool)
                continue
            }
            if env["NOTCHSHELF_MEETING_SHARESTOP"] != nil {
                await shareAndStop(app, pid: found.pid, tool: tool, folder: folder)
                continue
            }
            if let title = env["NOTCHSHELF_MEETING_ACTION"] {
                await oneAction(title, app: app, pid: found.pid, folder: folder)
                continue
            }
            if env["NOTCHSHELF_MEETING_WINDOWS"] != nil {
                await windowChecks(app, pid: found.pid, tool: tool, folder: folder)
                continue
            }
            if env["NOTCHSHELF_MEETING_SCREEN"] != nil {
                await screenCheck(app, tool: tool, folder: folder)
                continue
            }
            if env["NOTCHSHELF_MEETING_ACTIONS_ONLY"] == nil { await latency(app, tool: tool, folder: folder) }
            if env["NOTCHSHELF_MEETING_ACTIONS"] != nil { await actionChecks(app, pid: found.pid, tool: tool, folder: folder) }
        }
        tool.debugShow(nil)
        if tested == 0 { report("a call is in progress", false, "no call app is using the microphone; join a call first") }
    }

    /// Presses mute and then camera twice each, with the tool running as it does for the user:
    /// times how long the notch and then the app take to show the new state, and checks they
    /// agree once the app has caught up.
    private static func latency(_ app: MeetingApp, tool: MeetingTool, folder: URL?) async {
        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.5)
        guard let call = tool.call, call.app == app else {
            report("\(app.name): the running tool finds the call", false, "call: \(tool.call?.app.name ?? "none")")
            return
        }
        for camera in [false, true] where camera ? app.canSwitchCamera : app.canMute {
            let what = camera ? "camera" : "mute"
            func inApp() -> Bool? {
                let menu = MeetingTool.menuState(of: app, pid: call.pid)
                return camera ? menu.cameraOn ?? CameraUse.isAnyCameraRunning : menu.muted
            }
            func shown() -> Bool? { camera ? tool.call?.cameraOn : tool.call?.muted }
            guard shown() != nil else {
                report("\(app.name): the notch knows the \(what) state", false)
                continue
            }
            for press in 1...2 {
                let before = shown()
                let started = Date()
                if camera { tool.toggleCamera() } else { tool.toggleMute() }
                var notch: Double?
                var reached: Double?
                if shown() != before { notch = 0 }
                while Date().timeIntervalSince(started) < 6 && (notch == nil || reached == nil) {
                    await pause(0.03)
                    let elapsed = Date().timeIntervalSince(started)
                    if reached == nil, inApp() != before { reached = elapsed }
                    if notch == nil, shown() != before { notch = elapsed }
                }
                let atNotch = notch.map { String(format: "%.2f s", $0) } ?? "not within 6 s"
                let atApp = reached.map { String(format: "%.2f s", $0) } ?? "not within 6 s"
                report("\(app.name): \(what) press \(press) shows in the notch at once", (notch ?? 99) <= 0.05,
                       "the notch after \(atNotch), the app after \(atApp)")
                report("\(app.name): \(what) press \(press) reaches the app", reached != nil, atApp)
                await screenshot(folder, "\(app.name) live \(what) \(press)")
                await pause(2.5)
                report("\(app.name): after \(what) press \(press), the notch matches the app", shown() == inApp(),
                       "notch \(String(describing: shown())), app \(String(describing: inApp()))")
            }
        }
        tool.stop()
    }

    /// Moves the pointer in small steps that carry their distance, as a real mouse does.
    static func glide(from start: CGPoint, to end: CGPoint, steps: Int = 16) async {
        let source = CGEventSource(stateID: .hidSystemState)
        var last = start
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            if let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
                event.setIntegerValueField(.mouseEventDeltaX, value: Int64((point.x - last.x).rounded()))
                event.setIntegerValueField(.mouseEventDeltaY, value: Int64((point.y - last.y).rounded()))
                event.post(tap: .cghidEventTap)
            }
            last = point
            await pause(0.02)
        }
    }

    /// Presses Cancel in macOS's screen-sharing picker if it's open. True once it's closed.
    static func cancelSharingPicker() async -> Bool {
        guard let centre = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return true }
        let root = AXUIElementCreateApplication(centre.processIdentifier)
        func picker() -> AXUIElement? {
            AXHelpers.children(root).first { (AXHelpers.attribute($0, kAXDescriptionAttribute) as? String) == "Shared Content Picker Controls" }
        }
        guard let window = picker() else { return true }
        if let cancel = findElement(window, where: { (AXHelpers.attribute($0, kAXDescriptionAttribute) as? String) == "Cancel" }) {
            AXUIElementPerformAction(cancel, kAXPressAction as CFString)
        }
        for _ in 0..<20 where picker() != nil { await pause(0.1) }
        return picker() == nil
    }

    /// The buttons that go through macOS's Audio and Video Controls panel: the camera twice and
    /// Add People, checking each reaches the call with the pointer never moving and the call
    /// window left where it was, and the panel closing again. Desk View and Screen Sharing are
    /// only looked for in the panel.
    private static func panelChecks(_ app: MeetingApp, pid: pid_t, tool: MeetingTool) async {
        guard let camera = app.panelCamera else { return }
        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.6)
        report("\(app.name): macOS's Audio and Video Controls is in the menu bar", CallPanel.menuExtra() != nil)
        let window = AXHelpers.windows(pid: pid).first
        // An app of yours in front, as when you press the notch while working.
        let yours = MeetingTool.frontApp(other: pid)
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        if let yours { MeetingTool.activate(yours.processIdentifier) }
        await pause(0.5)
        for press in 1...2 {
            let minimised = window.map(AXHelpers.isMinimized)
            let before = CameraUse.isAnyCameraRunning
            let watching = watch(call: pid)
            let started = Date()
            tool.toggleCamera()
            var reached: Double?
            while Date().timeIntervalSince(started) < 4 && reached == nil {
                await pause(0.02)
                if CameraUse.isAnyCameraRunning != before { reached = Date().timeIntervalSince(started) }
            }
            await pause(0.6)
            watching.on = false
            report("\(app.name): camera press \(press) through the panel reaches the call", reached != nil,
                   reached.map { String(format: "camera %@ after %.2f s", before == true ? "off" : "on", $0) } ?? "no change in 4 s")
            report("\(app.name): camera press \(press) leaves the pointer alone", watching.moved < 1,
                   String(format: "moved up to %.0f pt", watching.moved))
            report("\(app.name): camera press \(press) leaves the call window where it was",
                   !watching.callInFront && window.map(AXHelpers.isMinimized) == minimised)
            report("\(app.name): the panel closes again after camera press \(press)", !CallPanel.panelIsOpen())
            report("\(app.name): \(yours?.localizedName ?? "your app") is still the app in front after camera press \(press)",
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == yours?.processIdentifier,
                   "in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
            await pause(1)
        }

        // What else is in the panel, opened and closed with nothing pressed in it.
        if let extra = CallPanel.menuExtra() {
            AXUIElementPerformAction(extra, kAXPressAction as CFString)
            for _ in 0..<60 where CallPanel.find(camera) == nil { await pause(0.02) }
            let share = CallPanel.find(CallControl(id: "facetime-share-toggle", role: "AXCheckBox"))
            report("\(app.name): the panel has Desk View", CallPanel.find(CallControl(label: "Desk View")) != nil)
            report("\(app.name): the panel has Screen Sharing, off", share != nil
                   && (share.flatMap { AXHelpers.attribute($0, kAXValueAttribute) as? Int } ?? -1) == 0)
            report("\(app.name): the panel has Add", CallPanel.find(CallControl(label: "Add")) != nil)
            AXUIElementPerformAction(extra, kAXPressAction as CFString)
            for _ in 0..<50 where CallPanel.panelIsOpen() { await pause(0.02) }
            report("\(app.name): the panel closes when its menu-bar item is pressed again", !CallPanel.panelIsOpen())
        }

        // Add People through the panel, and close what it opens.
        if let add = app.actions.first(where: { $0.title == "Add People" }) {
            let previous = MeetingTool.frontApp(other: pid)
            let watching = watch(call: pid)
            let before = Set(AXHelpers.windows(pid: pid).compactMap { AXHelpers.title($0) })
            tool.perform(add)
            await pause(1.5)
            watching.on = false
            let opened = AXHelpers.windows(pid: pid).compactMap { AXHelpers.title($0) }
            print("SELFTEST NOTE after Add People: \(app.name) windows \(opened), in front "
                  + "\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-"), new \(Set(opened).subtracting(before).sorted())")
            report("\(app.name): Add People through the panel leaves the pointer alone", watching.moved < 1,
                   String(format: "moved up to %.0f pt", watching.moved))
            report("\(app.name): Add People opens something in \(app.name)",
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == pid || AXHelpers.find(CallControl(label: "Cancel"), in: pid) != nil)
            escape()
            await pause(0.6)
            AXHelpers.closePopovers(in: pid)
            if let cancel = AXHelpers.find(CallControl(label: "Cancel"), in: pid) {
                AXUIElementPerformAction(cancel, kAXPressAction as CFString)
            }
            await pause(0.8)
            report("\(app.name): what Add People opened closes again", AXHelpers.find(CallControl(label: "Cancel"), in: pid) == nil)
            if let previous { MeetingTool.activate(previous.processIdentifier) }
        }
        tool.stop()
    }

    /// An empty coloured window of the test's own, the only thing a test ever shares.
    static func makeShareTestWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 320), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.title = "NotchShelf test share"
        window.backgroundColor = .systemTeal
        window.isReleasedWhenClosed = false
        window.setFrameTopLeftPoint(NSPoint(x: 120, y: (NSScreen.screens.first?.frame.height ?? 900) - 200))
        window.orderFrontRegardless()
        return window
    }

    /// Picks the test window in the open picker: the pointer glides onto it, and its "Share
    /// This Window" button, just above its middle, is clicked.
    static func pickShareTestWindow(_ window: NSWindow) async {
        // The picker takes a moment after it shows to follow the pointer.
        await pause(0.8)
        window.orderFrontRegardless()
        let height = NSScreen.screens.first?.frame.height ?? 900
        let frame = CGRect(x: window.frame.minX, y: height - window.frame.maxY, width: window.frame.width, height: window.frame.height)
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        await glide(from: CGEvent(source: nil)?.location ?? middle, to: middle)
        await pause(0.8)
        let button = CGPoint(x: middle.x, y: middle.y - 18)
        await glide(from: middle, to: button, steps: 4)
        await pause(0.3)
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: button, mouseButton: .left)?.post(tap: .cghidEventTap)
            await pause(0.08)
        }
    }

    /// Whether the call window shows a share running, read with its controls showing.
    static func shareIsOn(_ app: MeetingApp, pid: pid_t) async -> Bool? {
        guard let reveal = app.revealControls, let shown = await MeetingTool.bringForward(pid) else { return nil }
        let was = MeetingTool.pointerOver(reveal, in: pid)
        var controls = false
        for _ in 0..<20 where !controls {
            await pause(0.05)
            controls = AXHelpers.find(CallControl(id: "More"), in: pid) != nil
        }
        let on = controls ? AXHelpers.find(CallControl(id: "stop"), in: pid) != nil : nil
        if let was { MeetingTool.movePointer(to: was) }
        await MeetingTool.putBack(shown, pid: pid, reveal: reveal)
        return on
    }

    /// Notes whether the pointer moves or the call app comes to the front while it's on.
    final class CallWatch {
        var on = true
        var moved: CGFloat = 0
        var callInFront = false
        var path: [String] = []
        let started = Date()
        var summary: String {
            String(format: "moved up to %.0f pt", moved) + (path.isEmpty ? "" : "; " + path.prefix(8).joined(separator: ", "))
        }
    }

    static func watch(call pid: pid_t) -> CallWatch {
        let watch = CallWatch()
        let home = CGEvent(source: nil)?.location ?? .zero
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task { @MainActor in
            while watch.on {
                let now = CGEvent(source: nil)?.location ?? home
                let distance = hypot(now.x - home.x, now.y - home.y)
                if distance > watch.moved + 20 {
                    watch.path.append(String(format: "%.0f,%.0f at %.2f s", now.x, now.y, Date().timeIntervalSince(watch.started)))
                }
                watch.moved = max(watch.moved, distance)
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && front != pid { watch.callInFront = true }
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
        }
        return watch
    }

    /// Whether the call is sharing the screen, read from the Screen Sharing switch in macOS's
    /// Audio and Video Controls panel, which is opened and closed again.
    static func panelSaysSharing(_ toggle: CallControl) async -> Bool? {
        guard let extra = CallPanel.menuExtra() else { return nil }
        let front = NSWorkspace.shared.frontmostApplication
        AXUIElementPerformAction(extra, kAXPressAction as CFString)
        var element: AXUIElement?
        for _ in 0..<75 where element == nil {
            await pause(0.02)
            element = CallPanel.find(toggle)
        }
        let value = element.flatMap { AXHelpers.attribute($0, kAXValueAttribute) as? Int }
        AXUIElementPerformAction(extra, kAXPressAction as CFString)
        for _ in 0..<50 where CallPanel.panelIsOpen() { await pause(0.02) }
        await CallPanel.giveFocusBack(to: front)
        return value.map { $0 == 1 }
    }

    /// Exploring: the Safari web apps' windows and the controls in their pages (never Safari's
    /// own windows, which show what you browse).
    private static func webProbe(folder: URL) {
        var out = "mic: " + MicrophoneUsers.current().map { "\($0.bundleID) (\($0.pid))" }.joined(separator: ", ") + "\n"
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, id.hasPrefix("com.apple.Safari") || id.hasPrefix("com.apple.WebKit") else { continue }
            out += "\n== \(app.localizedName ?? "?") \(id) pid \(app.processIdentifier) hidden \(app.isHidden) active \(app.isActive)\n"
            guard id.contains("WebApp") else {
                out += "  \(AXHelpers.windows(pid: app.processIdentifier).count) windows (not read)\n"
                continue
            }
            out += menuText(pid: app.processIdentifier).split(separator: "\n").map { "  menu " + $0 }.joined(separator: "\n") + "\n"
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 1)
            var count = 0
            func walk(_ node: AXUIElement, depth: Int, path: String) {
                count += 1
                guard count < 6000, depth < 45 else { return }
                let role = AXHelpers.attribute(node, kAXRoleAttribute) as? String ?? "?"
                if role == "AXMenuBar" { return }
                let subrole = AXHelpers.attribute(node, kAXSubroleAttribute) as? String
                let title = AXHelpers.attribute(node, kAXTitleAttribute) as? String
                let desc = AXHelpers.attribute(node, kAXDescriptionAttribute) as? String
                let help = AXHelpers.attribute(node, kAXHelpAttribute) as? String
                let value = AXHelpers.attribute(node, kAXValueAttribute)
                let dom = AXHelpers.attribute(node, "AXDOMIdentifier") as? String
                let interesting = ["AXButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXWindow", "AXWebArea", "AXToolbar", "AXRadioButton", "AXSheet"].contains(role)
                if interesting {
                    var line = String(repeating: " ", count: min(depth, 30)) + role
                    if let subrole { line += "/\(subrole)" }
                    if let title, !title.isEmpty { line += " title=\"\(title)\"" }
                    if let desc, !desc.isEmpty { line += " desc=\"\(desc)\"" }
                    if let help, !help.isEmpty { line += " help=\"\(help)\"" }
                    if let value { line += " value=\(String(describing: value).prefix(60))" }
                    if let dom, !dom.isEmpty { line += " dom=\(dom)" }
                    if role == "AXWindow" || role == "AXWebArea" {
                        if let frame = AXHelpers.frame(node) { line += " frame=\(frame)" }
                        line += " minimised=\(AXHelpers.isMinimized(node))"
                        if let url = AXHelpers.attribute(node, "AXURL") { line += " url=\(String(describing: url).prefix(80))" }
                    }
                    var names: CFArray?
                    if role != "AXWindow", AXUIElementCopyActionNames(node, &names) == .success, let names = names as? [String] {
                        line += " actions=\(names.filter { !$0.hasPrefix("AXScroll") && $0 != "AXShowMenu" }.joined(separator: ","))"
                    }
                    out += line + "\n"
                }
                for child in AXHelpers.children(node) { walk(child, depth: depth + 1, path: path) }
            }
            for window in AXHelpers.windows(pid: app.processIdentifier) { walk(window, depth: 1, path: "") }
            out += "  (\(count) elements)\n"
        }
        try? out.write(to: folder.appendingPathComponent("webprobe.txt"), atomically: true, encoding: .utf8)
        print("SELFTEST NOTE web probe written")
    }

    /// Google Meet's buttons pressed from the notch with its window behind your windows, in the
    /// Dock and hidden. Each press shows in the notch at once and stays; the window stays where
    /// it was, your app stays in front and the pointer doesn't move; and once the page is on
    /// screen again it shows what the notch does. Everything is put back as it was after each.
    private static func pageChecks(_ app: MeetingApp, tool: MeetingTool) async {
        guard app.pressesInPlace else { return skip("\(app.name): buttons pressed in place", "this app's buttons need its window") }
        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.5)
        guard let call = tool.call, call.app == app, let running = NSRunningApplication(processIdentifier: call.pid),
              let first = MeetingTool.meetWindow(pid: call.pid) else {
            return report("\(app.name): the running tool finds the call", false)
        }
        report("\(app.name): the running tool finds the call", true)
        // Looked up afresh each time: the window's element can change on its way to the Dock and back.
        var window: AXUIElement { MeetingTool.meetWindow(pid: call.pid) ?? first }
        // Start with the window on screen, behind the app you were using, and its page readable.
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        if running.isHidden { running.unhide() }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == call.pid, let other = MeetingTool.frontApp(other: call.pid) {
            MeetingTool.activate(other.processIdentifier)
        }
        for _ in 0..<100 where MeetingTool.menuState(of: app, pid: call.pid).muted == nil { await pause(0.05) }
        await pause(1)
        let front = NSWorkspace.shared.frontmostApplication
        func shows(_ label: String) -> Bool { MeetingTool.meetPage(pid: call.pid)?.labels.contains { $0.hasPrefix(label) } ?? false }
        let hand = app.actions.first { $0.title == "Raise Hand" }
        let captions = app.actions.first { $0.title == "Captions" }
        // What each switch is in the page, and in the notch, and how to press it from the notch.
        let switches: [(name: String, page: () -> Bool?, notch: () -> Bool?, press: () -> Void)] = [
            ("mute", { MeetingTool.menuState(of: app, pid: call.pid).muted }, { tool.call?.muted }, { tool.toggleMute() }),
            ("camera", { MeetingTool.menuState(of: app, pid: call.pid).cameraOn }, { tool.call?.cameraOn }, { tool.toggleCamera() }),
            ("hand", { shows("Lower hand") }, { hand.map { tool.activeActions.contains($0.id) } }, { if let hand { tool.perform(hand) } }),
            ("captions", { shows("Turn off live captions") }, { captions.map { tool.activeActions.contains($0.id) } }, { if let captions { tool.perform(captions) } }),
        ]
        func windowsNote(_ when: String) {
            let all = AXHelpers.windows(pid: call.pid)
            let found = MeetingTool.meetWindow(pid: call.pid)
            let list = all.enumerated().map { index, w -> String in
                let title = AXHelpers.title(w) ?? ""
                let kind = title.hasPrefix("Meet") ? "Meet" : (title.isEmpty ? "untitled" : "other")
                let labels = AXHelpers.pageLabels(in: w)
                return "#\(index) \(kind) \((AXHelpers.attribute(w, kAXSubroleAttribute) as? String) ?? "-") min \(AXHelpers.isMinimized(w)) "
                    + "labels \(labels.count) leave \(labels.contains { $0.hasPrefix("Leave call") })\(found.map { CFEqual($0, w) } == true ? " ← the call" : "")"
            }
            print("SELFTEST NOTE windows \(when): " + list.joined(separator: " | "))
        }
        windowsNote("at the start")
        let start = switches.map { $0.page() }
        guard start[0] != nil, start[1] != nil else {
            return report("\(app.name): the page's buttons can be read", false, locked() ? "the screen is locked" : "no microphone or camera button")
        }
        print("SELFTEST NOTE \(app.name) at the start: " + zip(switches, start).map { "\($0.name) \(String(describing: $1))" }.joined(separator: ", "))
        func locked() -> Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow" }
        let broughtOut = "in the Dock, the captions menu brought out"
        // NOTCHSHELF_MEETING_DOCKFIRST: in a call whose captions menu hasn't been opened yet, the
        // Dock comes first, so captions there bring the window out for real.
        let places = ProcessInfo.processInfo.environment["NOTCHSHELF_MEETING_DOCKFIRST"] != nil
            ? ["in the Dock", "behind your windows", "hidden"] : ["behind your windows", "in the Dock", "hidden", broughtOut]
        if places.first == "in the Dock" {
            print("SELFTEST NOTE the captions menu is \(shows("Turn on captions") ? "in the page already" : "not in the page yet")")
        }
        for place in places {
            // A locked screen shows no page to read.
            guard !locked() else { return report("\(app.name): the screen is unlocked for the test", false, "stopped before \(place)") }
            let inDock = place.hasPrefix("in the Dock")
            // As before the captions menu has been opened in a call: the window has to come out for it.
            MeetingTool.debugBringOut = place == broughtOut
            let switches = place == broughtOut ? switches.filter { $0.name == "captions" } : switches
            let start = place == broughtOut ? [start[3]] : start
            if inDock { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
            if place == "hidden" { running.hide() }
            await pause(1.2)
            windowsNote(place)
            let minimisedBefore = AXHelpers.isMinimized(window)
            let pointer = NSEvent.mouseLocation
            var expected: [Bool?] = []
            for item in switches {
                let before = item.notch()
                let started = Date()
                item.press()
                report("\(app.name) \(place): \(item.name) shows in the notch at once", item.notch() != before && item.notch() != nil,
                       "\(String(describing: before)) → \(String(describing: item.notch()))")
                await pause(item.name == "captions" ? 2.5 : 1.2)
                print("SELFTEST NOTE \(place) \(item.name): route \(tool.lastRoute), in the Dock \(AXHelpers.isMinimized(window)), hidden \(running.isHidden), "
                      + "page reads \(String(describing: item.page())), camera \(CameraUse.isAnyCameraRunning.map { $0 ? "running" : "stopped" } ?? "?")")
                report("\(app.name) \(place): \(item.name) stays as pressed in the notch", item.notch() != before,
                       String(format: "%.1f s on: %@", Date().timeIntervalSince(started), String(describing: item.notch())))
                if place == "behind your windows" {
                    report("\(app.name) \(place): \(item.name) reaches the page", item.page() == item.notch(),
                           "page \(String(describing: item.page())), notch \(String(describing: item.notch()))")
                }
                expected.append(item.notch())
            }
            report("\(app.name) \(place): the window is where it was", AXHelpers.isMinimized(window) == minimisedBefore && running.isHidden == (place == "hidden"),
                   "in the Dock \(AXHelpers.isMinimized(window)), hidden \(running.isHidden)")
            report("\(app.name) \(place): your app stays in front", NSWorkspace.shared.frontmostApplication == front,
                   NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")
            let moved = hypot(NSEvent.mouseLocation.x - pointer.x, NSEvent.mouseLocation.y - pointer.y)
            report("\(app.name) \(place): the pointer stays still", moved < 2, String(format: "moved %.0f pt", moved))
            // On screen again: the page shows what the notch showed.
            MeetingTool.debugBringOut = false
            if inDock { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            if place == "hidden" { running.unhide() }
            if let front { MeetingTool.activate(front.processIdentifier) }
            // The page rebuilds what it shows once it's back on screen.
            let back = Date()
            while Date().timeIntervalSince(back) < 8, zip(switches, expected).contains(where: { $0.page() != $1 }) { await pause(0.1) }
            print(String(format: "SELFTEST NOTE %@ %@: the page caught up after %.1f s", app.name, place, Date().timeIntervalSince(back)))
            await pause(0.5)
            for (index, item) in switches.enumerated() {
                report("\(app.name) \(place): once on screen, the page's \(item.name) is as pressed", item.page() == expected[index],
                       "page \(String(describing: item.page())), pressed \(String(describing: expected[index]))")
                report("\(app.name) \(place): and the notch agrees about \(item.name)", item.notch() == item.page(),
                       "notch \(String(describing: item.notch()))")
            }
            // Back as it was, with the window on screen.
            for (index, item) in switches.enumerated() where item.page() != start[index] {
                item.press()
                for _ in 0..<60 where item.page() != start[index] { await pause(0.05) }
                await pause(0.6)
            }
            report("\(app.name) \(place): everything is back as it was", switches.map { $0.page() } == start,
                   switches.map { "\($0.name) \(String(describing: $0.page()))" }.joined(separator: ", "))
        }
        tool.stop()
    }

    /// Sends a 👍 from the notch with Meet behind your windows, in the Dock and hidden: it's sent,
    /// Meet's bar of reactions is closed again, Meet stays where it was with your app in front.
    private static func reactChecks(_ app: MeetingApp, tool: MeetingTool) async {
        guard app.reactions != nil else { return skip("\(app.name): reactions", "this app has none in the notch") }
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.5)
        guard let call = tool.call, call.app == app, let running = NSRunningApplication(processIdentifier: call.pid),
              let first = MeetingTool.meetWindow(pid: call.pid) else {
            return report("\(app.name): the running tool finds the call", false)
        }
        var window: AXUIElement { MeetingTool.meetWindow(pid: call.pid) ?? first }
        // Your app in front, as when you click in the notch; Meet out and behind it.
        let own = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == call.pid ? nil : $0 }
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        if running.isHidden { running.unhide() }
        await pause(1)
        if let own { MeetingTool.activate(own.processIdentifier) }
        await pause(0.5)
        let choices = tool.reactionChoices()
        report("\(app.name): React offers the call's emoji", choices.count >= 5 && choices.contains("👍"), choices.joined(separator: " "))
        func barOpen() -> Bool? {
            guard let toggle = AXHelpers.find(CallControl(label: "Send a reaction", role: "AXCheckBox"), under: window) else { return nil }
            return (AXHelpers.attribute(toggle, kAXValueAttribute) as? NSNumber)?.boolValue
        }
        for place in ["behind your windows", "in the Dock", "hidden"] {
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow" else {
                return report("\(app.name): the screen is unlocked for the test", false, "stopped before \(place)")
            }
            if place == "in the Dock" { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
            if place == "hidden" { running.hide() }
            await pause(1.2)
            let front = NSWorkspace.shared.frontmostApplication
            let pointer = NSEvent.mouseLocation
            let started = Date()
            tool.react("👍")
            while tool.lastReaction == nil && Date().timeIntervalSince(started) < 10 { await pause(0.05) }
            report("\(app.name) \(place): 👍 is sent from the notch", tool.lastReaction == true,
                   String(format: "%.1f s", Date().timeIntervalSince(started)))
            if place == "behind your windows" {
                // What shows the reaction in the call, outside the bar's own buttons.
                var seen: [String] = []
                func walk(_ e: AXUIElement, _ d: Int) {
                    let role = (AXHelpers.attribute(e, kAXRoleAttribute) as? String) ?? "-"
                    for key in [kAXDescriptionAttribute, kAXValueAttribute, kAXTitleAttribute] {
                        if let text = AXHelpers.attribute(e, key) as? String, text.contains("👍"), role != "AXButton" {
                            seen.append("\(role) '\(text.prefix(60))'")
                        }
                    }
                    guard d < 40 else { return }
                    for c in AXHelpers.children(e) { walk(c, d + 1) }
                }
                for _ in 0..<6 where seen.isEmpty { walk(window, 0); await pause(0.25) }
                print("SELFTEST NOTE the reaction in the page: \(Set(seen).sorted().joined(separator: " | "))")
            }
            await pause(0.5)
            report("\(app.name) \(place): the window is where it was",
                   AXHelpers.isMinimized(window) == (place == "in the Dock") && running.isHidden == (place == "hidden"),
                   "in the Dock \(AXHelpers.isMinimized(window)), hidden \(running.isHidden)")
            report("\(app.name) \(place): your app stays in front", NSWorkspace.shared.frontmostApplication == front,
                   NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")
            report("\(app.name) \(place): the pointer stays still", hypot(NSEvent.mouseLocation.x - pointer.x, NSEvent.mouseLocation.y - pointer.y) < 2)
            if place == "in the Dock" { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            if place == "hidden" { running.unhide() }
            if let own { MeetingTool.activate(own.processIdentifier) }
            await pause(1.5)
            report("\(app.name) \(place): Meet's bar of reactions is closed again", barOpen() == false,
                   String(describing: barOpen()))
        }
        tool.stop()
    }

    /// Presses Share Screen from the notch, answers Safari's prompt, finds the whole screen in
    /// macOS's picker and then cancels the picker: everything a share does, but nothing shared.
    private static func shareDryRun(front: String) async {
        let tool = ToolCenter.shared.meeting
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.5)
        guard let call = tool.call, call.app.pressesInPlace, let share = call.app.actions.first(where: { $0.title == "Share Screen" }) else {
            return report("a Meet call with Share Screen is found", false)
        }
        if front == "meet" { MeetingTool.activate(call.pid) }
        if front == "own" { NSApp.activate(ignoringOtherApps: true) }
        await pause(0.8)
        print("SELFTEST NOTE in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
        var found = false
        SharingPicker.testPick = {
            if let picker = SharingPicker.window() {
                var button = SharingPicker.entireScreenButton(in: picker)
                for _ in 0..<50 where button == nil {
                    await pause(0.03)
                    button = SharingPicker.entireScreenButton(in: picker)
                }
                found = button != nil
                if let cancel = SharingPicker.cancelButton(in: picker) { AXUIElementPerformAction(cancel, kAXPressAction as CFString) }
            }
        }
        defer { SharingPicker.testPick = nil }
        let started = Date()
        tool.perform(share)
        // Until the picker has come and gone, or the notch has given up.
        var sawPicker = false
        while Date().timeIntervalSince(started) < 10 {
            if SharingPicker.window() != nil { sawPicker = true }
            if sawPicker && SharingPicker.window() == nil { break }
            await pause(0.05)
        }
        await pause(1)
        report("Safari's prompt is answered and macOS's picker opens", sawPicker || found)
        report("the picker's whole-screen choice is found", found)
        // Closed with nothing picked, the picker leaves Meet saying it needs permission.
        var refusal = MeetingTool.shareRefusal(pid: call.pid)
        for _ in 0..<20 where refusal == nil && found {
            await pause(0.1)
            refusal = MeetingTool.shareRefusal(pid: call.pid)
        }
        if let refusal {
            AXUIElementPerformAction(refusal, kAXPressAction as CFString)
            await pause(0.5)
            report("Meet's message about permission is closed", MeetingTool.shareRefusal(pid: call.pid) == nil)
        } else {
            print("SELFTEST NOTE Meet showed no message about permission")
        }
        await pause(1)
        let labels = MeetingTool.meetPage(pid: call.pid)?.labels ?? []
        report("nothing is shared", !labels.contains { $0.hasPrefix("You are presenting") } && labels.contains { $0.hasPrefix("Share screen") })
        report("no prompt is left open", !MeetingTool.promptIsOpen(pid: call.pid) && SharingPicker.window() == nil)
        print("SELFTEST NOTE in front after: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
        tool.stop()
    }

    /// Exploring, only with the person's go-ahead, in a call of their own: shares the whole
    /// screen from the notch for a few seconds, lists what the page shows meanwhile, stops the
    /// share from the notch (or with what the page offers) and checks it stopped.
    private static func shareProbe(_ app: MeetingApp, tool: MeetingTool, inDock: Bool) async {
        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.5)
        guard let call = tool.call, call.app == app, app.pressesInPlace,
              let share = app.actions.first(where: { $0.title == "Share Screen" }),
              let window = MeetingTool.meetWindow(pid: call.pid) else {
            return report("\(app.name): a call with Share Screen is found", false)
        }
        func labels() -> [String] { AXHelpers.pageLabels(in: window) }
        // The name the person joined with shows in some labels, which may come and go: it's
        // left out of what's printed.
        var names = Set<String>()
        func shown(_ list: [String]) -> String {
            for label in list where label.hasPrefix("More options for ") { names.insert(String(label.dropFirst("More options for ".count))) }
            return list.map { label in names.reduce(label) { $0.replacingOccurrences(of: $1, with: "<name>") } }.joined(separator: " | ")
        }
        func frontName() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "-" }
        if inDock {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            await pause(1.2)
        }
        let before = labels()
        let front = NSWorkspace.shared.frontmostApplication
        print("SELFTEST NOTE before: front \(frontName()), in the Dock \(AXHelpers.isMinimized(window)), labels: \(shown(before))")
        func watch(_ what: String, for seconds: Double) async {
            let began = Date()
            var last = ""
            while Date().timeIntervalSince(began) < seconds {
                let now = labels()
                let line = "prompt \(MeetingTool.promptIsOpen(pid: call.pid)), front \(frontName()), in the Dock \(AXHelpers.isMinimized(window)), "
                    + "notch \(tool.activeActions.contains(share.id) ? "sharing" : "not sharing"), "
                    + "added: \(shown(now.filter { !before.contains($0) })), gone: \(shown(before.filter { !now.contains($0) }))"
                if line != last { print(String(format: "SELFTEST NOTE %@ %.2f s: %@", what, Date().timeIntervalSince(began), line)); last = line }
                await pause(0.05)
            }
        }
        let started = Date()
        tool.perform(share)
        await watch("sharing", for: 5)
        report("\(app.name): your app is in front while sharing", NSWorkspace.shared.frontmostApplication == front, frontName())
        report("\(app.name): the window is where it was", AXHelpers.isMinimized(window) == inDock)
        let during = labels()
        print("SELFTEST NOTE while sharing (\(String(format: "%.1f", Date().timeIntervalSince(started))) s): \(shown(during))")
        // Buttons named by a title only, which the labels above leave out.
        var titled: [String] = []
        func titles(_ e: AXUIElement, _ d: Int) {
            if (AXHelpers.attribute(e, kAXRoleAttribute) as? String) == "AXButton", let t = AXHelpers.title(e), !t.isEmpty,
               ((AXHelpers.attribute(e, kAXDescriptionAttribute) as? String) ?? "").isEmpty {
                titled.append(t)
            }
            guard d < 40 else { return }
            for c in AXHelpers.children(e) { titles(c, d + 1) }
        }
        titles(window, 0)
        print("SELFTEST NOTE buttons with a title only: \(shown(titled))")
        report("\(app.name): the notch shows the share", tool.activeActions.contains(share.id))
        // Stopped from the notch; if its button isn't the one the page offers, with what the page offers.
        tool.perform(share)
        await watch("stopping", for: 3)
        var after = labels()
        let stopped = !after.contains { $0.hasPrefix("You are presenting") } && after.contains { $0.hasPrefix("Share screen") }
        report("\(app.name): the share is stopped from the notch", stopped, shown(after.filter { !before.contains($0) }))
        if !stopped {
            for label in titled where label.hasPrefix("Stop") && (label.localizedCaseInsensitiveContains("present") || label.localizedCaseInsensitiveContains("shar")) {
                if let element = AXHelpers.find(CallControl(menuItem: label), under: window) {
                    print("SELFTEST NOTE pressing \(shown([label])) to stop the share")
                    AXUIElementPerformAction(element, kAXPressAction as CFString)
                    await watch("stopping by the page", for: 3)
                    after = labels()
                    if after.contains(where: { $0.hasPrefix("Share screen") }) { break }
                }
            }
            report("\(app.name): the share is stopped", after.contains { $0.hasPrefix("Share screen") }, shown(after))
        }
        report("\(app.name): the notch shows no share", !tool.activeActions.contains(share.id))
        if inDock {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            if let front { MeetingTool.activate(front.processIdentifier) }
            await pause(1.5)
            print("SELFTEST NOTE on screen again: \(shown(labels()))")
        }
        tool.stop()
    }

    /// The call controls in a page, with the values of the switches.
    static func webControls(pid: pid_t) -> String {
        var found: [String] = []
        func walk(_ node: AXUIElement, depth: Int) {
            guard depth < 40 else { return }
            let role = AXHelpers.attribute(node, kAXRoleAttribute) as? String ?? ""
            if role == "AXMenuBar" || role == "AXToolbar" { return }
            if ["AXButton", "AXCheckBox", "AXPopUpButton"].contains(role), let desc = AXHelpers.attribute(node, kAXDescriptionAttribute) as? String, !desc.isEmpty {
                let value = role == "AXCheckBox" ? "=\(AXHelpers.attribute(node, kAXValueAttribute).map { "\($0)" } ?? "?")" : ""
                found.append(desc + value)
            }
            for child in AXHelpers.children(node) { walk(child, depth: depth + 1) }
        }
        for window in AXHelpers.windows(pid: pid) { walk(window, depth: 0) }
        return found.joined(separator: " | ")
    }

    /// Exploring: presses the page's controls by their labels, one after another, reporting
    /// what the page shows after each and whether the app came forward.
    private static func webPress(_ labels: [String]) async {
        guard let app = MeetingTool.meetBrowser() else { return report("a Meet window is found", false) }
        let pid = app.processIdentifier
        func state() -> String {
            let window = AXHelpers.windows(pid: pid).first
            return "front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-"), minimised \(window.map(AXHelpers.isMinimized) ?? false), hidden \(app.isHidden)"
        }
        print("SELFTEST NOTE before: \(state())")
        print("SELFTEST NOTE controls: \(webControls(pid: pid))")
        let env = ProcessInfo.processInfo.environment
        var blank: NSWindow?
        if env["NOTCHSHELF_MEETING_WEBCOVER"] != nil, let screen = NSScreen.screens.first {
            // A plain grey window of the test's over the whole screen, so Meet is covered.
            let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.backgroundColor = .darkGray
            window.isReleasedWhenClosed = false
            window.orderFrontRegardless()
            blank = window
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            print("SELFTEST NOTE covered: \(state())")
        }
        if env["NOTCHSHELF_MEETING_WEBHIDE"] != nil {
            app.hide()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            print("SELFTEST NOTE hidden: \(state())")
        }
        defer {
            blank?.orderOut(nil)
            if env["NOTCHSHELF_MEETING_WEBHIDE"] != nil { app.unhide() }
        }
        if let wanted = ProcessInfo.processInfo.environment["NOTCHSHELF_MEETING_WEBMINIMISED"], let window = AXHelpers.windows(pid: pid).first {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, (wanted == "1") as CFBoolean)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            print("SELFTEST NOTE after setting minimised \(wanted): \(state())")
            print("SELFTEST NOTE controls: \(webControls(pid: pid))")
        }
        for label in labels {
            let started = Date()
            guard let element = AXHelpers.find(CallControl(label: label), in: pid) ?? AXHelpers.find(CallControl(menuItem: label), in: pid) else {
                report("\(label): found", false)
                continue
            }
            let found = Date().timeIntervalSince(started)
            let pressed = AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            report("\(label): pressed", pressed, String(format: "found in %.2f s", found))
            try? await Task.sleep(nanoseconds: 900_000_000)
            print("SELFTEST NOTE after \(label): \(state())")
            print("SELFTEST NOTE controls: \(webControls(pid: pid))")
            let windows = AXHelpers.windows(pid: pid).map { window -> String in
                let sheets = AXHelpers.children(window).filter { (AXHelpers.attribute($0, kAXRoleAttribute) as? String) == "AXSheet" }
                return "\(AXHelpers.attribute(window, kAXSubroleAttribute) as? String ?? "?") \(AXHelpers.frame(window).map { "\($0)" } ?? "-") sheets \(sheets.count)"
            }
            print("SELFTEST NOTE windows: \(windows.joined(separator: "; ")); macOS picker \(SharingPicker.window() != nil ? "open" : "closed")")
        }
        if blank != nil || env["NOTCHSHELF_MEETING_WEBHIDE"] != nil {
            blank?.orderOut(nil)
            blank = nil
            if env["NOTCHSHELF_MEETING_WEBHIDE"] != nil { app.unhide() }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            print("SELFTEST NOTE shown again: \(state())")
            print("SELFTEST NOTE controls: \(webControls(pid: pid))")
        }
    }

    /// What's on screen every 10 ms, read on a background queue: Control Centre's panels and
    /// pickers, and NotchShelf's cover.
    final class ScreenWatch: @unchecked Sendable {
        struct Sample {
            let at: TimeInterval
            let panels: [CGRect]
            let panelLayer: Int?
            let cover: CGRect?
            let coverLayer: Int?
        }
        private let lock = NSLock()
        private var list: [Sample] = []
        private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        private let started = Date()

        init(centre: pid_t, coverLayer: Int) {
            let own = getpid()
            timer.schedule(deadline: .now(), repeating: .milliseconds(10))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                var panels: [CGRect] = []
                var panelLayer: Int?
                var cover: CGRect?
                var foundLayer: Int?
                for info in windows {
                    guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                          let rect = CGRect(dictionaryRepresentation: bounds),
                          (info[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
                    let pid = info[kCGWindowOwnerPID as String] as? pid_t
                    let layer = info[kCGWindowLayer as String] as? Int ?? 0
                    if pid == centre && rect.height > 40 {
                        panels.append(rect)
                        panelLayer = max(panelLayer ?? layer, layer)
                    } else if pid == own && layer == coverLayer {
                        cover = rect
                        foundLayer = layer
                    }
                }
                let sample = Sample(at: Date().timeIntervalSince(self.started), panels: panels, panelLayer: panelLayer,
                                    cover: cover, coverLayer: foundLayer)
                self.lock.lock(); self.list.append(sample); self.lock.unlock()
            }
            timer.resume()
        }

        func stop() -> [Sample] {
            timer.cancel()
            lock.lock(); defer { lock.unlock() }
            return list
        }
    }

    /// Opens macOS's call panel with the cover on, pressing nothing in it, and checks from what's
    /// on screen every 10 ms that the cover is up before the panel shows, hides all of it and the
    /// menu bar item, and goes once the panel has gone. Also checks the cover looks the same as
    /// what it covers. Nothing in the call changes.
    private static func coverChecks(_ app: MeetingApp) async {
        guard app.panelCamera != nil else { return skip("\(app.name): the call panel cover", "this app's buttons don't use macOS's call panel") }
        guard CGPreflightScreenCaptureAccess() else { return report("NotchShelf may take screen pictures (Screen & System Audio Recording)", false) }
        report("NotchShelf may take screen pictures (Screen & System Audio Recording)", true)
        guard AppSettings.shared.meetingCoverPanel else { return report("Hiding the call panel is switched on", false) }
        guard let centre = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first,
              let extra = CallPanel.menuExtra(), let extraFrame = AXHelpers.frame(extra) else {
            return report("macOS's call panel is in the menu bar", false)
        }
        let notch = NSApp.windows.first { $0 is NotchPanel }.map { ScreenGeometry.cg(fromCocoa: $0.frame) }
        let started = Date()
        await ScreenCover.prepare()
        note("getting ready to take pictures", String(format: "%.2f s", Date().timeIntervalSince(started)))
        let shapeKey = "meetingCallPanelShape"
        let savedShape = UserDefaults.standard.array(forKey: shapeKey)
        for (index, run) in ["before the panel's place is known", "with the panel's place known", "a second time"].enumerated() {
            if index == 0 { UserDefaults.standard.removeObject(forKey: shapeKey) }
            let area = CallPanel.coverArea(extra: extraFrame)
            let watch = ScreenWatch(centre: centre.processIdentifier, coverLayer: ScreenCover.level.rawValue)
            let begun = Date()
            let opened = await CallPanel.peek(cover: true)
            let took = Date().timeIntervalSince(begun)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let samples = watch.stop()
            report("cover \(run): the panel opened and closed", opened && !CallPanel.panelIsOpen(), String(format: "in %.2f s, picture %.0f ms", took, ScreenCover.lastCaptureTime * 1000))
            let withPanel = samples.filter { !$0.panels.isEmpty }
            guard let first = withPanel.first, let last = withPanel.last else {
                report("cover \(run): the panel was seen on screen", false)
                continue
            }
            let panelArea = withPanel.flatMap(\.panels).dropFirst().reduce(withPanel[0].panels[0]) { $0.union($1) }
            note("cover \(run)", "panel \(panelArea) at layer \(first.panelLayer ?? -1), on screen \(String(format: "%.2f–%.2f s", first.at, last.at)); cover area \(area)")
            let uncovered = withPanel.filter { sample in
                guard let cover = sample.cover else { return true }
                let screen = CGRect(origin: .zero, size: NSScreen.screens.first?.frame.size ?? .zero)
                return sample.panels.contains { !cover.insetBy(dx: -1, dy: -1).contains($0.intersection(screen)) }
            }
            report("cover \(run): the panel is covered all the time it's on screen", uncovered.isEmpty,
                   uncovered.isEmpty ? "\(withPanel.count) samples" : "uncovered in \(uncovered.count) of \(withPanel.count) samples, first at \(String(format: "%.2f s", uncovered[0].at))")
            let coverFirst = samples.first { $0.cover != nil }
            report("cover \(run): the cover is up before the panel shows", (coverFirst?.at ?? 99) < first.at,
                   coverFirst.map { String(format: "cover %.3f s, panel %.3f s", $0.at, first.at) } ?? "no cover seen")
            report("cover \(run): the cover is above the panel", (first.coverLayer ?? 0) > (first.panelLayer ?? 0) || withPanel.contains { ($0.coverLayer ?? 0) > ($0.panelLayer ?? 0) })
            report("cover \(run): the menu bar item is covered", area.contains(extraFrame))
            let coverLast = samples.last { $0.cover != nil }
            let lingered = (coverLast?.at ?? 0) - last.at
            report("cover \(run): the cover goes once the panel has gone", samples.last?.cover == nil && lingered < 0.25,
                   String(format: "%.2f s after the panel", lingered))
            if let notch { note("cover \(run): overlaps the notch window", area.intersects(notch) ? "yes" : "no") }
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
        if savedShape == nil { note("the panel's place", "\(UserDefaults.standard.array(forKey: shapeKey) ?? [])") }
        // The picture looks the same as the screen: covered and not covered, as a picture of the screen sees it.
        for (name, area) in [("the panel's area", CallPanel.coverArea(extra: extraFrame)),
                             ("the whole screen", CGRect(origin: .zero, size: NSScreen.screens.first?.frame.size ?? .zero))] {
            ScreenCover.debugCapturable = true
            let cover = await ScreenCover.show(over: area)
            ScreenCover.debugCapturable = false
            guard let cover else {
                report("a cover over \(name) can be put up", false)
                continue
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            let seen = await ScreenCover.picture(of: cover.area, cover: cover)
            let notchAbove = NSApp.windows.first { $0 is NotchPanel }.map { $0.level.rawValue > ScreenCover.level.rawValue } ?? false
            cover.removeNow()
            let difference = seen.map { pixelDifference(cover.image, $0) }
            report("the cover over \(name) looks the same as the screen", (difference ?? 1) < 0.01,
                   difference.map { String(format: "%.2f%% of pixels differ", $0 * 100) } ?? "no picture")
            report("the notch stays live above the cover over \(name), and goes back after",
                   notchAbove && (NSApp.windows.first { $0 is NotchPanel }?.level.rawValue ?? 0) == NSWindow.Level.mainMenu.rawValue + 3)
        }
    }

    private static func note(_ name: String, _ detail: String) { print("SELFTEST NOTE \(name): \(detail)") }

    /// The share of pixels that differ by more than a few levels in any channel.
    private static func pixelDifference(_ a: CGImage, _ b: CGImage) -> Double {
        guard a.width == b.width, a.height == b.height else { return 1 }
        func pixels(_ image: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
            data.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                        bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return data
        }
        let first = pixels(a), second = pixels(b)
        var differ = 0
        for index in stride(from: 0, to: first.count, by: 4) {
            if abs(Int(first[index]) - Int(second[index])) > 3 || abs(Int(first[index + 1]) - Int(second[index + 1])) > 3
                || abs(Int(first[index + 2]) - Int(second[index + 2])) > 3 { differ += 1 }
        }
        return Double(differ) / Double(first.count / 4)
    }

    /// A call that began without Core Audio saying so is still found: the running tool is made
    /// to miss the call once, then left alone, with nothing about the mic changing. It must find
    /// the call by itself within a few seconds, and at once when an app comes forward.
    private static func lookoutChecks(_ app: MeetingApp, tool: MeetingTool) async {
        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.5)
        report("\(app.name): the running tool finds the call", tool.call?.app == app)
        for trigger in ["nothing", "an app coming forward"] {
            tool.debugIgnoreCalls = true
            tool.refresh()
            report("\(app.name): with the call missed, the tool keeps looking out for one", tool.call == nil && tool.isLookingOut)
            tool.debugIgnoreCalls = false
            let started = Date()
            if trigger != "nothing" {
                NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                                                           userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
            }
            var found: Double?
            while Date().timeIntervalSince(started) < 4 && found == nil {
                await pause(0.05)
                if tool.call?.app == app { found = Date().timeIntervalSince(started) }
            }
            let limit = trigger == "nothing" ? 2.6 : 0.3
            report("\(app.name): after \(trigger), the missed call is found within \(limit) s", (found ?? 99) <= limit,
                   found.map { String(format: "after %.2f s", $0) } ?? "not within 4 s")
            report("\(app.name): once found, the tool stops looking out", !tool.isLookingOut)
            await pause(0.5)
        }
        tool.stop()
    }

    /// Presses the notch's Add People with the call window in the Dock, behind another app and
    /// hidden: checks its sheet comes up on its own in the middle of the screen, with the call
    /// window hidden behind it and the pointer still, and that once the sheet is cancelled the
    /// window goes back where it was, as it was, with the other app in front.
    private static func addCentreChecks(_ app: MeetingApp, pid: pid_t, tool: MeetingTool) async {
        guard let add = app.actions.first(where: { $0.title == "Add People" }), add.sheetSize != nil,
              let window = AXHelpers.windows(pid: pid).first, let running = NSRunningApplication(processIdentifier: pid),
              let startFrame = AXHelpers.frame(window) else { return }
        let startMinimised = AXHelpers.isMinimized(window)
        guard let other = MeetingTool.frontApp(other: pid)
                ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
        let otherName = other.localizedName ?? "the other app"
        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        let screen = NSScreen.screens.first?.frame ?? .zero
        // FaceTime rounds its window's height by a point or two.
        func same(_ a: CGRect?, _ b: CGRect?) -> Bool {
            guard let a, let b else { return false }
            return abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 && abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
        }
        func show() async {
            if running.isHidden { running.unhide() }
            if AXHelpers.isMinimized(window) { AXHelpers.setMinimized(window, false) }
            await pause(0.8)
        }
        for situation in ["in the Dock", "behind \(otherName)", "hidden"] {
            switch situation {
            case "in the Dock":
                if !AXHelpers.isMinimized(window) {
                    MeetingTool.activate(pid)
                    await pause(0.6)
                    await MeetingTool.minimize(window, pid: pid, reveal: app.revealControls)
                }
                MeetingTool.activate(other.processIdentifier)
            case "hidden":
                await show()
                MeetingTool.activate(other.processIdentifier)
                await pause(0.4)
                running.hide()
            default:
                await show()
                MeetingTool.activate(other.processIdentifier)
            }
            await pause(1)
            let frameBefore = AXHelpers.frame(window)
            let minimisedBefore = AXHelpers.isMinimized(window)
            let hiddenBefore = running.isHidden
            print("SELFTEST NOTE \(situation): window \(frameBefore.map { "\($0)" } ?? "-"), in the Dock \(minimisedBefore), hidden \(hiddenBefore)")
            let watching = watch(call: pid)
            let started = Date()
            tool.perform(add)
            var sheet: AXUIElement?
            var after: Double?
            while Date().timeIntervalSince(started) < 5 && sheet == nil {
                await pause(0.03)
                if !AXHelpers.isMinimized(window), let found = AXHelpers.sheet(in: window) {
                    sheet = found
                    after = Date().timeIntervalSince(started)
                }
            }
            await pause(0.8)
            watching.on = false
            let sheetFrame = sheet.flatMap(AXHelpers.frame)
            let windowFrame = AXHelpers.frame(window)
            report("\(app.name) \(situation): Add People shows its sheet", sheet != nil && !running.isHidden,
                   after.map { String(format: "after %.2f s, route %@", $0, tool.lastRoute) } ?? "no sheet in 5 s")
            report("\(app.name) \(situation): the sheet is in the middle of the screen",
                   sheetFrame.map { abs($0.midX - screen.midX) < 2 && abs($0.midY - screen.height / 2) < 2 } ?? false,
                   "\(sheetFrame.map { "\($0)" } ?? "-")")
            report("\(app.name) \(situation): only the sheet shows, the call window hidden behind it",
                   windowFrame.flatMap { frame in sheetFrame.map { $0.insetBy(dx: -1, dy: -1).contains(frame) } } ?? false,
                   "window \(windowFrame.map { "\($0)" } ?? "-")")
            report("\(app.name) \(situation): \(app.name) is in front, to type in the sheet",
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
            report("\(app.name) \(situation): the pointer stays still", watching.moved < 1, watching.summary)

            // Cancelled, as a person would.
            if let cancel = AXHelpers.find(CallControl(label: "Cancel"), in: pid) {
                AXUIElementPerformAction(cancel, kAXPressAction as CFString)
            } else {
                escape()
            }
            let closed = Date()
            var restored = false
            while Date().timeIntervalSince(closed) < 5 && !restored {
                await pause(0.1)
                restored = same(AXHelpers.frame(window), frameBefore) && AXHelpers.isMinimized(window) == minimisedBefore
                    && running.isHidden == hiddenBefore && AXHelpers.sheet(in: window) == nil
            }
            report("\(app.name) \(situation): once the sheet closes, the window goes back as it was", restored,
                   String(format: "after %.2f s; ", Date().timeIntervalSince(closed))
                   + "window \(AXHelpers.frame(window).map { "\($0)" } ?? "-"), in the Dock \(AXHelpers.isMinimized(window)), hidden \(running.isHidden)")
            await pause(0.4)
            report("\(app.name) \(situation): \(otherName) is in front again",
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == other.processIdentifier,
                   "in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
            await pause(0.6)
        }

        // As it was before the test.
        await show()
        AXHelpers.setFrame(window, startFrame)
        await pause(0.4)
        if startMinimised {
            MeetingTool.activate(pid)
            await pause(0.6)
            await MeetingTool.minimize(window, pid: pid, reveal: app.revealControls)
        }
        MeetingTool.activate(other.processIdentifier)
        tool.stop()
        report("\(app.name)'s window is back as it was before the test",
               same(AXHelpers.frame(window), startFrame) && AXHelpers.isMinimized(window) == startMinimised,
               "\(AXHelpers.frame(window).map { "\($0)" } ?? "-")")
    }

    /// The notch's Share Screen and Stop Sharing, through the panel as for the whole screen, but
    /// with the test's own empty window picked in the picker instead: checks the app you were in
    /// stays in front through both, and the share really starts and stops.
    private static func shareFocusCheck(_ app: MeetingApp, pid: pid_t, tool: MeetingTool) async {
        guard let share = app.actions.first(where: { $0.title == "Share Screen" }), let toggle = share.panelControl else { return }
        let home = CGEvent(source: nil)?.location ?? .zero
        let notch = AppModel.shared.notch
        notch.lockInteraction()
        defer { notch.unlockInteraction() }
        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        guard await panelSaysSharing(toggle) == false else {
            report("\(app.name): not sharing before the focus check", false)
            return
        }
        let blank = makeShareTestWindow()
        SharingPicker.testPick = { await pickShareTestWindow(blank) }
        defer { SharingPicker.testPick = nil }
        let yours = MeetingTool.frontApp(other: pid)
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        if let yours { MeetingTool.activate(yours.processIdentifier) }
        await pause(0.6)
        func inFront() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "-" }
        func yoursInFront() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == yours?.processIdentifier }
        print("SELFTEST NOTE before sharing, in front: \(inFront())")

        tool.perform(share)
        await pause(4)
        report("\(app.name): \(yours?.localizedName ?? "your app") is still in front once the share has started", yoursInFront(), "in front: \(inFront())")
        await glide(from: CGEvent(source: nil)?.location ?? home, to: home)
        report("\(app.name): the test window is really shared", await panelSaysSharing(toggle) == true && tool.activeActions.contains(share.id))
        tool.perform(share)
        await pause(1.5)
        report("\(app.name): \(yours?.localizedName ?? "your app") is still in front once the share has stopped", yoursInFront(), "in front: \(inFront())")
        let stopped = await panelSaysSharing(toggle) == false
        report("\(app.name): and the share really stopped", stopped && !tool.activeActions.contains(share.id))
        // Never leave a picker open or anything shared.
        if SharingPicker.window() != nil { _ = await cancelSharingPicker() }
        if !stopped, await panelSaysSharing(toggle) == true { _ = await CallPanel.press(toggle) }
        blank.close()
        tool.stop()
    }

    /// Shares the whole screen with the notch's Share Screen (run it in a call with nobody else
    /// in it): checks the button turns into Stop Sharing at once, the share starts with no
    /// picker left to answer, and neither the pointer nor the call window moves; then stops it
    /// with Stop Sharing. Then shares started in FaceTime itself (of an empty test window of
    /// the test's own) show in the notch, whether stopped there or with the notch, and
    /// cancelling FaceTime's own picker leaves the button alone.
    private static func shareAndStop(_ app: MeetingApp, pid: pid_t, tool: MeetingTool, folder: URL?) async {
        guard let share = app.actions.first(where: { $0.title == "Share Screen" }), let toggle = share.panelControl else { return }
        let previous = MeetingTool.frontApp(other: pid)
        let home = CGEvent(source: nil)?.location ?? .zero
        let notch = AppModel.shared.notch
        notch.lockInteraction()
        defer { notch.unlockInteraction() }
        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.6)
        func on() -> Bool { tool.activeActions.contains(share.id) }
        let sharingBefore = await panelSaysSharing(toggle)
        report("\(app.name): Share Screen shows as Share Screen before sharing", !on() && sharingBefore == false,
               "panel says sharing: \(sharingBefore.map { "\($0)" } ?? "unknown")")
        guard sharingBefore == false else { return }
        // An app of yours in front, as when you press the notch while working.
        let yours = previous ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        if let yours { MeetingTool.activate(yours.processIdentifier) }
        await pause(0.5)
        func yoursInFront() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == yours?.processIdentifier }

        // The whole screen, from the notch.
        var watching = watch(call: pid)
        let started = Date()
        tool.perform(share)
        report("\(app.name): Share Screen turns into Stop Sharing at once", on())
        var pickerShown: Double?
        var pickerGone: Double?
        while Date().timeIntervalSince(started) < 6 && pickerGone == nil {
            await pause(0.02)
            let open = SharingPicker.window() != nil
            if open && pickerShown == nil { pickerShown = Date().timeIntervalSince(started) }
            if !open && pickerShown != nil { pickerGone = Date().timeIntervalSince(started) }
        }
        await pause(1)
        watching.on = false
        report("\(app.name): the whole screen is picked with no picker left to answer", pickerGone != nil,
               pickerShown.map { shown in String(format: "picker up at %.2f s", shown) + (pickerGone.map { String(format: ", gone at %.2f s", $0) } ?? ", still open") } ?? "no picker seen")
        report("\(app.name): sharing leaves the pointer alone", watching.moved < 1, watching.summary + ", route \(tool.lastRoute)")
        report("\(app.name): sharing leaves the call window where it was", !watching.callInFront)
        report("\(app.name): \(yours?.localizedName ?? "your app") is still the app in front after sharing", yoursInFront(),
               "in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
        let sharingNow = await panelSaysSharing(toggle)
        report("\(app.name): the call is really sharing", sharingNow == true)
        await pause(2)
        report("\(app.name): the button stays Stop Sharing", on())

        watching = watch(call: pid)
        tool.perform(share)
        report("\(app.name): pressing Stop Sharing turns the button back at once", !on())
        await pause(1.5)
        watching.on = false
        report("\(app.name): Stop Sharing really stops the share", await panelSaysSharing(toggle) == false)
        report("\(app.name): stopping leaves the pointer alone", watching.moved < 1, watching.summary + ", route \(tool.lastRoute)")
        report("\(app.name): stopping leaves the call window where it was", !watching.callInFront)
        report("\(app.name): \(yours?.localizedName ?? "your app") is still the app in front after stopping", yoursInFront(),
               "in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
        tool.refresh()
        await pause(0.5)
        report("\(app.name): the button stays Share Screen once the share has stopped", !on())
        if sharingNow == true, await panelSaysSharing(toggle) != false {
            // Never leave the screen shared.
            _ = await CallPanel.press(toggle)
        }

        // Shares started in FaceTime itself, of the test's own empty window.
        let blank = makeShareTestWindow()
        for stopper in ["\(app.name) itself", "the notch"] {
            _ = await MeetingTool.press(share.steps, in: pid, reveal: app.revealControls, returnFocus: false)
            for _ in 0..<40 where SharingPicker.window() == nil { await pause(0.1) }
            await pickShareTestWindow(blank)
            let picked = Date()
            var lit: Double?
            while Date().timeIntervalSince(picked) < 4 && lit == nil {
                await pause(0.05)
                if on() { lit = Date().timeIntervalSince(picked) }
            }
            report("\(app.name): a share started in \(app.name) itself turns the button into Stop Sharing", lit != nil,
                   lit.map { String(format: "after %.2f s", $0) } ?? "not within 4 s")
            await glide(from: CGEvent(source: nil)?.location ?? home, to: home)
            if stopper == "the notch" {
                tool.perform(share)
            } else if let shown = await MeetingTool.bringForward(pid), let reveal = app.revealControls {
                let was = MeetingTool.pointerOver(reveal, in: pid)
                for _ in 0..<20 where AXHelpers.find(CallControl(id: "stop"), in: pid) == nil { await pause(0.05) }
                if let stop = AXHelpers.find(CallControl(id: "stop"), in: pid) {
                    AXUIElementPerformAction(stop, kAXPressAction as CFString)
                }
                // As someone who clicked it would, the pointer stays a moment.
                await pause(1.5)
                if let was { MeetingTool.movePointer(to: was) }
                await MeetingTool.putBack(shown, pid: pid, reveal: reveal)
            }
            await pause(1.5)
            let stillSharing = await panelSaysSharing(toggle)
            report("\(app.name): stopping it from \(stopper) turns the button back and stops the share",
                   !on() && stillSharing == false, "button on: \(on()), sharing: \(stillSharing.map { "\($0)" } ?? "unknown")")
        }

        // Cancelling FaceTime's own picker.
        for way in ["its Cancel button", "a click on Cancel", "Escape"] {
            _ = await MeetingTool.press(share.steps, in: pid, reveal: app.revealControls, returnFocus: false)
            var open = false
            for _ in 0..<40 where !open {
                await pause(0.1)
                open = SharingPicker.window() != nil
            }
            switch way {
            case "Escape":
                await pause(0.8)
                escape()
            case "a click on Cancel":
                await pause(0.8)
                if let picker = SharingPicker.window(), let cancel = SharingPicker.cancelButton(in: picker),
                   let frame = AXHelpers.frame(cancel) {
                    let point = CGPoint(x: frame.midX, y: frame.midY)
                    await glide(from: CGEvent(source: nil)?.location ?? home, to: point)
                    await pause(0.3)
                    let source = CGEventSource(stateID: .hidSystemState)
                    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                        await pause(0.08)
                    }
                } else {
                    report("\(app.name): the picker's Cancel button is found", false)
                    _ = await cancelSharingPicker()
                }
            default:
                _ = await cancelSharingPicker()
            }
            await pause(1.5)
            report("\(app.name): closing \(app.name)'s picker with \(way) leaves the button as Share Screen",
                   open && !on() && SharingPicker.window() == nil)
        }

        blank.close()
        await pause(1)
        tool.stop()
        await glide(from: CGEvent(source: nil)?.location ?? home, to: home)
        if let previous { MeetingTool.activate(previous.processIdentifier) }
    }

    /// Presses one extra button the way the notch does, checks the pointer comes back, lists
    /// the windows that appeared (the screen-sharing picker may belong to macOS rather than the
    /// call app), photographs the screen and closes what opened.
    private static func oneAction(_ title: String, app: MeetingApp, pid: pid_t, folder: URL?) async {
        guard let action = app.actions.first(where: { $0.title == title }) else {
            report("\(app.name) has a \(title) button", false)
            return
        }
        func onScreen() -> [String: String] {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            var found: [String: String] = [:]
            for window in list {
                let number = "\(window[kCGWindowNumber as String] ?? 0)"
                let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
                found[number] = "\(window[kCGWindowOwnerName as String] ?? "?") layer \(window[kCGWindowLayer as String] ?? "?") "
                    + "\(bounds["X"] ?? 0),\(bounds["Y"] ?? 0) \(bounds["Width"] ?? 0)x\(bounds["Height"] ?? 0)"
            }
            return found
        }
        let before = onScreen()
        let pointer = CGEvent(source: nil)?.location ?? .zero
        let started = Date()
        let pressed = await MeetingTool.press(action.steps, in: pid, reveal: app.revealControls, returnFocus: action.endsCall)
        let took = Date().timeIntervalSince(started)
        let after = CGEvent(source: nil)?.location ?? .zero
        report("\(app.name): the \(title) button presses all \(action.steps.count) steps", pressed, String(format: "in %.2f s", took))
        report("\(app.name): the pointer is back where it was", hypot(after.x - pointer.x, after.y - pointer.y) < 2,
               "was \(Int(pointer.x)),\(Int(pointer.y)), now \(Int(after.x)),\(Int(after.y))")
        await pause(1.5)
        let now = onScreen()
        let new = now.filter { before[$0.key] == nil }.map(\.value).sorted()
        print("SELFTEST NOTE new windows: \(new.isEmpty ? "none" : new.joined(separator: " | "))")
        print("SELFTEST NOTE in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
        await screenshot(folder, "\(app.name) \(title) pressed")
        escape()
        await pause(0.6)
        AXHelpers.closePopovers(in: pid)
        if let cancel = AXHelpers.find(CallControl(label: "Cancel"), in: pid) {
            AXUIElementPerformAction(cancel, kAXPressAction as CFString)
        }
        await pause(0.8)
        let left = onScreen().filter { before[$0.key] == nil }.map(\.value).sorted()
        report("\(app.name): what \(title) opened closes again", left.isEmpty, left.joined(separator: " | "))
        await screenshot(folder, "\(app.name) \(title) closed")
    }

    /// Presses the camera button with the call window behind another app, minimised and
    /// hidden, checking the press reaches the call and everything goes back as it was; then
    /// Add People and Share Screen with the window minimised.
    private static func windowChecks(_ app: MeetingApp, pid: pid_t, tool: MeetingTool, folder: URL?) async {
        guard let running = NSRunningApplication(processIdentifier: pid),
              let window = AXHelpers.windows(pid: pid).first else {
            skip("\(app.name) window checks", "the call has no window")
            return
        }
        let previous = MeetingTool.frontApp(other: pid)
        guard let other = previous
                ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
        let otherName = other.localizedName ?? "the other app"
        func bringForward(_ target: pid_t) {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(target), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        func frontPid() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        func minimized() -> Bool { AXHelpers.isMinimized(window) }
        /// Minimises the call window the way a person would, from the front, then puts the
        /// other app in front.
        func minimizeBehind() async {
            bringForward(pid)
            await pause(0.6)
            if await !MeetingTool.minimize(window, pid: pid, reveal: app.revealControls) {
                let button = AXHelpers.attribute(window, kAXMinimizeButtonAttribute)
                let enabled = button.map { AXHelpers.attribute($0 as! AXUIElement, kAXEnabledAttribute) as? Bool }
                print("SELFTEST NOTE couldn't minimise: in front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-"), "
                      + "main \(String(describing: AXHelpers.attribute(window, kAXMainAttribute))), "
                      + "focused \(String(describing: AXHelpers.attribute(window, kAXFocusedAttribute))), button enabled \(String(describing: enabled))")
            }
            await pause(0.6)
            bringForward(other.processIdentifier)
        }
        func putBack() async {
            if running.isHidden { running.unhide() }
            if minimized() { AXHelpers.setMinimized(window, false) }
            await pause(0.8)
        }

        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.5)

        let situations = ["behind \(otherName)", "minimised", "hidden"]
        for situation in situations where app.canSwitchCamera {
            await putBack()
            bringForward(other.processIdentifier)
            await pause(0.6)
            if situation == "minimised" { await minimizeBehind() }
            if situation == "hidden" { running.hide() }
            await pause(1.2)
            func asSetUp() -> Bool {
                switch situation {
                case "minimised": return minimized()
                case "hidden": return running.isHidden
                default: return frontPid() != pid && !minimized() && !running.isHidden
                }
            }
            report("\(app.name) is \(situation) for the test", asSetUp())
            for press in 1...2 where app.canMute {
                guard let before = MeetingTool.menuState(of: app, pid: pid).muted else { break }
                let started = Date()
                tool.toggleMute()
                var reached: Double?
                while Date().timeIntervalSince(started) < 4 && reached == nil {
                    await pause(0.05)
                    if let now = MeetingTool.menuState(of: app, pid: pid).muted, now != before {
                        reached = Date().timeIntervalSince(started)
                    }
                }
                report("\(app.name) \(situation): mute press \(press) \(before ? "unmutes" : "mutes")", reached != nil,
                       reached.map { String(format: "after %.2f s", $0) } ?? "not within 4 s")
                await pause(1.2)
                report("\(app.name) \(situation): after mute press \(press), it's \(situation) with \(otherName) in front",
                       asSetUp() && frontPid() == other.processIdentifier,
                       "in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing")")
                if reached == nil { break }
            }
            for press in 1...2 {
                guard let before = CameraUse.isAnyCameraRunning else { break }
                let started = Date()
                tool.toggleCamera()
                var reached: Double?
                while Date().timeIntervalSince(started) < 5 && reached == nil {
                    await pause(0.05)
                    if CameraUse.isAnyCameraRunning != before { reached = Date().timeIntervalSince(started) }
                }
                report("\(app.name) \(situation): camera press \(press) turns the camera \(before ? "off" : "on")", reached != nil,
                       reached.map { String(format: "after %.2f s", $0) } ?? "not within 5 s")
                await pause(1.5)
                report("\(app.name) \(situation): after camera press \(press), \(otherName) is in front again",
                       frontPid() == other.processIdentifier,
                       "in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing")")
                report("\(app.name) \(situation): after camera press \(press), it's \(situation) again", asSetUp())
                await screenshot(folder, "\(app.name) \(situation) camera \(press)")
                if reached == nil { break }
            }
        }

        for title in ["Add People", "Share Screen"] {
            guard let action = app.actions.first(where: { $0.title == title }) else { continue }
            await putBack()
            await minimizeBehind()
            await pause(1.2)
            report("\(app.name) is minimised for \(title)", minimized())
            let pressed = await MeetingTool.press(action.steps, in: pid, reveal: app.revealControls, returnFocus: false)
            await pause(1.2)
            await screenshot(folder, "\(app.name) minimised \(title)")
            // Share Screen ends in macOS's own picker, which comes to the front over the call.
            report("\(app.name) minimised: the \(title) button opens it", pressed && !minimized(),
                   "in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing")")
            AXHelpers.closePopovers(in: pid)
            if let cancel = AXHelpers.find(CallControl(label: "Cancel"), in: pid) {
                AXUIElementPerformAction(cancel, kAXPressAction as CFString)
            }
            escape()
            await pause(0.8)
        }

        await putBack()
        tool.stop()
        if let previous { bringForward(previous.processIdentifier) }
        await pause(0.5)
    }

    /// Opens this copy's notch on the Meeting tab and photographs it just after pressing mute
    /// and camera, before the app has caught up, to see the panel itself change at once.
    private static func screenCheck(_ app: MeetingApp, tool: MeetingTool, folder: URL?) async {
        guard let folder else { return }
        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        let notch = AppModel.shared.notch
        notch.expand(tab: .meeting, pin: true)
        // Held open whatever the pointer does, so only the presses can close it, unless the test
        // is to see whether a press closes it.
        let held = ProcessInfo.processInfo.environment["NOTCHSHELF_MEETING_UNHELD"] == nil
        if held { notch.lockInteraction() }
        defer { if held { notch.unlockInteraction() } }
        await pause(1.2)
        let frame = NSScreen.main?.frame ?? .zero
        func shoot(_ name: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-R\(Int(frame.midX) - 470),0,940,250", folder.appendingPathComponent(name + ".png").path]
            try? process.run()
            process.waitUntilExit()
        }
        shoot("notch 0 before")
        for (index, camera) in [false, false, true, true].enumerated() {
            let wasOpen = notch.vm.isExpanded
            if camera { tool.toggleCamera() } else { tool.toggleMute() }
            await pause(0.15)
            shoot("notch \(index + 1) \(camera ? "camera" : "mute") just after")
            var closedAt: Double?
            for step in 1...20 where closedAt == nil {
                await pause(0.05)
                if !notch.vm.isExpanded { closedAt = 0.15 + Double(step) * 0.05 }
            }
            report("\(app.name): the open notch stays open through \(camera ? "camera" : "mute") press \(index + 1)",
                   !wasOpen || closedAt == nil,
                   wasOpen ? closedAt.map { String(format: "closed %.2f s after the press", $0) } ?? "open 1.15 s later" : "was already closed")
            await pause(1.4)
        }
        notch.collapse()
        tool.stop()
    }

    /// Checks every extra action's controls are there; turns captions on and off from the
    /// notch; opens screen sharing and adding people, closing each again.
    private static func actionChecks(_ app: MeetingApp, pid: pid_t, tool: MeetingTool, folder: URL?) async {
        guard !app.actions.isEmpty else { return }
        let previous = NSWorkspace.shared.frontmostApplication
        // Opens the way to each button with the pointer over the call, as a press does, and
        // looks for the last control before the pointer leaves (FaceTime's menus close then).
        for action in app.actions {
            let shown = await MeetingTool.bringForward(pid)
            let notch = AppModel.shared.notch
            notch.lockInteraction()
            let was = app.revealControls.flatMap { MeetingTool.pointerOver($0, in: pid) }
            await pause(0.4)
            var opened = true
            for step in action.steps.dropLast() {
                var element: AXUIElement?
                for _ in 0..<30 where element == nil {
                    element = AXHelpers.find(step, in: pid)
                    if element == nil { await pause(0.05) }
                }
                guard let element, AXHelpers.perform(step, on: element) else { opened = false; break }
                await pause(0.4)
            }
            let last = AXHelpers.find(action.steps.last!, in: pid)
            var place = ""
            if let last {
                var parent: AXUIElement? = last
                var roles: [String] = []
                while let current = parent, roles.count < 12 {
                    roles.append(AXHelpers.attribute(current, kAXRoleAttribute) as? String ?? "?")
                    parent = AXHelpers.attribute(current, kAXParentAttribute).map { $0 as! AXUIElement }
                }
                place = roles.reversed().joined(separator: " > ")
            }
            report("\(app.name): \(action.title) is there to press", opened && last != nil, place)
            AXHelpers.closePopovers(in: pid)
            await pause(0.4)
            let left = AXHelpers.find(action.steps.last!, in: pid) != nil && action.steps.count > 1
            report("\(app.name): what opened for \(action.title) closes again", !left)
            if let was { MeetingTool.movePointer(to: was) }
            notch.unlockInteraction()
            if let shown { await MeetingTool.putBack(shown, pid: pid, reveal: app.revealControls) }
            await pause(0.3)
        }

        tool.debugShow(nil)
        if !tool.isRunning { tool.start() }
        tool.refresh()
        await pause(0.5)
        if let captions = app.actions.first(where: { $0.onWhen != nil }), let onWhen = captions.onWhen {
            func onInApp() -> Bool { AXHelpers.find(onWhen, in: pid) != nil }
            var presses = 0
            while presses < 2 || onInApp() {
                presses += 1
                guard presses <= 3 else { break }
                let wasOn = onInApp()
                report("\(app.name): the notch knows whether \(captions.title.lowercased()) are on",
                       tool.activeActions.contains(captions.id) == wasOn)
                tool.perform(captions)
                report("\(app.name): \(captions.title) press \(presses) lights the button at once",
                       tool.activeActions.contains(captions.id) != wasOn)
                let started = Date()
                var reached: Double?
                while Date().timeIntervalSince(started) < 5 && reached == nil {
                    await pause(0.05)
                    if onInApp() != wasOn { reached = Date().timeIntervalSince(started) }
                }
                report("\(app.name): \(captions.title) turn \(wasOn ? "off" : "on") from the notch", reached != nil,
                       reached.map { String(format: "after %.2f s", $0) } ?? "not within 5 s")
                await pause(1.5)
                await screenshot(folder, "\(app.name) captions \(presses) \(wasOn ? "off" : "on")")
                report("\(app.name): after \(captions.title) press \(presses), the notch matches the app",
                       tool.activeActions.contains(captions.id) == onInApp())
            }
        }

        for title in ["Share Screen", "Add People"] {
            guard let action = app.actions.first(where: { $0.title == title }) else { continue }
            let pressed = await MeetingTool.press(action.steps, in: pid, reveal: app.revealControls, returnFocus: false)
            await pause(1.2)
            await screenshot(folder, "\(app.name) action \(title)")
            report("\(app.name): the \(title) button opens it in the call window", pressed)
            AXHelpers.closePopovers(in: pid)
            if let cancel = AXHelpers.find(CallControl(label: "Cancel"), in: pid) {
                AXUIElementPerformAction(cancel, kAXPressAction as CFString)
            }
            escape()
            await pause(0.8)
        }
        tool.stop()
        await pause(0.3)
        previous?.activate()
    }

    private static func escape() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] { CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) }
    }

    /// Writes everything the app shows to Accessibility: its windows and menu bar items, and
    /// the system's menu bar items, to find controls the app has no menu item for.
    private static func dumpAccessibility(app: MeetingApp, pid: pid_t, to folder: URL) {
        var text = ""
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 1)
        // Some apps hide their call controls until asked to show them.
        var previous: NSRunningApplication?
        if ProcessInfo.processInfo.environment["NOTCHSHELF_MEETING_REVEAL"] != nil {
            previous = NSWorkspace.shared.frontmostApplication
            NSRunningApplication(processIdentifier: pid)?.activate()
            Thread.sleep(forTimeInterval: 0.6)
            for window in AXHelpers.windows(pid: pid) where ProcessInfo.processInfo.environment["NOTCHSHELF_MEETING_REVEAL"] != "activate" {
                if let shower = findElement(window, where: { (AXHelpers.attribute($0, kAXHelpAttribute) as? String ?? "")
                    .localizedCaseInsensitiveContains("show call controls") }) {
                    AXUIElementPerformAction(shower, kAXPressAction as CFString)
                }
            }
            Thread.sleep(forTimeInterval: 0.8)
        }
        for window in AXHelpers.windows(pid: pid) { text += "WINDOW\n" + accessibilityTree(window) + "\n" }
        text += "WHOLE APP\n" + accessibilityTree(element) + "\n"
        if let extras = AXHelpers.attribute(element, "AXExtrasMenuBar"), CFGetTypeID(extras) == AXUIElementGetTypeID() {
            text += "MENU BAR ITEMS\n" + accessibilityTree(extras as! AXUIElement) + "\n"
        }
        try? text.write(to: folder.appendingPathComponent("\(app.name) accessibility.txt"), atomically: true, encoding: .utf8)
        if let previous, previous.processIdentifier != pid { previous.activate() }
        // Which app owns each menu bar item: a call app may put its controls there.
        var items = ""
        for process in NSWorkspace.shared.runningApplications {
            let other = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(other, 0.3)
            guard let extras = AXHelpers.attribute(other, "AXExtrasMenuBar"), CFGetTypeID(extras) == AXUIElementGetTypeID() else { continue }
            items += "\(process.bundleIdentifier ?? "?") (\(process.processIdentifier))\n" + accessibilityTree(extras as! AXUIElement, limit: 60) + "\n"
        }
        try? items.write(to: folder.appendingPathComponent("menu bar items.txt"), atomically: true, encoding: .utf8)
    }

    /// Brings the app forward, presses the button with this name, writes what appears, then
    /// closes it with Escape and goes back to the app that was in front.
    private static func explore(pid: pid_t, button name: String, folder: URL) async {
        let shownBefore = await MeetingTool.bringForward(pid)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        func shown() -> [AXUIElement] {
            AXHelpers.children(app).filter { (AXHelpers.attribute($0, kAXRoleAttribute) as? String) != "AXMenuBar" }
        }
        // "More>Screen Sharing" presses each in turn; a name matches the start of a
        // control's description or title.
        var text = "IN FRONT: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing"), restored \(shownBefore?.restored ?? false)\n"
        var pressedAll = true
        for step in name.split(separator: ">").map(String.init) {
            var target: AXUIElement?
            for _ in 0..<30 where target == nil {
                await pause(0.1)
                target = shown().lazy.compactMap { root in
                    findElement(root, where: { element in
                        let label = (AXHelpers.attribute(element, kAXDescriptionAttribute) as? String) ?? AXHelpers.title(element) ?? ""
                        return label.hasPrefix(step)
                    })
                }.first
            }
            text += "PRESSED \(step): \(target == nil ? "not found" : "yes")\n"
            guard let target else { pressedAll = false; break }
            AXUIElementPerformAction(target, kAXPressAction as CFString)
            await pause(1)
        }
        // Everything the app shows except its menu bar (the Apple menu lists recent files).
        for child in shown() { text += accessibilityTree(child, limit: 6000) }
        await screenshot(folder, "explore \(name)")
        let source = CGEventSource(stateID: .combinedSessionState)
        for _ in 0..<2 {
            for down in [true, false] {
                CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap)
            }
            await pause(0.4)
        }
        try? text.write(to: folder.appendingPathComponent("explore \(name).txt"), atomically: true, encoding: .utf8)
        if let shownBefore { await MeetingTool.putBack(shownBefore, pid: pid, reveal: CallControl(id: "ParticipantGridView")) }
    }

    static func findElement(_ root: AXUIElement, depth: Int = 0, where match: (AXUIElement) -> Bool) -> AXUIElement? {
        if match(root) { return root }
        guard depth < 40 else { return nil }
        for child in AXHelpers.children(root) {
            if let found = findElement(child, depth: depth + 1, where: match) { return found }
        }
        return nil
    }

    static func accessibilityTree(_ root: AXUIElement, limit: Int = 4000) -> String {
        var lines: [String] = []
        func walk(_ element: AXUIElement, depth: Int) {
            guard lines.count < limit, depth < 40 else { return }
            var parts = [(AXHelpers.attribute(element, kAXRoleAttribute) as? String ?? "?")
                         + ((AXHelpers.attribute(element, kAXSubroleAttribute) as? String).map { "/" + $0 } ?? "")]
            for (key, label) in [(kAXTitleAttribute, "title"), (kAXDescriptionAttribute, "desc"), (kAXHelpAttribute, "help"),
                                 (kAXIdentifierAttribute, "id"), (kAXValueAttribute, "value")] {
                guard let value = AXHelpers.attribute(element, key) else { continue }
                let string = (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
                if !string.isEmpty { parts.append("\(label)=\"\(string.prefix(60))\"") }
            }
            var names: CFArray?
            if AXUIElementCopyActionNames(element, &names) == .success, let actions = names as? [String], !actions.isEmpty {
                parts.append("actions=" + actions.map { $0.replacingOccurrences(of: "AX", with: "") }.joined(separator: ","))
            }
            if (AXHelpers.attribute(element, kAXEnabledAttribute) as? Bool) == false { parts.append("(disabled)") }
            lines.append(String(repeating: "  ", count: depth) + parts.joined(separator: " "))
            for child in AXHelpers.children(element) { walk(child, depth: depth + 1) }
        }
        walk(root, depth: 0)
        return lines.joined(separator: "\n")
    }

    /// What the app's mute and camera controls say: the menu state, and the buttons in its
    /// windows whose labels mention the microphone or camera.
    static func controls(of app: MeetingApp, pid: pid_t) -> [String] {
        let state = MeetingTool.menuState(of: app, pid: pid)
        var lines = controlLabels(pid: pid)
        if let muted = state.muted { lines.append("menu: \(muted ? "muted" : "not muted")") }
        if let on = state.cameraOn { lines.append("menu: camera \(on ? "on" : "off")") }
        return lines
    }

    static func controlLabels(pid: pid_t) -> [String] {
        let app = AXUIElementCreateApplication(pid)
        // Electron apps (Slack, Discord) only show their contents to Accessibility when asked.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetMessagingTimeout(app, 1)
        let roles: Set<String> = [kAXButtonRole, kAXCheckBoxRole, kAXMenuButtonRole, kAXRadioButtonRole,
                                  kAXPopUpButtonRole, "AXSwitch", "AXToggle"]
        let words = ["mute", "microphone", "mic", "camera", "video"]
        var found = Set<String>()
        var seen = 0
        func walk(_ element: AXUIElement, depth: Int) {
            seen += 1
            guard seen < 15_000, depth < 50 else { return }
            if let role = AXHelpers.attribute(element, kAXRoleAttribute) as? String, roles.contains(role) {
                let text = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute]
                    .compactMap { AXHelpers.attribute(element, $0) as? String }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if words.contains(where: { text.lowercased().contains($0) }) {
                    var line = text
                    if let value = AXHelpers.attribute(element, kAXValueAttribute) { line += " = \(value)" }
                    found.insert(line)
                }
            }
            for child in AXHelpers.children(element) { walk(child, depth: depth + 1) }
        }
        for window in AXHelpers.windows(pid: pid) { walk(window, depth: 0) }
        return found.sorted()
    }

    /// The app's menus, with each item's shortcut, to see what an app offers.
    static func menuText(pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let bar = AXHelpers.attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID()
        else { return "no menu bar" }
        var lines: [String] = []
        func walk(_ element: AXUIElement, depth: Int) {
            guard depth <= 5 else { return }
            if let title = AXHelpers.title(element), !title.isEmpty {
                var line = String(repeating: "  ", count: max(0, depth - 1) / 2) + title
                if let key = AXHelpers.attribute(element, kAXMenuItemCmdCharAttribute) as? String, !key.isEmpty {
                    let mods = (AXHelpers.attribute(element, kAXMenuItemCmdModifiersAttribute) as? Int) ?? 0
                    line += "  [" + (mods & 4 != 0 ? "⌃" : "") + (mods & 2 != 0 ? "⌥" : "") + (mods & 1 != 0 ? "⇧" : "")
                        + (mods & 8 == 0 ? "⌘" : "") + key + "]"
                }
                if (AXHelpers.attribute(element, kAXEnabledAttribute) as? Bool) == false { line += "  (dimmed)" }
                lines.append(line)
            }
            for child in AXHelpers.children(element) { walk(child, depth: depth + 1) }
        }
        // The Apple menu lists recent files and is the same in every app: leave it out.
        for item in AXHelpers.children(bar as! AXUIElement).dropFirst() { walk(item, depth: 1) }
        return lines.joined(separator: "\n")
    }

    private static func screenshot(_ folder: URL?, _ name: String) async {
        guard let folder else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", folder.appendingPathComponent(name + ".png").path]
        try? process.run()
        process.waitUntilExit()
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
}
