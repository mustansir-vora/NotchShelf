import AppKit
import SwiftUI

/// Screenshots and screen recordings that land on the shelf, plus (optionally) the
/// screenshots taken with macOS's own ⌘⇧3/4/5.
@MainActor
final class ScreenCaptureTool: NotchTool {
    enum Kind { case area, window, screen }

    @Published private(set) var recordingStarted: Date?
    @Published private(set) var lastCapture: URL? {
        didSet { if let lastCapture { recent = Array(([lastCapture] + recent.filter { $0 != lastCapture }).prefix(6)) } }
    }
    /// The newest captures in the captures folder, for the Capture tab.
    @Published private(set) var recent: [URL] = []
    @Published private(set) var busy = false
    @Published private(set) var lastError: String?
    private var recorder: ScreenRecorder?
    private let frame = RecordingFrame()
    private var ticker: Timer?
    private var watcher: ScreenshotWatcher?
    private let settings = AppSettings.shared

    init() {
        super.init(id: "capture", title: "Screen capture", symbol: "camera.viewfinder",
                   summary: "Screenshots and screen recordings that land on the shelf, ready to drag.")
    }

    override var permissions: [PermissionKind] { [.screenRecording] }

    var isRecording: Bool { recorder != nil }

    static let shortcutIDs = ["capture.area", "capture.window", "capture.screen", "capture.recordArea",
                              "capture.recordScreen"]

    func registerShortcuts() {
        let center = ShortcutCenter.shared
        let active: () -> Bool = { [weak self] in self?.isRunning ?? false }
        center.register(.init(id: "capture.area", title: "Screenshot of an area", defaultShortcut: nil,
                              isActive: active, handler: { [weak self] in self?.screenshot(.area) }))
        center.register(.init(id: "capture.window", title: "Screenshot of a window", defaultShortcut: nil,
                              isActive: active, handler: { [weak self] in self?.screenshot(.window) }))
        center.register(.init(id: "capture.screen", title: "Screenshot of the screen", defaultShortcut: nil,
                              isActive: active, handler: { [weak self] in self?.screenshot(.screen) }))
        center.register(.init(id: "capture.recordArea", title: "Record an area (press again to stop)",
                              defaultShortcut: nil, isActive: active,
                              handler: { [weak self] in self?.toggleRecording(.area) }))
        center.register(.init(id: "capture.recordScreen", title: "Record the screen (press again to stop)",
                              defaultShortcut: nil, isActive: active,
                              handler: { [weak self] in self?.toggleRecording(.screen) }))
    }

    override func start() {
        super.start()
        updateWatcher()
        loadRecent()
    }

    /// The six newest screenshots and recordings already in the captures folder.
    func loadRecent() {
        let keys: [URLResourceKey] = [.creationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: Paths.captures, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? []
        let dated = files.filter { ["png", "mov", "jpg", "heic"].contains($0.pathExtension.lowercased()) }
            .map { ($0, (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
        recent = dated.sorted { $0.1 > $1.1 }.prefix(6).map(\.0)
    }

    override func stop() {
        if isRecording { stopRecording() }
        watcher = nil
        super.stop()
    }

    override func settingsChanged() { updateWatcher() }

    private func updateWatcher() {
        if settings.captureWatchScreenshots {
            if watcher == nil {
                watcher = ScreenshotWatcher { urls in
                    AppModel.shared.shelf.add(urls)
                    HUDCenter.shared.message("Screenshot added to the shelf", symbol: "camera.fill")
                }
            }
        } else {
            watcher = nil
        }
    }

    // MARK: Screenshots

    func screenshot(_ kind: Kind) {
        guard isRunning, !busy, !CaptureOverlay.isShowing else { return }
        guard ensurePermission() else { return }
        busy = true
        AppModel.shared.notch.collapse()
        Task {
            defer { busy = false }
            guard let target = await pick(kind, verb: "Screenshot") else { return }
            do {
                let image = try await ScreenGrabber.image(of: target, windowShadow: settings.captureWindowShadow)
                let url = Paths.uniqueURL(in: Paths.captures, name: "Screenshot \(Self.stamp()).png")
                try ScreenGrabber.writePNG(image, to: url)
                deliver(url, copyImage: settings.captureCopyToClipboard)
                NSSound(named: "Grab")?.play()
            } catch {
                HUDCenter.shared.message(error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 3)
            }
        }
    }

    private func pick(_ kind: Kind, verb: String) async -> CaptureTarget? {
        switch kind {
        case .area: return await CaptureOverlay.pick(.area, verb: verb)
        case .window: return await CaptureOverlay.pick(.window, verb: verb)
        case .screen:
            // Give the notch a moment to close so it isn't caught mid-animation.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let screen = ScreenGeometry.screen(containing: NSEvent.mouseLocation) else { return nil }
            return .display(ScreenGeometry.displayID(of: screen), screen.frame)
        }
    }

    private func deliver(_ url: URL, copyImage: Bool) {
        lastCapture = url
        AppModel.shared.shelf.add([url])
        if copyImage, let image = NSImage(contentsOf: url) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
        }
        HUDCenter.shared.message(url.pathExtension == "mov" ? "Recording added to the shelf" : "Screenshot added to the shelf",
                                 symbol: url.pathExtension == "mov" ? "video.fill" : "camera.fill")
    }

    private func ensurePermission() -> Bool {
        if ScreenGrabber.hasPermission { return true }
        PermissionKind.screenRecording.request()
        HUDCenter.shared.message("Allow Screen Recording for NotchShelf, then try again",
                                 symbol: "lock.fill", duration: 3)
        return false
    }

    static func stamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: date)
    }

    // MARK: Recording

    func toggleRecording(_ kind: Kind) {
        if isRecording { stopRecording() } else { startRecording(kind) }
    }

    func startRecording(_ kind: Kind) {
        guard isRunning, !busy, !isRecording, !CaptureOverlay.isShowing else { return }
        guard ensurePermission() else { return }
        busy = true
        AppModel.shared.notch.collapse()
        Task {
            defer { busy = false }
            guard let target = await pick(kind, verb: "Record") else { return }
            var options = ScreenRecorder.Options()
            options.hevc = settings.captureHEVC
            options.systemAudio = settings.captureSystemAudio
            options.microphone = settings.captureMicrophone
            options.showsClicks = settings.captureShowClicks
            if options.microphone, PermissionKind.microphone.status == .notAsked {
                await PermissionKind.microphone.request()
            }
            let url = Paths.uniqueURL(in: Paths.captures, name: "Recording \(Self.stamp()).mov")
            let recorder = ScreenRecorder(url: url, options: options)
            recorder.onUnexpectedStop = { [weak self] _ in
                DispatchQueue.main.async { self?.stopRecording() }
            }
            do {
                try await recorder.start(target)
            } catch {
                HUDCenter.shared.message(error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 3)
                return
            }
            self.recorder = recorder
            if case .area = target { frame.show(around: target.rect) }
            recordingStarted = Date()
            updateActivity()
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateActivity() }
            }
            HUDCenter.shared.message("Recording · click the notch to stop", symbol: "record.circle", duration: 1.6)
        }
    }

    func stopRecording() {
        guard let recorder else { return }
        self.recorder = nil
        ticker?.invalidate()
        ticker = nil
        frame.hide()
        recordingStarted = nil
        liveActivity = nil
        Task {
            if let url = await recorder.stop() {
                lastError = nil
                deliver(url, copyImage: false)
            } else {
                lastError = recorder.failure
                HUDCenter.shared.message("The recording couldn't be saved", symbol: "exclamationmark.triangle.fill")
            }
        }
    }

    private func updateActivity() {
        guard let recordingStarted else { return }
        liveActivity = LiveActivity(toolID: id, priority: ActivityPriority.recording,
                                    leading: .dot(.accentColor, pulse: true),
                                    trailing: .text(Self.elapsed(since: recordingStarted), .white),
                                    sideWidth: 50, handlesClick: true)
    }

    static func elapsed(since start: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    override func liveActivityClicked() { stopRecording() }

    override func makeSettings() -> AnyView? { AnyView(CaptureSettings()) }
}

// MARK: - Watching macOS's own screenshots

/// Adds screenshots taken with ⌘⇧3/4/5 to the shelf. It watches the folder macOS saves
/// screenshots to and picks up new files that macOS marks as screen captures.
final class ScreenshotWatcher {
    let folder: URL
    private var source: DispatchSourceFileSystemObject?
    private var seen: Set<String> = []
    private let started = Date()
    private let onNew: ([URL]) -> Void

    init(folder: URL = ScreenshotWatcher.screenshotFolder, onNew: @escaping ([URL]) -> Void) {
        self.folder = folder
        self.onNew = onNew
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.scan() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    deinit { source?.cancel() }

    var isWatching: Bool { source != nil }

    /// Where macOS saves screenshots: the folder chosen in the Screenshot app, or the Desktop.
    static var screenshotFolder: URL {
        if let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"),
           !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: expanded, isDirectory: true)
            }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    func scan() {
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        var fresh: [URL] = []
        for url in files where !seen.contains(url.lastPathComponent) {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let created = values.creationDate, created >= started.addingTimeInterval(-2),
                  Self.isScreenCapture(url) else { continue }
            seen.insert(url.lastPathComponent)
            fresh.append(url)
        }
        if !fresh.isEmpty { onNew(fresh) }
    }

    /// macOS tags its screenshots and screen recordings with this attribute.
    static func isScreenCapture(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0
    }
}

// MARK: - Views

private struct CaptureSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Toggle("Add screenshots I take with ⌘⇧3, ⌘⇧4 or ⌘⇧5 to the shelf", isOn: $settings.captureWatchScreenshots)
        Toggle("Copy screenshots to the clipboard too", isOn: $settings.captureCopyToClipboard)
        Toggle("Give window screenshots a shadow", isOn: $settings.captureWindowShadow)
        Toggle("Record the Mac's sound", isOn: $settings.captureSystemAudio)
        if #available(macOS 15.0, *) {
            Toggle("Record the microphone", isOn: $settings.captureMicrophone)
            Toggle("Highlight clicks in recordings", isOn: $settings.captureShowClicks)
        }
        Picker("Recording format", selection: $settings.captureHEVC) {
            Text("H.264 (plays everywhere)").tag(false)
            Text("HEVC (smaller files)").tag(true)
        }
        LabeledContent("Screenshot of an area") { ShortcutRecorder(actionID: "capture.area") }
        LabeledContent("Screenshot of a window") { ShortcutRecorder(actionID: "capture.window") }
        LabeledContent("Screenshot of the screen") { ShortcutRecorder(actionID: "capture.screen") }
        LabeledContent("Record an area") { ShortcutRecorder(actionID: "capture.recordArea") }
        LabeledContent("Record the screen") { ShortcutRecorder(actionID: "capture.recordScreen") }
        LabeledContent("Saved in") {
            Button("Show in Finder") { NSWorkspace.shared.open(Paths.captures) }
        }
    }
}
