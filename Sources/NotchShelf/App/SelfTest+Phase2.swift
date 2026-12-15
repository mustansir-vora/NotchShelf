import AppKit
import AVFoundation
import Carbon.HIToolbox
import ScreenCaptureKit
import Speech

/// A plain window in a second NotchShelf process, so tests can snap, drag and type into a
/// window that belongs to "another app". Started with NOTCHSHELF_TESTWINDOW=1.
@MainActor
enum TestWindowHost {
    static var window: NSWindow?
    static var keyMonitor: Any?

    static func show() {
        let window = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 520, height: 360),
                              styleMask: [.titled, .resizable, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "NotchShelf test window"
        let field = NSTextField(frame: NSRect(x: 20, y: 300, width: 480, height: 24))
        field.placeholderString = "Typed text lands here"
        field.setAccessibilityIdentifier("notchshelf.test.field")
        window.contentView?.addSubview(field)
        window.center()
        window.isReleasedWhenClosed = false
        // Shows the last key pressed in the title, so tests can see shortcuts arrive.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags
            let mods = (flags.contains(.command) ? "⌘" : "") + (flags.contains(.shift) ? "⇧" : "")
            window.title = "keys: \(mods)\(event.charactersIgnoringModifiers?.uppercased() ?? "")"
            return event
        }
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}

/// Self-tests for Phase 2: screen capture, window snapping and dictation.
extension SelfTest {
    static func phase2Tests() async {
        captureLogicTests()
        await screenshotTests()
        await recordingTests()
        await screenshotWatcherTests()
        snapGeometryTests()
        await snapWindowTests()
        await dictationLogicTests()
        await transcriptionTests()
        await lyricsAndMeetingTests()
        await notchOpeningTests()
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// Screen tests need a lit, unlocked display: while it sleeps or is locked, captures are black.
    static var screenIsAvailable: Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return false }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? Bool) != true
    }

    // MARK: Capture

    private static func captureLogicTests() {
        let rect = CGRect(x: 100, y: 200, width: 300, height: 150)
        report("screen coordinates round-trip", ScreenGeometry.cocoa(fromCG: ScreenGeometry.cg(fromCocoa: rect)) == rect)
        let main = ScreenGeometry.mainHeight
        report("top of the screen maps to y = 0 for the window server",
               ScreenGeometry.cg(fromCocoa: CGRect(x: 0, y: main - 10, width: 10, height: 10)).minY == 0)
        let start = Date(timeIntervalSince1970: 0)
        let ok = ScreenCaptureTool.elapsed(since: start, now: start) == "0:00"
            && ScreenCaptureTool.elapsed(since: start, now: start.addingTimeInterval(65)) == "1:05"
            && ScreenCaptureTool.elapsed(since: start, now: start.addingTimeInterval(3_725)) == "1:02:05"
        report("recording timer reads 0:00, 1:05, 1:02:05", ok)
        let stamp = ScreenCaptureTool.stamp(Date(timeIntervalSince1970: 1_765_454_400))
        report("capture file names use a sortable date",
               stamp.range(of: #"^\d{4}-\d{2}-\d{2} at \d{2}\.\d{2}\.\d{2}$"#, options: .regularExpression) != nil, stamp)
        let activity = LiveActivity(toolID: "capture", priority: ActivityPriority.recording, leading: .dot(.red, pulse: true),
                                    trailing: .text("0:01", .white), sideWidth: 50, handlesClick: true)
        report("recording outranks every other live activity",
               activity.priority > ActivityPriority.dictation && ActivityPriority.dictation > ActivityPriority.call)
    }

    /// A window of our own filled with one colour, for checking what captures contain.
    private static func swatch(_ color: NSColor, frame: CGRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.backgroundColor = color
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        return window
    }

    private static func screenshotTests() async {
        guard screenIsAvailable else {
            skip("screenshots", "the display is asleep or locked")
            return
        }
        guard ScreenGrabber.hasPermission else {
            skip("screenshots", "no Screen Recording permission in this process")
            return
        }
        guard let screen = NSScreen.main else { return }
        let scale = screen.backingScaleFactor
        let area = CGRect(x: screen.frame.midX - 100, y: screen.frame.midY - 50, width: 200, height: 100)
        // Our own windows are left out of area captures, so a red swatch over the area mustn't show.
        let red = swatch(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), frame: area)
        await pause(0.4)
        do {
            let image = try await ScreenGrabber.image(of: .area(area), windowShadow: false)
            report("area screenshot has the area's size in pixels",
                   image.width == Int(200 * scale) && image.height == Int(100 * scale), "\(image.width)×\(image.height)")
            let rgb = centerColor(image)
            report("NotchShelf's own windows are left out of screenshots", !(rgb.r > 0.9 && rgb.g < 0.1 && rgb.b < 0.1),
                   String(format: "centre %.2f %.2f %.2f", rgb.r, rgb.g, rgb.b))
        } catch {
            report("area screenshot", false, error.localizedDescription)
        }
        do {
            let target = CaptureTarget.display(ScreenGeometry.displayID(of: screen), screen.frame)
            let image = try await ScreenGrabber.image(of: target, windowShadow: false)
            report("full-screen screenshot covers the screen",
                   image.width == Int(screen.frame.width * scale), "\(image.width)×\(image.height)")
        } catch {
            report("full-screen screenshot", false, error.localizedDescription)
        }
        // A window screenshot of our own swatch: exact size, then bigger with a shadow.
        do {
            await pause(0.2)
            let id = CGWindowID(red.windowNumber)
            let plain = try await ScreenGrabber.image(of: .window(id, area), windowShadow: false)
            report("window screenshot is the window's size", plain.width == Int(200 * scale), "\(plain.width)×\(plain.height)")
            // Colours must match what macOS's own screenshot tool records for the same window.
            let rgb = centerColor(plain)
            let reference = FileManager.default.temporaryDirectory.appendingPathComponent("notchshelf-ref-\(id).png")
            let system = Process()
            system.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            system.arguments = ["-x", "-o", "-l\(id)", reference.path]
            try? system.run()
            system.waitUntilExit()
            if let source = CGImageSourceCreateWithURL(reference as CFURL, nil),
               let systemImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                let ref = centerColor(systemImage)
                let close = abs(rgb.r - ref.r) < 0.03 && abs(rgb.g - ref.g) < 0.03 && abs(rgb.b - ref.b) < 0.03
                report("window screenshot colours match macOS's own screenshots", close,
                       String(format: "ours %.2f %.2f %.2f, macOS %.2f %.2f %.2f", rgb.r, rgb.g, rgb.b, ref.r, ref.g, ref.b))
            } else {
                report("window screenshot shows the window", rgb.r > 0.85 && rgb.g < 0.35, String(format: "%.2f %.2f %.2f", rgb.r, rgb.g, rgb.b))
            }
            try? FileManager.default.removeItem(at: reference)
            let shadowed = try await ScreenGrabber.image(of: .window(id, area), windowShadow: true)
            report("window shadow adds a transparent margin", shadowed.width > plain.width && shadowed.alphaInfo != .none,
                   "\(shadowed.width)×\(shadowed.height)")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("notchshelf-shot-\(UUID().uuidString.prefix(6)).png")
            try ScreenGrabber.writePNG(shadowed, to: url)
            report("screenshot saves as PNG", NSImage(contentsOf: url) != nil)
            try? FileManager.default.removeItem(at: url)
        } catch {
            report("window screenshot", false, error.localizedDescription)
        }
        red.orderOut(nil)
    }

    private static func centerColor(_ image: CGImage) -> (r: Double, g: Double, b: Double) {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let color = rep.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.sRGB) else { return (0, 0, 0) }
        return (color.redComponent, color.greenComponent, color.blueComponent)
    }

    private static func recordingTests() async {
        guard screenIsAvailable else {
            skip("screen recording", "the display is asleep or locked")
            return
        }
        guard ScreenGrabber.hasPermission, let screen = NSScreen.main else {
            skip("screen recording", "no Screen Recording permission in this process")
            return
        }
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("notchshelf-rec-\(UUID().uuidString.prefix(6)).mov")
        var options = ScreenRecorder.Options()
        options.systemAudio = true
        let recorder = ScreenRecorder(url: url, options: options)
        let area = CGRect(x: screen.frame.minX + 40, y: screen.frame.minY + 120, width: 640, height: 360)
        do {
            try await recorder.start(.area(area))
            // Play a sound from another process so the Mac's audio has something in it.
            let player = Process()
            player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            player.arguments = ["/System/Library/Sounds/Tink.aiff"]
            player.standardOutput = FileHandle.nullDevice
            try? player.run()
            await pause(2.2)
            let saved = await recorder.stop()
            report("recording writes a movie", saved != nil && FileManager.default.fileExists(atPath: url.path),
                   "\(recorder.framesWritten) frames")
            if saved != nil {
                let asset = AVURLAsset(url: url)
                let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
                report("recording lasts as long as it ran", duration > 1.8 && duration < 3.5, String(format: "%.2f s", duration))
                let video = try? await asset.loadTracks(withMediaType: .video).first
                let size = try? await video?.load(.naturalSize)
                let scale = screen.backingScaleFactor
                report("recording has the area's size", size.map { Int($0.width) == Int(640 * scale) } ?? false,
                       size.map { "\(Int($0.width))×\(Int($0.height))" } ?? "no video")
                let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                report("recording includes the Mac's sound when asked", !audio.isEmpty, "\(audio.count) audio track(s)")
            }
        } catch {
            report("screen recording", false, error.localizedDescription)
        }
        try? FileManager.default.removeItem(at: url)

        // The tool end to end: full-screen recording, the red timer beside the notch, and a
        // click on the notch stops it. The movie then goes on the shelf.
        let tool = ToolCenter.shared.capture
        let settings = AppSettings.shared
        let watched = settings.captureWatchScreenshots
        settings.captureWatchScreenshots = false
        let wasEnabled = ToolCenter.shared.isEnabled(tool)
        if !wasEnabled { ToolCenter.shared.setEnabled(tool, true) }
        await pause(0.3)
        tool.startRecording(.screen)
        for _ in 0..<20 where tool.liveActivity == nil { await pause(0.2) }
        await pause(1.2)
        let activity = tool.liveActivity
        report("recording shows a red timer that takes clicks",
               activity?.priority == ActivityPriority.recording && activity?.handlesClick == true,
               activity.map { "\($0.trailing)" } ?? "no activity")
        if let activity { ToolCenter.shared.activityClicked(activity) }
        for _ in 0..<30 where tool.lastCapture == nil && tool.lastError == nil { await pause(0.2) }
        let movie = tool.lastCapture
        report("clicking the notch stops the recording and shelves it",
               !tool.isRecording && movie?.pathExtension == "mov"
               && AppModel.shared.shelf.items.contains { $0.url.standardizedFileURL == movie?.standardizedFileURL },
               movie?.lastPathComponent ?? tool.lastError ?? "nothing")
        if let movie {
            AppModel.shared.shelf.remove(urls: [movie])
            try? FileManager.default.removeItem(at: movie)
        }
        if !wasEnabled { ToolCenter.shared.setEnabled(tool, false) }
        settings.captureWatchScreenshots = watched
        HUDCenter.shared.dismiss()
    }

    private static func screenshotWatcherTests() async {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("NotchShelfShots-\(UUID().uuidString.prefix(6))")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        var found: [URL] = []
        let watcher = ScreenshotWatcher(folder: dir) { found += $0 }
        report("screenshot watcher watches the folder", watcher.isWatching)
        let shot = dir.appendingPathComponent("Screenshot 2026-12-11 at 10.00.00.png")
        let other = dir.appendingPathComponent("Notes.png")
        try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: other)
        try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: shot)
        let flag = Data([0x62, 0x70, 0x6C, 0x69, 0x73, 0x74])  // any value marks it
        _ = flag.withUnsafeBytes { setxattr(shot.path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, flag.count, 0, 0) }
        try? Data([0x89, 0x50, 0x4E, 0x47, 0x0D]).write(to: shot)  // another write, as macOS does when it renames
        await pause(0.6)
        watcher.scan()
        report("macOS screenshots are picked up, other files aren't",
               found.map(\.lastPathComponent) == [shot.lastPathComponent], found.map(\.lastPathComponent).joined(separator: ", "))
        watcher.scan()
        report("each screenshot is added once", found.count == 1)
        report("screenshot folder is readable from macOS's settings", ScreenshotWatcher.screenshotFolder.path.isEmpty == false,
               ScreenshotWatcher.screenshotFolder.lastPathComponent)
    }

    // MARK: Snapping

    private static func snapGeometryTests() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let current = CGRect(x: 100, y: 100, width: 600, height: 400)
        func frame(_ zone: SnapZone, gap: CGFloat = 0, in visible: CGRect = screen) -> CGRect {
            zone.frame(in: visible, current: current, gap: gap)
        }
        report("left half", frame(.leftHalf) == CGRect(x: 0, y: 0, width: 720, height: 900))
        report("top right quarter", frame(.topRight) == CGRect(x: 720, y: 450, width: 720, height: 450))
        report("bottom left quarter", frame(.bottomLeft) == CGRect(x: 0, y: 0, width: 720, height: 450))
        report("center third", frame(.centerThird) == CGRect(x: 480, y: 0, width: 480, height: 900))
        report("last two thirds", frame(.lastTwoThirds) == CGRect(x: 480, y: 0, width: 960, height: 900))
        report("fill the screen", frame(.maximize) == screen)
        report("center keeps the size", frame(.center) == CGRect(x: 420, y: 250, width: 600, height: 400))
        let left = frame(.leftHalf, gap: 10), right = frame(.rightHalf, gap: 10)
        report("gaps sit between windows and at the edges",
               left == CGRect(x: 10, y: 10, width: 705, height: 880) && right.minX - left.maxX == 10 && right.maxX == 1430,
               "\(left) \(right)")
        let portrait = CGRect(x: 0, y: 0, width: 900, height: 1440)
        report("thirds become rows on a portrait screen",
               frame(.firstThird, in: portrait) == CGRect(x: 0, y: 960, width: 900, height: 480))
        let offset = CGRect(x: 1440, y: -200, width: 1920, height: 1055)
        report("zones follow a second screen's position", frame(.rightHalf, in: offset) == CGRect(x: 2400, y: -200, width: 960, height: 1055))

        func drag(_ x: CGFloat, _ y: CGFloat) -> SnapZone? { SnapZone.forDrag(at: CGPoint(x: x, y: y), screen: screen) }
        let zones: [(CGFloat, CGFloat, SnapZone?)] = [
            (0, 450, .leftHalf), (1439, 450, .rightHalf), (720, 899, .maximize), (0, 890, .topLeft),
            (20, 899, .topLeft), (1439, 10, .bottomRight), (100, 0, .firstThird), (720, 0, .centerThird),
            (1300, 0, .lastThird), (720, 450, nil), (30, 450, nil),
        ]
        let wrong = zones.filter { drag($0.0, $0.1) != $0.2 }.map { "(\(Int($0.0)),\(Int($0.1)))→\(drag($0.0, $0.1)?.rawValue ?? "none")" }
        report("drag zones at edges and corners", wrong.isEmpty, wrong.joined(separator: " "))
        let defaults = SnapZone.allCases.compactMap(\.defaultShortcut)
        report("every zone has its own default shortcut",
               defaults.count == SnapZone.allCases.count
               && Set(defaults.map { "\($0.keyCode)-\($0.modifiers)" }).count == defaults.count)
    }

    /// Opens a window in a second NotchShelf process and returns the process and its window.
    private static func openTestWindow() async -> (Process, AXUIElement)? {
        guard let path = Bundle.main.executablePath else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.environment = ["NOTCHSHELF_TESTWINDOW": "1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let app = AXUIElementCreateApplication(process.processIdentifier)
        for _ in 0..<40 {
            await pause(0.15)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
               let windows = value as? [AXUIElement], let window = windows.first {
                return (process, window)
            }
        }
        process.terminate()
        return nil
    }

    private static func near(_ a: CGRect?, _ b: CGRect, tolerance: CGFloat = 2) -> Bool {
        guard let a else { return false }
        return abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    private static func snapWindowTests() async {
        guard screenIsAvailable else {
            skip("snapping real windows", "the display is asleep or locked")
            return
        }
        guard WindowMover.isTrusted else {
            skip("snapping real windows", "this copy has no Accessibility permission (run the installed app with open)")
            return
        }
        guard let (process, window) = await openTestWindow(), let screen = NSScreen.main else {
            report("open a test window in another process", false)
            return
        }
        defer { process.terminate() }
        let tool = ToolCenter.shared.snap
        let visible = screen.visibleFrame
        let original = WindowMover.frame(of: window)
        report("read another app's window frame", original != nil, original.map { "\($0)" } ?? "")
        for zone in [SnapZone.leftHalf, .topRight, .lastThird, .maximize] {
            let result = tool.snap(window, to: zone, on: screen)
            let expected = zone.frame(in: visible, current: original ?? .zero, gap: CGFloat(AppSettings.shared.snapGap))
            report("snap a window: \(zone.title.lowercased())", near(result, expected),
                   "got \(result.map { "\($0)" } ?? "nil"), want \(expected)")
        }
        let restored = tool.restore(window)
        report("restore puts the window back", near(restored, original ?? .zero), restored.map { "\($0)" } ?? "nil")

        guard realInputAllowed else {
            skip("dragging windows to snap them, and dictation typing", realInputReason)
            return
        }

        // Drag the window by its title bar to the bottom edge, which macOS's own tiling
        // doesn't use, and check it lands in the first third.
        let settings = AppSettings.shared
        let dragSetting = settings.snapByDragging
        settings.snapByDragging = true
        let wasRunning = tool.isRunning
        if !wasRunning { tool.start() } else { tool.settingsChanged() }
        guard let start = WindowMover.frame(of: window) else { return }
        let grab = CGPoint(x: start.midX, y: start.maxY - 12)
        let target = CGPoint(x: screen.frame.minX + screen.frame.width / 6, y: screen.frame.minY + 1)
        postMouse(.leftMouseDown, at: grab)
        await pause(0.15)
        for step in 1...24 {
            let t = CGFloat(step) / 24
            postMouse(.leftMouseDragged, at: CGPoint(x: grab.x + (target.x - grab.x) * t, y: grab.y + (target.y - grab.y) * t))
            await pause(0.025)
        }
        await pause(0.2)
        let previewShown = tool.isPreviewShowing
        postMouse(.leftMouseUp, at: target)
        await pause(0.6)
        let expected = SnapZone.firstThird.frame(in: visible, current: start, gap: CGFloat(settings.snapGap))
        report("dragging a window shows where it will go", previewShown)
        let landed = WindowMover.frame(of: window)
        report("dropping it at the bottom edge snaps it to the first third", near(landed, expected, tolerance: 4),
               "got \(landed.map { "\($0)" } ?? "nil"), want \(expected)")

        // Dragging it away again restores its earlier size.
        if let snapped = landed {
            let grab2 = CGPoint(x: snapped.midX, y: snapped.maxY - 12)
            let away = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
            postMouse(.leftMouseDown, at: grab2)
            await pause(0.15)
            for step in 1...16 {
                let t = CGFloat(step) / 16
                postMouse(.leftMouseDragged, at: CGPoint(x: grab2.x + (away.x - grab2.x) * t, y: grab2.y + (away.y - grab2.y) * t))
                await pause(0.025)
            }
            postMouse(.leftMouseUp, at: away)
            await pause(0.4)
            let after = WindowMover.frame(of: window)
            report("dragging a snapped window away restores its size",
                   after.map { abs($0.width - start.width) < 3 && abs($0.height - start.height) < 3 } ?? false,
                   "\(after.map { "\($0.size)" } ?? "nil") vs \(start.size)")
        }
        settings.snapByDragging = dragSetting
        if !wasRunning { tool.stop() }

        await textInsertTests(window: window, process: process)
    }

    private static func postMouse(_ type: CGEventType, at point: CGPoint) {
        let cg = CGPoint(x: point.x, y: ScreenGeometry.mainHeight - point.y)
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: cg, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    /// Dictation's typing: paste into the test window's text field, then the clipboard
    /// comes back.
    private static func textInsertTests(window: AXUIElement, process: Process) async {
        let pasteboard = NSPasteboard.general
        let before = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        pasteboard.setString("clipboard before dictation", forType: .string)
        NSRunningApplication(processIdentifier: process.processIdentifier)?.activate()
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        await pause(0.5)
        let helper = NSRunningApplication(processIdentifier: process.processIdentifier)
        report("a focused text field counts as somewhere to paste", PasteTarget.canPaste(in: helper))
        let pasted = TextInserter.insert("Hello from the notch", restoreDelay: 0.5)
        await pause(0.4)
        let value = textFieldValue(in: window)
        report("dictated text is typed where the cursor is", pasted && value == "Hello from the notch", value ?? "no field")
        await pause(0.5)
        report("the clipboard is put back afterwards", pasteboard.string(forType: .string) == "clipboard before dictation",
               pasteboard.string(forType: .string) ?? "empty")
        report("the dictated text is marked so clipboard history skips it",
               pasteboard.pasteboardItems?.first?.types.contains(TextInserter.transientTypes[0]) == true)
        pasteboard.clearContents()
        if let before { pasteboard.setString(before, forType: .string) }

        // Meeting controls press an app's shortcut, then hand the focus back.
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier == process.processIdentifier { NSRunningApplication.current.activate() }
        await pause(0.3)
        let previous = NSWorkspace.shared.frontmostApplication
        let sent = await MeetingTool.send(KeyCombo(key: kVK_ANSI_A, flags: [.maskCommand, .maskShift], display: "⌘⇧A"),
                                          to: process.processIdentifier)
        await pause(0.4)
        let title = AXHelpers.title(window) ?? ""
        report("meeting buttons press the app's shortcut", sent && title == "keys: ⌘⇧A", title)
        report("and focus goes back to the app that was in front",
               NSWorkspace.shared.frontmostApplication?.processIdentifier == previous?.processIdentifier,
               NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")
    }

    private static func textFieldValue(in element: AXUIElement, depth: Int = 0) -> String? {
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        if (role as? String) == kAXTextFieldRole {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
            return value as? String
        }
        guard depth < 6 else { return nil }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
        for child in (children as? [AXUIElement]) ?? [] {
            if let found = textFieldValue(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    // MARK: Dictation

    private final class CountingEngine: SpeechEngine {
        var onText: ((String) -> Void)?
        var frames: [AVAudioFrameCount] = []
        func append(_ buffer: AVAudioPCMBuffer) { frames.append(buffer.frameLength) }
        func finish() async -> String { "" }
        func cancel() {}
    }

    private static func dictationLogicTests() async {
        report("short transcripts show whole", DictationTool.tail(of: "Hello there") == "Hello there")
        let long = String(repeating: "word ", count: 30) + "end"
        let tail = DictationTool.tail(of: long, limit: 20)
        report("long transcripts show their newest words", tail.hasPrefix("…") && tail.hasSuffix("end") && tail.count <= 20, tail)

        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        func buffer(_ frames: AVAudioFrameCount) -> AVAudioPCMBuffer {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            buffer.frameLength = frames
            return buffer
        }
        let router = AudioRouter()
        router.route(buffer(100))
        router.route(buffer(200))
        report("audio waits while the speech engine starts", router.pendingCount == 2)
        let engine = CountingEngine()
        router.attach(engine)
        router.route(buffer(300))
        report("waiting audio goes first, in order", engine.frames == [100, 200, 300], "\(engine.frames)")

        let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
        let converter = BufferConverter(format: target)
        let converted = (0..<5).compactMap { _ in converter.convert(buffer(4800)) }
        let total = converted.reduce(0) { $0 + Int($1.frameLength) }
        report("microphone audio converts to the recogniser's format",
               converted.allSatisfy { $0.format == target } && abs(total - 8000) <= 400, "\(total) of 8000 frames")

        // Hold and tap, without a microphone: the shortcut logic alone.
        let tool = ToolCenter.shared.dictation
        report("dictation's default shortcut is ⌥⇧Space", DictationTool.defaultShortcut.display == "⌥⇧Space")
        report("dictation is idle until asked", tool.phase == .idle)
    }

    private static func transcriptionTests() async {
        let dir = FileManager.default.temporaryDirectory
        let audio = dir.appendingPathComponent("notchshelf-speech-\(UUID().uuidString.prefix(6)).aiff")
        defer { try? FileManager.default.removeItem(at: audio) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", audio.path, "The quick brown fox jumps over the lazy dog. Then it runs home. Is that right?"]
        do {
            try say.run()
            say.waitUntilExit()
        } catch {}
        guard FileManager.default.fileExists(atPath: audio.path) else {
            skip("transcription", "couldn't make a speech sample with say")
            return
        }
        let expected = ["the", "quick", "brown", "fox", "jumps", "over", "the", "lazy", "dog"]
        func score(_ text: String) -> Int {
            let words = Set(text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty })
            return expected.filter(words.contains).count
        }
        if #available(macOS 26.0, *) {
            let started = Date()
            do {
                let engine = try await AnalyzerSpeechEngine.make(locale: Locale(identifier: "en-US"), onProgress: nil)
                var partials = 0
                engine.onText = { _ in partials += 1 }
                let text = try await SpeechEngines.transcribe(audio, engine: engine)
                report("on-device dictation model transcribes speech", score(text) >= 8,
                       "\"\(text)\" in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
                report("dictation adds punctuation and capitals", text.first?.isUppercase == true && text.contains("?"), text)
                report("words appear while still speaking", partials > 1, "\(partials) updates")
            } catch {
                report("on-device dictation model", false, "\(error)")
            }
        }
        if SFSpeechRecognizer.authorizationStatus() == .authorized {
            do {
                let engine = try await LegacySpeechEngine.make(locale: Locale(identifier: "en-US"))
                let text = try await SpeechEngines.transcribe(audio, engine: engine)
                report("older recogniser (macOS 14–25) transcribes speech", score(text) >= 7, "\"\(text)\"")
            } catch {
                report("older recogniser", false, "\(error)")
            }
        } else {
            skip("older recogniser (macOS 14–25)", "Speech Recognition isn't allowed for this process")
        }
    }
}

// MARK: - Lyrics and meeting controls

/// Answers LRCLIB requests from a closure, so lookups can be tested offline.
final class MockLyricsProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var seen: [URL] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen.append(request.url!)
        // A body sent with the request arrives here as a stream: read back into the request.
        var request = self.request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            var body = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            stream.open()
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
            stream.close()
            request.httpBody = body
        }
        let (status, data) = Self.handler?(request) ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension SelfTest {
    static func lyricsAndMeetingTests() async {
        lrcTests()
        await lyricsLookupTests()
        await youTubeMusicLyricsTests()
        await meetingTests()
    }

    /// What's playing right now: whether it's YouTube Music, the video its page shows, and the
    /// lyrics the tool finds for it, asked afresh. The song's title isn't printed.
    static func lyricsLiveTests() async {
        let media = AppModel.shared.media
        if media.info == nil { media.start() }
        for _ in 0..<40 where media.info?.title.isEmpty ?? true { await pause(0.1) }
        guard let info = media.info, !info.title.isEmpty else { return skip("lyrics for what's playing", "nothing is playing") }
        let isYouTube = MusicApps.isYouTubeMusic(bundleID: info.bundleID)
        let video = YouTubeMusicPage.videoID(bundleID: info.bundleID)
        print("SELFTEST NOTE player \(info.bundleID), YouTube Music \(isYouTube), page video \(video == nil ? "not found" : "found"), playing \(info.isPlaying)")
        let song = LyricsClient.Song(title: info.title, artist: info.artist, album: info.album, duration: info.duration, player: info.bundleID)
        if isYouTube || video != nil {
            do {
                if let video, let track = try await YouTubeMusicLyrics().watch(video) {
                    report("the video YouTube Music's page shows is the song playing", YouTubeMusicLyrics.isSame(track, as: song),
                           track.lyricsID == nil ? "it has no lyrics" : "it has lyrics")
                }
                let started = Date()
                let record = try await YouTubeMusicLyrics().fetch(song, videoID: video)
                report("YouTube Music has lyrics for what's playing", record.found,
                       String(format: "%d timed lines, plain %@, %@, %.1f s", record.synced.count, record.plain.isEmpty ? "no" : "yes",
                              record.source ?? "-", Date().timeIntervalSince(started)))
            } catch {
                report("YouTube Music answers", false, error.localizedDescription)
            }
        }
        // The tool itself, with a cache of its own so nothing it already knows is used.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfLyricsLive-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = LyricsTool()
        tool.cache = LyricsCache(folder: folder)
        tool.load(song)
        for _ in 0..<150 where tool.status == .loading { await pause(0.1) }
        let now = tool.currentLines(at: info.position())
        report("the lyrics tool shows words in time for what's playing", tool.status == .synced,
               "\(tool.status), \(tool.source ?? "-"), line \(now.index.map(String.init) ?? "-") of \(tool.lines.count)")
    }

    /// YouTube Music's own lyrics, offline: its answers as its player gets them, made up here.
    private static func youTubeMusicLyricsTests() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLyricsProtocol.self]
        let session = URLSession(configuration: config)
        let youTube = YouTubeMusicLyrics(session: session)
        func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }
        func runs(_ text: String...) -> [String: Any] { ["runs": text.map { ["text": $0] }] }
        func song(_ id: String, _ title: String, _ artist: String, _ length: String) -> [String: Any] {
            ["musicResponsiveListItemRenderer": [
                "playlistItemData": ["videoId": id],
                "flexColumns": [["musicResponsiveListItemFlexColumnRenderer": ["text": runs(title)]],
                                ["musicResponsiveListItemFlexColumnRenderer": ["text": runs(artist, " • ", "Roads", " • ", length)]]]]]
        }
        func search(_ songs: [[String: Any]]) -> Data {
            json(["contents": ["tabbedSearchResultsRenderer": ["tabs": [["tabRenderer": ["content": ["sectionListRenderer": [
                "contents": [["musicShelfRenderer": ["contents": songs]]]]]]]]]]])
        }
        func watch(_ id: String, _ title: String, _ length: String, lyrics: Bool = true) -> Data {
            var tabs: [[String: Any]] = [["tabRenderer": ["content": ["musicQueueRenderer": ["content": ["playlistPanelRenderer": ["contents": [
                ["playlistPanelVideoRenderer": ["videoId": id, "selected": true, "title": runs(title), "lengthText": runs(length),
                                                "shortBylineText": runs("The Testers")]]]]]]]]]]
            if lyrics { tabs.append(["tabRenderer": ["endpoint": ["browseEndpoint": ["browseId": "MPLYt_\(id)"]]]]) }
            return json(["contents": ["singleColumnMusicWatchNextResultsRenderer": ["tabbedRenderer": ["watchNextTabbedResultsRenderer": ["tabs": tabs]]]]])
        }
        let timed = json(["contents": ["elementRenderer": ["newElement": ["type": ["componentType": ["model": ["timedLyricsModel": ["lyricsData": [
            "timedLyricsData": [["lyricLine": "One", "cueRange": ["startTimeMilliseconds": "500", "endTimeMilliseconds": "2900"]],
                                ["lyricLine": "Two", "cueRange": ["startTimeMilliseconds": "3000", "endTimeMilliseconds": "5000"]]],
            "sourceMessage": "Source: Musixmatch"]]]]]]]]])
        let noTimed = json(["contents": ["elementRenderer": ["newElement": ["type": ["componentType": ["model": ["musicMessageModel": [:]]]]]]]])
        let plain = json(["contents": ["sectionListRenderer": ["contents": [["musicDescriptionShelfRenderer": [
            "description": runs("Plain one\nPlain two"), "footer": runs("Source: LyricFind")]]]]]])
        struct Asked { var endpoint: String; var android: Bool; var body: [String: Any] }
        nonisolated(unsafe) var asked: [Asked] = []
        nonisolated(unsafe) var hasTimed = true
        func answer(_ request: URLRequest) -> (Int, Data) {
            guard let url = request.url, url.host == "music.youtube.com" else { return (404, Data()) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let android = request.value(forHTTPHeaderField: "User-Agent")?.contains("android") == true
            let endpoint = url.lastPathComponent
            asked.append(Asked(endpoint: endpoint, android: android, body: body))
            switch endpoint {
            case "search":
                return (200, search([song("live", "Night Drive (Live)", "The Testers", "5:20"), song("other", "Another Song", "The Testers", "3:20"),
                                     song("cover", "Night Drive", "Someone Else", "3:21"), song("right", "Night Drive", "The Testers", "3:21")]))
            case "next":
                let id = body["videoId"] as? String ?? ""
                return (200, id == "old" ? watch(id, "The Song Before", "4:00") : id == "bare" ? watch(id, "Night Drive", "3:20", lyrics: false)
                        : watch(id, "Night Drive", "3:20"))
            case "browse":
                return (200, android ? (hasTimed ? timed : noTimed) : plain)
            default:
                return (404, Data())
            }
        }
        MockLyricsProtocol.handler = answer
        let nightDrive = LyricsClient.Song(title: "Night Drive", artist: "The Testers", album: "Roads", duration: 200)

        let found = (try? await youTube.search(nightDrive)) ?? []
        report("YouTube Music's search picks the song with the same title and length, by the same artist first",
               found.map(\.videoID) == ["right", "cover"], found.map(\.videoID).joined(separator: ", "))

        asked = []
        let record = try? await youTube.fetch(nightDrive)
        report("YouTube Music's timed lyrics are read, in seconds",
               record?.synced == [LyricLine(time: 0.5, text: "One"), LyricLine(time: 3, text: "Two")], "\(record?.synced ?? [])")
        report("they're credited to YouTube Music and where it got them", record?.source == "YouTube Music · Musixmatch", record?.source ?? "-")
        report("timed lines are asked for the way YouTube Music's Android app asks",
               asked.map(\.endpoint) == ["search", "next", "browse"] && asked.last?.android == true
                   && asked.last?.body["browseId"] as? String == "MPLYt_right")
        let sent = Set(asked.flatMap { $0.body.keys })
        report("only the song's title and artist, a video and its lyrics are named in what's sent",
               sent.isSubset(of: ["context", "query", "params", "videoId", "isAudioOnly", "browseId"])
                   && asked.first?.body["query"] as? String == "Night Drive The Testers", sent.sorted().joined(separator: ", "))

        asked = []
        hasTimed = false
        let plainRecord = try? await youTube.fetch(nightDrive)
        report("without timed lines, YouTube Music's plain words are kept",
               plainRecord?.synced.isEmpty == true && plainRecord?.plain == "Plain one\nPlain two"
                   && plainRecord?.source == "YouTube Music · LyricFind" && asked.last?.android == false)
        hasTimed = true

        asked = []
        let fromPage = try? await youTube.fetch(nightDrive, videoID: "page")
        report("the video YouTube Music's page is playing is used when it's the song, with no search",
               fromPage?.synced.isEmpty == false && !asked.contains { $0.endpoint == "search" }
                   && asked.last?.body["browseId"] as? String == "MPLYt_page")
        asked = []
        _ = try? await youTube.fetch(nightDrive, videoID: "old")
        report("a page still showing the song before is passed over for a search",
               asked.contains { $0.endpoint == "search" } && asked.last?.body["browseId"] as? String == "MPLYt_right")
        let bare = try? await youTube.fetch(nightDrive, videoID: "bare")
        report("a song YouTube Music has no lyrics for comes back as not found", bare?.found == false)

        report("YouTube Music's lengths, titles and page addresses are read",
               YouTubeMusicLyrics.seconds("1:02:03") == 3723 && YouTubeMusicLyrics.seconds("3:45") == 225 && YouTubeMusicLyrics.seconds("2.7B plays") == nil
                   && YouTubeMusicLyrics.sameTitle("Café (Live)", "cafe") && !YouTubeMusicLyrics.sameTitle("Night Drive", "Day Drive")
                   && YouTubeMusicPage.videoID(from: URL(string: "https://music.youtube.com/watch?v=abc123&list=RD")!) == "abc123"
                   && YouTubeMusicPage.videoID(from: URL(string: "https://www.youtube.com/watch?v=abc123")!) == nil)
        report("YouTube Music players are told apart from other players",
               MusicApps.isYouTubeMusic(bundleID: "com.github.th-ch.youtube-music") && !MusicApps.isYouTubeMusic(bundleID: "com.apple.Music")
                   && !MusicApps.isYouTubeMusic(bundleID: "com.spotify.client"))

        // The tool end to end: YouTube Music first, LRCLIB when it has no timed lines.
        let settings = AppSettings.shared
        let saved = settings.lyricsFromYouTubeMusic
        defer { settings.lyricsFromYouTubeMusic = saved }
        settings.lyricsFromYouTubeMusic = true
        nonisolated(unsafe) var lrclibAsked = 0
        MockLyricsProtocol.handler = { request in
            if request.url?.host == "lrclib.net" {
                lrclibAsked += 1
                return request.url!.path.hasSuffix("/get") ? (200, json(["syncedLyrics": "[00:01.00]Open one\n[00:04.00]Open two"])) : (404, Data())
            }
            return answer(request)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfYTLyrics-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = LyricsTool()
        tool.client = LyricsClient(session: session)
        tool.youTubeMusic = youTube
        tool.cache = LyricsCache(folder: folder)
        tool.isYouTubeMusic = { $0 == "test.youtube.music" }
        tool.pageVideo = { _ in nil }
        func show(_ song: LyricsClient.Song) async -> String {
            tool.load(nil)
            tool.load(song)
            for _ in 0..<30 where tool.status == .loading { await pause(0.1) }
            return tool.currentLines(at: 1.2).current?.text ?? "-"
        }
        var playing = nightDrive
        playing.player = "test.youtube.music"
        lrclibAsked = 0
        let fromYouTube = await show(playing)
        report("with YouTube Music playing, its own timed lyrics show, and LRCLIB isn't asked",
               fromYouTube == "One" && tool.source == "YouTube Music · Musixmatch" && lrclibAsked == 0, "\(fromYouTube), \(tool.source ?? "-")")
        hasTimed = false
        playing.title = "Night Drive "
        let fromOpen = await show(playing)
        report("when YouTube Music has only plain words, LRCLIB's timed lyrics show", fromOpen == "Open one" && tool.source == "LRCLIB",
               "\(fromOpen), \(tool.source ?? "-")")
        hasTimed = true
        var other = nightDrive
        other.title = "Night Drive  "
        other.player = "com.spotify.client"
        asked = []
        let elsewhere = await show(other)
        report("with another player, YouTube Music isn't asked", elsewhere == "Open one" && asked.isEmpty)
        settings.lyricsFromYouTubeMusic = false
        playing.title = "Night Drive   "
        asked = []
        let switchedOff = await show(playing)
        report("with the setting off, YouTube Music isn't asked even while it plays", switchedOff == "Open one" && asked.isEmpty)
        MockLyricsProtocol.handler = nil

        // One real lookup, to be sure YouTube Music still answers the way the client expects.
        do {
            let live = try await YouTubeMusicLyrics().fetch(.init(title: "Bohemian Rhapsody", artist: "Queen", album: "", duration: 355))
            report("YouTube Music answers with timed lyrics", live.synced.count > 20, "\(live.synced.count) lines, \(live.source ?? "-")")
        } catch {
            skip("YouTube Music answers with timed lyrics", "offline: \(error.localizedDescription)")
        }
    }

    private static func lrcTests() {
        let lrc = """
        [ar:Test Band]
        [offset:+500]
        [00:01.00]First line
        [00:05.50][00:20.00]Repeated line
        [00:10.25]
        [01:02.5]Third line
        not a lyric
        """
        let lines = LRCParser.parse(lrc)
        report("LRC lines are parsed and sorted", lines.map(\.text) == ["First line", "Repeated line", "", "Repeated line", "Third line"],
               lines.map(\.text).joined(separator: " | "))
        report("LRC offsets and repeated stamps", lines.map(\.time) == [0.5, 5.0, 9.75, 19.5, 62.0], "\(lines.map(\.time))")
        let at = { (position: Double) in LRCParser.index(in: lines, at: position) }
        report("current line follows the song's position", at(0.2) == nil && at(0.5) == 0 && at(7) == 1 && at(100) == 4)

        let messy = LyricsClient.Song(title: "Night Drive (Official Audio)", artist: "The Testers - Topic", album: "", duration: 200)
        let clean = LyricsClient.clean(messy)
        report("video-site titles are tidied for lookup", clean.title == "Night Drive" && clean.artist == "The Testers",
               "\(clean.title) / \(clean.artist)")
        let dashed = LyricsClient.clean(.init(title: "The Testers - Night Drive [Lyrics]", artist: "", album: "", duration: 0))
        report("\"Artist - Song\" titles are split", dashed.artist == "The Testers" && dashed.title == "Night Drive",
               "\(dashed.title) / \(dashed.artist)")
        let featured = LyricsClient.clean(.init(title: "Song", artist: "Main feat. Guest", album: "", duration: 0))
        report("featured artists are dropped for lookup", featured.artist == "Main")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfLyrics-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = LyricsCache(folder: folder)
        let record = LyricsRecord(synced: lines, plain: "", fetched: Date())
        cache.save(record, for: "song|band|200")
        report("lyrics are cached on disk", cache.load("song|band|200")?.synced == lines)
        cache.save(LyricsRecord(synced: [], plain: "", fetched: Date().addingTimeInterval(-4 * 86_400)), for: "missing")
        cache.save(LyricsRecord(synced: [], plain: "", fetched: Date()), for: "missing-today")
        report("\"not found\" is remembered for three days, then asked again",
               cache.load("missing") == nil && cache.load("missing-today") != nil)
    }

    private static func lyricsLookupTests() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLyricsProtocol.self]
        let client = LyricsClient(session: URLSession(configuration: config))
        func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

        // The exact lookup misses; the tidied one hits.
        MockLyricsProtocol.seen = []
        MockLyricsProtocol.handler = { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let track = items.first { $0.name == "track_name" }?.value
            if request.url!.path.hasSuffix("/get"), track == "Night Drive" {
                return (200, json(["duration": 200, "syncedLyrics": "[00:01.00]Hello\n[00:02.00]World", "plainLyrics": "Hello\nWorld"]))
            }
            return (404, Data())
        }
        let song = LyricsClient.Song(title: "Night Drive (Official Audio)", artist: "The Testers - Topic", album: "Roads", duration: 200)
        do {
            let record = try await client.fetch(song)
            report("lookup retries with a tidied title", record.synced.map(\.text) == ["Hello", "World"],
                   "\(MockLyricsProtocol.seen.count) requests")
            let names = Set(MockLyricsProtocol.seen.flatMap {
                (URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name)
            })
            report("only the song's title, artist, album and length are sent",
                   names.isSubset(of: ["track_name", "artist_name", "album_name", "duration"]), names.sorted().joined(separator: ", "))
        } catch {
            report("lookup retries with a tidied title", false, "\(error)")
        }

        // Nothing exact: search, and take the closest length.
        MockLyricsProtocol.handler = { request in
            if request.url!.path.hasSuffix("/search") {
                return (200, json([["duration": 320, "syncedLyrics": "[00:01.00]Long version"],
                                   ["duration": 201, "syncedLyrics": "[00:01.00]Right version"],
                                   ["duration": 199, "plainLyrics": "Plain only"]]))
            }
            return (404, Data())
        }
        let searched = try? await client.fetch(.init(title: "Night Drive", artist: "The Testers", album: "", duration: 200))
        report("search picks the version with the same length and synced words",
               searched?.synced.first?.text == "Right version", searched?.synced.first?.text ?? "nothing")

        MockLyricsProtocol.handler = { _ in (404, Data()) }
        let missing = try? await client.fetch(.init(title: "Unknown", artist: "Nobody", album: "", duration: 100))
        report("unknown songs come back as not found", missing?.found == false)

        // The tool end to end, offline.
        MockLyricsProtocol.handler = { request in
            request.url!.path.hasSuffix("/get")
                ? (200, json(["syncedLyrics": "[00:00.50]One\n[00:03.00]Two"])) : (404, Data())
        }
        let tool = LyricsTool()
        tool.client = client
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfLyricsTool-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        tool.cache = LyricsCache(folder: folder)
        tool.load(.init(title: "Song", artist: "Band", album: "", duration: 120))
        for _ in 0..<20 where tool.status == .loading { await pause(0.1) }
        let lines = tool.currentLines(at: 1.0)
        report("lyrics tool shows the current and next line", tool.status == .synced && lines.current?.text == "One" && lines.next?.text == "Two",
               "\(tool.status)")
        MockLyricsProtocol.handler = { _ in (500, Data()) }
        tool.load(nil)
        tool.load(.init(title: "Song", artist: "Band", album: "", duration: 120))
        report("a song looked up before comes from the cache", tool.status == .synced)

        // One real lookup, to be sure LRCLIB still answers the way the client expects.
        do {
            let live = try await LyricsClient().fetch(.init(title: "Blinding Lights", artist: "The Weeknd", album: "", duration: 200))
            report("LRCLIB answers with synced lyrics", live.synced.count > 20, "\(live.synced.count) lines")
        } catch {
            skip("LRCLIB answers with synced lyrics", "offline: \(error.localizedDescription)")
        }
    }

    /// A microphone other than the default that's safe to open in a test: built in, USB or
    /// virtual, never Bluetooth (which would switch AirPods to call mode) or an iPhone.
    private static func otherMicrophoneName() -> String? {
        func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ empty: T) -> (T, UInt32)? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var value = empty
            var size = UInt32(MemoryLayout<T>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? (value, size) : nil
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return nil }
        // Combined devices are left out: apps make hidden ones that other apps can't open.
        let safe: Set<UInt32> = [kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeVirtual]
        for device in devices where device != MicrophoneUsers.defaultInputDevice {
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  let transport = property(device, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0))?.0,
                  safe.contains(transport) else { continue }
            var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &nameSize, &name) == noErr,
               let text = name?.takeRetainedValue() as String? { return text }
        }
        return nil
    }

    static func meetingTests() async {
        let cases: [(String, String?)] = [("us.zoom.xos", "Zoom"), ("com.microsoft.teams2", "Microsoft Teams"),
                                          ("com.google.Chrome.helper", "Google Meet"), ("com.apple.WebKit.GPU", "Google Meet"),
                                          ("Cisco-Systems.Spark", "Webex"), ("com.apple.avconferenced", "FaceTime"),
                                          ("com.apple.CoreSpeech", nil), ("com.example.recorder", nil)]
        let wrong = cases.filter { MeetingApp.matching(bundleID: $0.0)?.name != $0.1 }
        report("call apps are recognised from the process using the mic", wrong.isEmpty, wrong.map(\.0).joined(separator: ", "))
        let zoom = MeetingTool.detect(users: [.init(pid: 4242, bundleID: "us.zoom.xos")])
        report("a Zoom call is detected", zoom?.app.name == "Zoom")
        if MeetingTool.meetBrowser() == nil {
            report("a browser using the mic isn't a call without a Meet tab",
                   MeetingTool.detect(users: [.init(pid: 4243, bundleID: "com.google.Chrome.helper")]) == nil)
        }
        // FaceTime's sound runs in a system service, which counts only while FaceTime is open.
        let faceTimeOpen = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.FaceTime" }
        let viaService = MeetingTool.detect(users: [.init(pid: 4244, bundleID: "com.apple.avconferenced")])
        report("a FaceTime call is found from the service that carries its sound",
               faceTimeOpen ? viaService?.app.name == "FaceTime" && viaService?.pid != 4244 : viaService == nil,
               faceTimeOpen ? "FaceTime is open" : "FaceTime is closed, so it isn't a call")
        // FaceTime's camera, captions, sharing and adding people are pressed in its window.
        if let faceTime = MeetingApp.catalogue.first(where: { $0.name == "FaceTime" }) {
            report("FaceTime can mute and switch its camera from the notch", faceTime.canMute && faceTime.canSwitchCamera)
            report("FaceTime's extra buttons are offered",
                   faceTime.actions.map(\.title) == ["Add People", "Desk View", "Captions", "Share Screen", "End"],
                   faceTime.actions.map(\.title).joined(separator: ", "))
        }
        let symbols = MeetingApp.catalogue.flatMap(\.actions).flatMap { $0.onWhen == nil ? [$0.symbol] : [$0.symbol, $0.symbol(on: true)] }
        let missing = symbols.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        report("every extra button has an icon", missing.isEmpty, missing.joined(separator: ", "))
        if let share = MeetingApp.catalogue.first(where: { $0.name == "FaceTime" })?.actions.first(where: { $0.title == "Share Screen" }) {
            report("FaceTime's Share Screen turns into Stop Sharing while a share is on",
                   share.title(on: true) == "Stop Sharing" && share.opensSharingPicker && share.offSteps == [CallControl(id: "stop")]
                       && share.knownWhen != nil)
            let faceTime = MeetingApp.catalogue.first { $0.name == "FaceTime" }
            let throughPanel = faceTime?.actions.filter { $0.panelControl != nil }.map(\.title) ?? []
            report("macOS's call panel is hidden under a picture of the screen unless switched off",
                   AppSettings.shared.meetingCoverPanel == ((UserDefaults.standard.object(forKey: "meetingCoverPanel") as? Bool) ?? true)
                       && ToolCenter.shared.meeting.permissions.contains(.screenRecording) == AppSettings.shared.meetingCoverPanel)
            let extra = CGRect(x: 1200, y: 6, width: 30, height: 24)
            let area = CallPanel.coverArea(extra: extra)
            report("the cover takes in the menu bar item and the panel below it",
                   area.contains(extra) && area.minY <= 0 && area.height > 400, "\(area)")
            let meet = MeetingApp.catalogue.first { $0.name == "Google Meet" }
            report("Google Meet's buttons are pressed in its page, wherever its window is",
                   meet?.pressesInPlace == true && meet?.muteButtons != nil && meet?.cameraButtons != nil)
            report("Google Meet offers Raise Hand, Captions, Share Screen, React and Leave",
                   meet?.actions.map(\.title) == ["Raise Hand", "Captions", "Share Screen", "React", "Leave"])
            let react = meet?.actions.first { $0.title == "React" }
            report("Meet's React opens its emoji in the notch, sent with the switch that opens its bar of reactions",
                   react?.picksReaction == true && meet?.reactions?.opener.role == "AXCheckBox"
                   && meet?.reactions?.standard == ["💖", "👍", "🎉", "👏", "😂", "😮", "😢", "🤔", "👎"])
            report("an emoji is found whatever skin tone it's shown in",
                   CallControl.withoutSkinTone("👍🏽") == "👍" && MeetingTool.reactionEmoji("👍🏽") == "👍🏽"
                   && MeetingTool.reactionEmoji("💖") == "💖" && MeetingTool.reactionEmoji("Skin tone") == nil)
            let meetShare = meet?.actions.first { $0.title == "Share Screen" }
            report("Meet's Share Screen answers Safari's prompt however it's worded, and stops with Meet's own Stop",
                   meetShare?.answersPrompt == true && meetShare?.steps.last?.titles?.contains("Share Screen") == true
                       && meetShare?.steps.last?.titles?.contains("Allow to Share Screen") == true
                       && meetShare?.onWhen?.label == "You are presenting" && meetShare?.offSteps.first?.titles?.contains("Stop presenting") == true)
            report("a Meet lobby or a finished call isn't a call: Leave call must be there", meet?.inCallWhen?.label == "Leave call")
            report("FaceTime's Add People opens on its own in the middle of the screen",
                   faceTime?.actions.first { $0.title == "Add People" }?.sheetSize != nil)
            report("FaceTime's camera, Add People, Desk View and Share Screen go through macOS's call panel",
                   faceTime?.panelCamera != nil && throughPanel == ["Add People", "Desk View", "Share Screen"], throughPanel.joined(separator: ", "))
        }
        // A press shows at once and holds until the app agrees, or for a moment if it never does.
        var pending: (value: Bool, until: Date)? = (true, Date().addingTimeInterval(2))
        let held = MeetingTool.settle(false, &pending)
        let agreed = MeetingTool.settle(true, &pending)
        var stale: (value: Bool, until: Date)? = (true, Date().addingTimeInterval(-1))
        let gaveUp = MeetingTool.settle(false, &stale)
        report("a pressed button shows its new state until the app catches up",
               held == true && agreed == true && pending == nil && gaveUp == false && stale == nil)
        if let running = CameraUse.isAnyCameraRunning {
            report("Core Media says whether a camera is running", true, running ? "one is running" : "none running")
        } else {
            skip("Core Media says whether a camera is running", "this Mac has no camera")
        }
        report("our own use of the mic never counts as a call",
               MeetingTool.detect(users: [.init(pid: getpid(), bundleID: "us.zoom.xos")]) == nil)
        let users = MicrophoneUsers.current()
        report("Core Audio lists the apps using the mic", true, "\(users.count) now, mic \(MicrophoneUsers.isMicrophoneInUse ? "in use" : "idle")")
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            let mic = MicrophoneCapture()
            do {
                try mic.start()
                await pause(0.6)
                let mine = MicrophoneUsers.current().contains { $0.pid == getpid() }
                report("a process using the mic shows up in the list", mine && MicrophoneUsers.isMicrophoneInUse)
            } catch {
                report("a process using the mic shows up in the list", false, error.localizedDescription)
            }
            mic.stop()
            // A call on a microphone that isn't the default (a headset, or AirPods that became
            // the default after NotchShelf started) leaves the default mic idle, so only
            // watching each app catches it.
            let tool = ToolCenter.shared.meeting
            let wasRunning = tool.isRunning
            if !wasRunning { tool.start() }
            if let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: FileManager.default.isExecutableFile),
               let name = otherMicrophoneName() {
                await pause(1)
                let before = tool.refreshCount
                let second = Process()
                second.executableURL = URL(fileURLWithPath: ffmpeg)
                second.arguments = ["-hide_banner", "-loglevel", "error", "-f", "avfoundation", "-i", ":" + name,
                                    "-t", "5", "-f", "null", "-"]
                second.standardOutput = FileHandle.nullDevice
                second.standardError = FileHandle.nullDevice
                do {
                    try second.run()
                    await pause(3)
                    let listed = MicrophoneUsers.current().contains { $0.pid == second.processIdentifier }
                    report("a call on a microphone that isn't the default is noticed",
                           listed && tool.refreshCount > before,
                           "checked \(tool.refreshCount - before) times; the app using \(name) is \(listed ? "listed" : "not listed")")
                    second.terminate()
                    second.waitUntilExit()
                } catch {
                    report("a call on a microphone that isn't the default is noticed", false, error.localizedDescription)
                }
            } else {
                skip("a call on a microphone that isn't the default is noticed",
                     "needs ffmpeg, and a second microphone that isn't Bluetooth or an iPhone")
            }
            // A call can begin without any change in who uses the mic (FaceTime opening after
            // its call service already had the mic): the tool keeps looking while it has none,
            // and looks again whenever an app opens or comes forward.
            tool.debugIgnoreCalls = true
            tool.refresh()
            report("with no call found, the tool keeps looking out for one", tool.call == nil && tool.isLookingOut)
            let beforeLaunch = tool.refreshCount
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didLaunchApplicationNotification, object: NSWorkspace.shared,
                                                       userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
            await pause(0.2)
            report("an app opening makes the tool look for a call again", tool.refreshCount > beforeLaunch)
            tool.debugIgnoreCalls = false
            tool.refresh()
            if !wasRunning {
                tool.stop()
                report("a stopped tool stops looking out for calls", !tool.isLookingOut)
            }
        } else {
            skip("a process using the mic shows up in the list", "no microphone permission in this process")
        }
    }
}

// MARK: - Where the notch opens

extension SelfTest {
    /// Opening the notch lands on what's happening: Tools at a tool's tile, the Shelf for a
    /// file job, Home for music, and otherwise Home or the last view, as set.
    static func notchOpeningTests() async {
        let model = AppModel.shared
        let notch = model.notch
        let settings = AppSettings.shared
        let center = ToolCenter.shared
        let timer = center.focusTimer
        let savedHome = settings.hoverOpensHome
        let savedTab = settings.lastTab
        let savedEnabled = settings.enabledTools
        func target() -> String {
            let t = notch.openingTarget
            return "\(t.tab.rawValue)\(t.toolID.map { ":\($0)" } ?? "")"
        }

        model.media.debugShow(nil)
        // A real call in progress would outrank everything here, so the meeting tool is off
        // until the switched-on tools are put back at the end.
        if settings.enabledTools.contains(center.meeting.id) {
            settings.enabledTools.removeAll { $0 == center.meeting.id }
            center.sync()
        }
        await pause(0.3)
        if center.topActivity == nil {
            settings.hoverOpensHome = true
            if settings.homeEnabled { report("with nothing happening, it opens Home when set to", target() == "home", target()) }
            settings.hoverOpensHome = false
            if settings.clipboardEnabled {
                model.notch.vm.tab = .clipboard
                report("with nothing happening, it opens the last view when set to", target() == "clipboard", target())
            }
            settings.hoverOpensHome = savedHome
        } else {
            skip("opening with nothing happening", "a tool is showing something right now")
        }

        if settings.mediaEnabled && settings.homeEnabled {
            model.media.debugShow(NowPlaying(title: "Night Drive", artist: "The Testers", album: "", duration: 200,
                                             elapsed: 10, timestamp: Date(), rate: 1, isPlaying: true, bundleID: "com.apple.Music"))
            await pause(0.2)
            settings.hoverOpensHome = false
            if center.topActivity == nil {
                report("music playing opens Home, whatever the setting", target() == "home", target())
            }
            settings.hoverOpensHome = savedHome
        }

        if !center.isEnabled(timer) { center.setEnabled(timer, true) }
        await pause(0.2)
        timer.liveActivity = LiveActivity(toolID: timer.id, priority: ActivityPriority.timer,
                                          leading: .ring(0.5, .orange), trailing: .text("12:00", .white), sideWidth: 48)
        await pause(0.2)
        report("a running timer opens the Tools tab, ahead of music", target() == "tools:\(timer.id)", target())
        if settings.shelfEnabled {
            center.setJobProgress(0.4)
            report("a timer outranks a file job", target() == "tools:\(timer.id)", target())
            timer.liveActivity = nil
            await pause(0.2)
            report("a file job opens the Shelf", target() == "shelf", target())
            center.setJobProgress(nil)
        }
        timer.liveActivity = LiveActivity(toolID: timer.id, priority: ActivityPriority.timer,
                                          leading: .ring(0.5, .orange), trailing: .text("12:00", .white), sideWidth: 48)
        await pause(0.2)
        notch.openToCurrent()
        await pause(0.6)
        report("opening goes to that tab", notch.vm.tab == .tools, notch.vm.tab.rawValue)
        notch.collapse()
        timer.liveActivity = nil

        // A tool with a tab of its own opens that tab.
        let capture = center.capture
        let captureWasOn = center.isEnabled(capture)
        if !captureWasOn { center.setEnabled(capture, true) }
        await pause(0.2)
        capture.liveActivity = LiveActivity(toolID: capture.id, priority: ActivityPriority.recording,
                                            leading: .dot(.red, pulse: true), trailing: .text("0:05", .white))
        await pause(0.2)
        report("a recording opens the Screen capture tab", target() == "capture:capture", target())
        capture.liveActivity = nil
        if !captureWasOn { center.setEnabled(capture, false) }
        report("tool tabs show only while their tool is on",
               settings.isEnabled(.capture) == captureWasOn && NotchTab.tab(forTool: "lyrics") == nil
                   && NotchTab.tab(forTool: "systemStats") == .tools)

        settings.enabledTools = savedEnabled
        center.sync()
        settings.hoverOpensHome = savedHome
        settings.lastTab = savedTab
        notch.vm.tab = savedTab
        model.media.debugResume()
    }
}
