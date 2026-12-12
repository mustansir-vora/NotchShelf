import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreAudio
import SwiftUI

/// A key press sent to a meeting app.
struct KeyCombo: Equatable {
    var key: Int
    var flags: CGEventFlags
    var display: String
}

/// A video-call app NotchShelf knows how to drive.
struct MeetingApp: Equatable {
    var name: String
    /// Bundle IDs (or their start) of the app and the helper processes that use the mic.
    var bundlePrefixes: [String]
    var mute: KeyCombo?
    var camera: KeyCombo?
    /// Menu items that mute and unmute, for apps whose menus say which state they're in.
    var muteMenu: (mute: String, unmute: String)?
    var cameraMenu: (start: String, stop: String)?
    /// Google Meet runs in a browser tab, found by its window title.
    var inBrowser = false

    /// The icon shown when the app isn't installed: Resources/MeetingIcons/<name>.png, from
    /// each maker's App Store listing. FaceTime is always on the Mac.
    var bundledIcon: String? {
        ["Zoom": "zoom", "Microsoft Teams": "teams", "Webex": "webex", "Slack": "slack",
         "Discord": "discord", "Google Meet": "meet"][name]
    }

    static func == (a: MeetingApp, b: MeetingApp) -> Bool { a.name == b.name }

    private static let cmdShift: CGEventFlags = [.maskCommand, .maskShift]

    static let catalogue: [MeetingApp] = [
        MeetingApp(name: "Zoom", bundlePrefixes: ["us.zoom.xos"],
                   mute: KeyCombo(key: kVK_ANSI_A, flags: cmdShift, display: "⌘⇧A"),
                   camera: KeyCombo(key: kVK_ANSI_V, flags: cmdShift, display: "⌘⇧V"),
                   muteMenu: ("Mute audio", "Unmute audio"), cameraMenu: ("Start video", "Stop video")),
        MeetingApp(name: "Microsoft Teams", bundlePrefixes: ["com.microsoft.teams2", "com.microsoft.teams"],
                   mute: KeyCombo(key: kVK_ANSI_M, flags: cmdShift, display: "⌘⇧M"),
                   camera: KeyCombo(key: kVK_ANSI_O, flags: cmdShift, display: "⌘⇧O")),
        MeetingApp(name: "Webex", bundlePrefixes: ["Cisco-Systems.Spark", "com.webex.meetingmanager"],
                   mute: KeyCombo(key: kVK_ANSI_M, flags: cmdShift, display: "⌘⇧M"),
                   camera: KeyCombo(key: kVK_ANSI_V, flags: cmdShift, display: "⌘⇧V")),
        MeetingApp(name: "Slack", bundlePrefixes: ["com.tinyspeck.slackmacgap"],
                   mute: KeyCombo(key: kVK_Space, flags: cmdShift, display: "⌘⇧Space"),
                   camera: KeyCombo(key: kVK_ANSI_V, flags: cmdShift, display: "⌘⇧V")),
        MeetingApp(name: "Discord", bundlePrefixes: ["com.hnc.Discord"],
                   mute: KeyCombo(key: kVK_ANSI_M, flags: cmdShift, display: "⌘⇧M"), camera: nil),
        MeetingApp(name: "FaceTime", bundlePrefixes: ["com.apple.FaceTime"], mute: nil, camera: nil),
        MeetingApp(name: "Google Meet",
                   bundlePrefixes: ["com.google.Chrome", "com.apple.Safari", "com.apple.WebKit", "company.thebrowser",
                                    "com.microsoft.edgemac", "com.brave.Browser", "org.mozilla.firefox",
                                    "com.vivaldi.Vivaldi", "com.operasoftware.Opera"],
                   mute: KeyCombo(key: kVK_ANSI_D, flags: .maskCommand, display: "⌘D"),
                   camera: KeyCombo(key: kVK_ANSI_E, flags: .maskCommand, display: "⌘E"), inBrowser: true),
    ]

    static func matching(bundleID: String) -> MeetingApp? {
        catalogue.first { app in app.bundlePrefixes.contains { bundleID.hasPrefix($0) } }
    }
}

/// Which processes are using a microphone, from Core Audio. Nothing is recorded.
enum MicrophoneUsers {
    struct User: Equatable {
        var pid: pid_t
        var bundleID: String
    }

    static func current() -> [User] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &objects) == noErr
        else { return [] }
        return objects.compactMap { object in
            guard uint32(object, kAudioProcessPropertyIsRunningInput) == 1 else { return nil }
            let pid = pid_t(bitPattern: uint32(object, kAudioProcessPropertyPID) ?? 0)
            return User(pid: pid, bundleID: string(object, kAudioProcessPropertyBundleID) ?? "")
        }
    }

    /// Whether any app has the default microphone open.
    static var isMicrophoneInUse: Bool {
        guard let device = defaultInputDevice else { return false }
        return uint32(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
    }

    static var defaultInputDevice: AudioObjectID? {
        uint32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice).map { AudioObjectID($0) }
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}

/// Finds and presses menu items, and finds windows by title, through Accessibility.
enum AXHelpers {
    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func title(_ element: AXUIElement) -> String? { attribute(element, kAXTitleAttribute) as? String }

    /// The first menu item in the app's menu bar whose title is one of `titles`.
    static func menuItem(pid: pid_t, titles: [String]) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        func search(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            if let title = title(element), titles.contains(title) { return element }
            guard depth < 4 else { return nil }
            for child in children(element) {
                if let found = search(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return search(bar as! AXUIElement, depth: 0)
    }

    static func windows(pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return (attribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }
}

/// Notices a call (an app from the catalogue using the microphone) and offers mute and
/// camera buttons, which press the app's own shortcuts.
@MainActor
final class MeetingTool: NotchTool {
    struct Call: Equatable {
        var app: MeetingApp
        var pid: pid_t
        var started: Date
        /// Known only for apps whose menus show it.
        var muted: Bool?
        var cameraOn: Bool?
    }

    @Published private(set) var call: Call?
    /// For snapshots: shows a made-up call.
    func debugShow(_ call: Call?) { self.call = call }
    private var timer: Timer?
    private var listener: AudioObjectPropertyListenerBlock?
    private var listenedDevice: AudioObjectID?
    private let settings = AppSettings.shared

    init() {
        super.init(id: "meeting", title: "Meeting controls", symbol: "video.fill",
                   summary: "During a Zoom, Teams, Webex, Slack, Discord or Google Meet call, shows mute and camera buttons in the notch.")
    }

    override var permissions: [PermissionKind] { [.accessibility] }

    func registerShortcuts() {
        let active: () -> Bool = { [weak self] in self?.isRunning ?? false }
        ShortcutCenter.shared.register(.init(id: "meeting.mute", title: "Mute or unmute the call", defaultShortcut: nil,
                                             isActive: active, handler: { [weak self] in self?.toggleMute() }))
        ShortcutCenter.shared.register(.init(id: "meeting.camera", title: "Turn the call's camera on or off", defaultShortcut: nil,
                                             isActive: active, handler: { [weak self] in self?.toggleCamera() }))
    }

    override func start() {
        super.start()
        watchMicrophone()
        refresh()
    }

    override func stop() {
        unwatchMicrophone()
        timer?.invalidate()
        timer = nil
        call = nil
        super.stop()
    }

    override func settingsChanged() { updateActivity() }

    // MARK: Watching

    /// Core Audio says when the microphone starts or stops being used; only then is the
    /// list of apps checked, and every few seconds while it's in use.
    private func watchMicrophone() {
        guard let device = MicrophoneUsers.defaultInputDevice else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        if AudioObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr {
            listener = block
            listenedDevice = device
        }
    }

    private func unwatchMicrophone() {
        guard let device = listenedDevice, let listener else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectRemovePropertyListenerBlock(device, &address, .main, listener)
        self.listener = nil
        listenedDevice = nil
    }

    func refresh() {
        guard isRunning else { return }
        let found = Self.detect(users: MicrophoneUsers.current())
        if let found {
            var next = Call(app: found.app, pid: found.pid, started: call?.app == found.app ? call!.started : Date())
            if let menu = found.app.muteMenu {
                if AXHelpers.menuItem(pid: found.pid, titles: [menu.unmute]) != nil { next.muted = true }
                else if AXHelpers.menuItem(pid: found.pid, titles: [menu.mute]) != nil { next.muted = false }
            }
            if let menu = found.app.cameraMenu {
                if AXHelpers.menuItem(pid: found.pid, titles: [menu.stop]) != nil { next.cameraOn = true }
                else if AXHelpers.menuItem(pid: found.pid, titles: [menu.start]) != nil { next.cameraOn = false }
            }
            if next != call { call = next }
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
        } else {
            call = nil
            timer?.invalidate()
            timer = nil
        }
        updateActivity()
    }

    /// The call among the apps using the microphone. A browser counts only when one of its
    /// windows shows a Google Meet tab.
    static func detect(users: [MicrophoneUsers.User]) -> (app: MeetingApp, pid: pid_t)? {
        for user in users where user.pid != getpid() {
            guard let app = MeetingApp.matching(bundleID: user.bundleID) else { continue }
            if app.inBrowser {
                if let browser = meetBrowser() { return (app, browser.processIdentifier) }
                continue
            }
            // Helpers report their own pid; use the app the user sees.
            let owner = NSWorkspace.shared.runningApplications.first {
                guard let id = $0.bundleIdentifier else { return false }
                return app.bundlePrefixes.contains { id.hasPrefix($0) } && $0.activationPolicy == .regular
            }
            return (app, owner?.processIdentifier ?? user.pid)
        }
        return nil
    }

    /// A browser with a window whose title says Google Meet.
    static func meetBrowser() -> NSRunningApplication? {
        let browsers = MeetingApp.catalogue.first { $0.inBrowser }?.bundlePrefixes ?? []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, browsers.contains(where: { id.hasPrefix($0) }) else { continue }
            if meetWindow(pid: app.processIdentifier) != nil { return app }
        }
        return nil
    }

    static func meetWindow(pid: pid_t) -> AXUIElement? {
        AXHelpers.windows(pid: pid).first { window in
            let title = AXHelpers.title(window) ?? ""
            return title.hasPrefix("Meet") || title.contains("Google Meet")
        }
    }

    // MARK: Controls

    func toggleMute() {
        guard let call else { return }
        if let menu = call.app.muteMenu,
           let item = AXHelpers.menuItem(pid: call.pid, titles: [menu.mute, menu.unmute]) {
            AXUIElementPerformAction(item, kAXPressAction as CFString)
        } else if let combo = call.app.mute {
            Task { await Self.send(combo, to: call.pid, window: call.app.inBrowser ? Self.meetWindow(pid: call.pid) : nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refresh() }
    }

    func toggleCamera() {
        guard let call else { return }
        if let menu = call.app.cameraMenu,
           let item = AXHelpers.menuItem(pid: call.pid, titles: [menu.start, menu.stop]) {
            AXUIElementPerformAction(item, kAXPressAction as CFString)
        } else if let combo = call.app.camera {
            Task { await Self.send(combo, to: call.pid, window: call.app.inBrowser ? Self.meetWindow(pid: call.pid) : nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refresh() }
    }

    /// Brings the app (and the right window) forward, presses the keys, then goes back to
    /// the app that was in front. Returns false if the app couldn't be brought forward.
    @discardableResult
    static func send(_ combo: KeyCombo, to pid: pid_t, window: AXUIElement? = nil) async -> Bool {
        guard AXIsProcessTrusted(), let app = NSRunningApplication(processIdentifier: pid) else { return false }
        let previous = NSWorkspace.shared.frontmostApplication
        app.activate()
        if let window { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        try? await Task.sleep(nanoseconds: 60_000_000)
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(combo.key), keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(combo.key), keyDown: false)
        down?.flags = combo.flags
        up?.flags = combo.flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        try? await Task.sleep(nanoseconds: 150_000_000)
        if let previous, previous.processIdentifier != pid { previous.activate() }
        return true
    }

    private func updateActivity() {
        guard let call else {
            liveActivity = nil
            return
        }
        let mic: LiveActivity.Piece = call.muted == true
            ? .symbol("mic.slash.fill", .red)
            : .symbol("mic.fill", .white.opacity(0.9))
        liveActivity = LiveActivity(toolID: id, priority: ActivityPriority.call,
                                    leading: .symbol(call.app.inBrowser || call.app.name == "FaceTime" ? "video.fill" : "phone.fill", .green),
                                    trailing: mic, handlesClick: settings.meetingClickToMute && call.app.mute != nil)
    }

    override func liveActivityClicked() { toggleMute() }

    override func makeSettings() -> AnyView? { AnyView(MeetingSettings()) }
}

// MARK: - Views

private struct MeetingSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Toggle("Click the notch during a call to mute or unmute", isOn: $settings.meetingClickToMute)
        LabeledContent("Mute or unmute") { ShortcutRecorder(actionID: "meeting.mute") }
        LabeledContent("Camera on or off") { ShortcutRecorder(actionID: "meeting.camera") }
        Text("The buttons press each app's own shortcut, so they follow the app's settings. Google Meet's tab must be the one showing in its browser window.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
