import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreAudio
import CoreMediaIO
import OSLog
import SwiftUI

/// The steps the meeting buttons take, in the system log (subsystem local.notchshelf.app,
/// category meetings): which control was pressed and how long each wait took, nothing more.
let meetingLog = Logger(subsystem: "local.notchshelf.app", category: "meetings")

/// A key press sent to a meeting app.
struct KeyCombo: Equatable {
    var key: Int
    var flags: CGEventFlags
    var display: String
}

/// A control in a call app's window, found through Accessibility by its identifier or by the
/// start of its description.
struct CallControl: Equatable {
    var id: String?
    var label: String?
    /// A menu item's title, for an item in a menu the steps before it opened.
    var title: String?
    /// Titles any of which will do, for a prompt worded differently from one time to the next.
    var titles: [String]?
    /// An emoji button (Meet's reactions), whatever skin tone the app shows it in.
    var emoji: String?
    /// One of the control's own named actions (such as Stop) to use instead of pressing it.
    var action: String?
    /// The kind of control, when another element shares its identifier.
    var role: String?

    init(id: String, role: String? = nil) {
        self.id = id
        self.role = role
    }
    init(label: String, action: String? = nil, role: String? = nil) {
        self.label = label
        self.action = action
        self.role = role
    }
    init(menuItem title: String) { self.title = title }
    init(oneOf titles: [String]) { self.titles = titles }
    init(emoji: String) { self.emoji = emoji }

    /// The emoji with any skin tone taken out, to compare 👍 with 👍🏽.
    static func withoutSkinTone(_ emoji: String) -> String {
        String(String.UnicodeScalarView(emoji.unicodeScalars.filter { !(0x1F3FB...0x1F3FF).contains($0.value) }))
    }

    func matches(_ element: AXUIElement) -> Bool {
        let found: Bool
        if let id { found = (AXHelpers.attribute(element, kAXIdentifierAttribute) as? String) == id }
        else if let label { found = (AXHelpers.attribute(element, kAXDescriptionAttribute) as? String)?.hasPrefix(label) == true }
        else if let title { found = AXHelpers.title(element)?.hasPrefix(title) == true }
        else if let titles { found = AXHelpers.title(element).map { name in titles.contains { name.hasPrefix($0) } } == true }
        else if let emoji {
            let label = (AXHelpers.attribute(element, kAXDescriptionAttribute) as? String) ?? ""
            found = label.count == 1 && Self.withoutSkinTone(label) == Self.withoutSkinTone(emoji)
        }
        else { found = false }
        guard found, role == nil || (AXHelpers.attribute(element, kAXRoleAttribute) as? String) == role else { return false }
        // Text with the same words isn't the control: it must be something that can be pressed,
        // and offer the named action if one is wanted.
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let actions = names as? [String] else { return false }
        if let action { return actions.contains { $0.hasPrefix("Name:\(action)") } }
        return actions.contains(kAXPressAction as String)
    }
}

/// Something more a call app offers, such as adding people or sharing the screen, shown as a
/// button in the notch.
struct MeetingAction: Equatable, Identifiable {
    var id: String { title }
    let title: String
    let symbol: String
    /// The controls to press in turn, such as More and then Desk View.
    let steps: [CallControl]
    /// Ending the call goes back to the app that was in front; the other actions open
    /// something to finish in the call app, so it stays in front.
    var endsCall = false
    /// For something that stays on, like captions: what's in the call window while it's on,
    /// and the controls that turn it off.
    var onWhen: CallControl?
    var offSteps: [CallControl] = []
    /// When the sign that it's on shows only along with the app's controls (FaceTime's Stop for
    /// a share): the state is read while this control is there, and otherwise kept as it was.
    var knownWhen: CallControl?
    /// What the button says and shows while it's on, when that's an action of its own.
    var onTitle: String?
    var onSymbol: String?
    /// The same control in macOS's Audio and Video Controls panel (the camera in the menu bar
    /// during a call), which works with no call window and no pointer. The steps are used if
    /// the panel can't be.
    var panelControl: CallControl?
    /// Opens a sheet of about this size over the call window (FaceTime's Add People). The
    /// window is first moved to the middle of the screen at the sheet's size, so the sheet shows
    /// on its own, wherever the window was; once the sheet closes, the window goes back as it was.
    var sheetSize: CGSize?
    /// The steps open macOS's screen-sharing picker, where NotchShelf picks the whole screen
    /// straight away. A share started in the app itself is on once something is picked there.
    var opensSharingPicker = false
    /// The steps after the first answer something the press opens in the middle of the screen
    /// (Safari's "Allow to Share Screen"): it's done under a still picture of the screen, and
    /// your app is put back in front after.
    var answersPrompt = false
    /// Opens a row of the call's emoji in the notch instead of pressing anything; the one
    /// picked is sent (Meet's reactions).
    var picksReaction = false

    func title(on: Bool) -> String { on ? onTitle ?? title : title }
    func symbol(on: Bool) -> String { on ? onSymbol ?? symbol + ".fill" : symbol }
}

/// A call's reactions (Google Meet's emoji): the control that opens their bar in the call page,
/// and the emoji the app offers, shown until the page has shown its own.
struct MeetingReactions {
    let opener: CallControl
    let standard: [String]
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
    /// Buttons in the call page that mute and unmute (Google Meet's "Turn off microphone" and
    /// "Turn on microphone"): the one showing says whether the call is muted.
    var muteButtons: (mute: String, unmute: String)?
    var cameraButtons: (stop: String, start: String)?
    /// The call page's buttons work where its window is (behind other windows, in the Dock or
    /// hidden), so they're pressed without bringing it forward.
    var pressesInPlace = false
    /// What the call page shows only during a call (Meet's Leave call), so a lobby or a call
    /// that's over isn't shown as one.
    var inCallWhen: CallControl?
    /// System services that carry the app's call sound (their exact bundle IDs). Their use of
    /// the mic counts as the app's call only while the app is open.
    var services: [String] = []
    /// A switch in the call window that turns the camera on and off, for apps with no menu
    /// item or shortcut for it.
    var cameraSwitch: CallControl?
    /// What shows the call window's controls when they're hidden.
    var revealControls: CallControl?
    /// The camera switch in macOS's Audio and Video Controls panel, used before the call window.
    var panelCamera: CallControl?
    /// More of what the call window offers, shown as buttons in the notch.
    var actions: [MeetingAction] = []
    /// The call's reactions, sent from the notch: see `MeetingReactions`.
    var reactions: MeetingReactions?

    var canMute: Bool { mute != nil || muteMenu != nil || muteButtons != nil }
    var canSwitchCamera: Bool { camera != nil || cameraMenu != nil || cameraSwitch != nil || cameraButtons != nil }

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
        // FaceTime's Video menu has Mute (⇧⌘M). The camera switch and the More menu are in the
        // call window, which shows them only while it's in front. Its calls' sound runs in
        // avconferenced, not in FaceTime itself.
        MeetingApp(name: "FaceTime", bundlePrefixes: ["com.apple.FaceTime"],
                   mute: KeyCombo(key: kVK_ANSI_M, flags: cmdShift, display: "⌘⇧M"), camera: nil,
                   muteMenu: ("Mute", "Unmute"), services: ["com.apple.avconferenced"],
                   cameraSwitch: CallControl(id: "toggleVideoButton"),
                   revealControls: CallControl(id: "ParticipantGridView"),
                   panelCamera: CallControl(id: "facetime-video-device-toggle", role: "AXCheckBox"),
                   actions: [
                       MeetingAction(title: "Add People", symbol: "person.badge.plus",
                                     steps: [CallControl(id: "More"), CallControl(label: "Add People")],
                                     panelControl: CallControl(label: "Add"), sheetSize: CGSize(width: 580, height: 640)),
                       MeetingAction(title: "Desk View", symbol: "rectangle.on.rectangle.angled",
                                     steps: [CallControl(id: "More"), CallControl(label: "Desk View")],
                                     panelControl: CallControl(label: "Desk View")),
                       MeetingAction(title: "Captions", symbol: "captions.bubble",
                                     steps: [CallControl(id: "More"), CallControl(label: "Live Captions")],
                                     onWhen: CallControl(id: "CaptionsSourcePickerMenu"),
                                     offSteps: [CallControl(id: "More"), CallControl(label: "Live Captions", action: "Stop")]),
                       MeetingAction(title: "Share Screen", symbol: "rectangle.inset.filled.and.person.filled",
                                     steps: [CallControl(id: "More"), CallControl(label: "Screen Sharing"),
                                             CallControl(menuItem: "Share My Screen")],
                                     onWhen: CallControl(id: "stop"), offSteps: [CallControl(id: "stop")],
                                     knownWhen: CallControl(id: "More"), onTitle: "Stop Sharing",
                                     onSymbol: "rectangle.badge.xmark",
                                     panelControl: CallControl(id: "facetime-share-toggle", role: "AXCheckBox"),
                                     opensSharingPicker: true),
                       MeetingAction(title: "End", symbol: "phone.down.fill",
                                     steps: [CallControl(id: "leaveButton")], endsCall: true),
                   ]),
        MeetingApp(name: "Google Meet",
                   bundlePrefixes: ["com.google.Chrome", "com.apple.Safari", "com.apple.WebKit", "company.thebrowser",
                                    "com.microsoft.edgemac", "com.brave.Browser", "org.mozilla.firefox",
                                    "com.vivaldi.Vivaldi", "com.operasoftware.Opera"],
                   mute: KeyCombo(key: kVK_ANSI_D, flags: .maskCommand, display: "⌘D"),
                   camera: KeyCombo(key: kVK_ANSI_E, flags: .maskCommand, display: "⌘E"), inBrowser: true,
                   muteButtons: ("Turn off microphone", "Turn on microphone"),
                   cameraButtons: ("Turn off camera", "Turn on camera"),
                   pressesInPlace: true, inCallWhen: CallControl(label: "Leave call"),
                   actions: [
                       MeetingAction(title: "Raise Hand", symbol: "hand.raised",
                                     steps: [CallControl(label: "Raise hand")],
                                     onWhen: CallControl(label: "Lower hand"), offSteps: [CallControl(label: "Lower hand")],
                                     onTitle: "Lower Hand", onSymbol: "hand.raised.slash"),
                       MeetingAction(title: "Captions", symbol: "captions.bubble",
                                     steps: [CallControl(label: "Captions and translation"), CallControl(label: "Turn on captions")],
                                     onWhen: CallControl(label: "Turn off live captions"),
                                     offSteps: [CallControl(label: "Turn off live captions")]),
                       MeetingAction(title: "Share Screen", symbol: "rectangle.inset.filled.and.person.filled",
                                     // Safari words its prompt one way before Meet may record the screen and another after.
                                     steps: [CallControl(label: "Share screen"), CallControl(oneOf: ["Share Screen", "Allow to Share Screen"])],
                                     // While sharing, the button says so; its Stop is a button with a title only.
                                     onWhen: CallControl(label: "You are presenting"),
                                     offSteps: [CallControl(oneOf: ["Stop presenting", "Stop sharing"])],
                                     onTitle: "Stop Sharing", onSymbol: "rectangle.badge.xmark", answersPrompt: true),
                       MeetingAction(title: "React", symbol: "face.smiling",
                                     steps: [CallControl(label: "Send a reaction", role: "AXCheckBox")], picksReaction: true),
                       MeetingAction(title: "Leave", symbol: "phone.down.fill",
                                     steps: [CallControl(label: "Leave call")], endsCall: true),
                   ],
                   // The switch, not the bar of emoji it opens, which has the same name.
                   reactions: MeetingReactions(opener: CallControl(label: "Send a reaction", role: "AXCheckBox"),
                                               standard: ["💖", "👍", "🎉", "👏", "😂", "😮", "😢", "🤔", "👎"])),
    ]

    static func matching(bundleID: String) -> MeetingApp? {
        catalogue.first { app in app.bundlePrefixes.contains { bundleID.hasPrefix($0) } || app.services.contains(bundleID) }
    }
}

/// Which processes are using a microphone, from Core Audio. Nothing is recorded.
enum MicrophoneUsers {
    struct User: Equatable {
        var pid: pid_t
        var bundleID: String
    }

    /// Core Audio's object for each process that has used sound.
    static func processObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &objects) == noErr
        else { return [] }
        return objects
    }

    static func current() -> [User] {
        processObjects().compactMap { object in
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

/// Whether a camera is running, from Core Media. When a call turns its camera off, the camera
/// stops, so this is the call's camera state for every app. Nothing is captured.
enum CameraUse {
    static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    static func devices() -> [CMIOObjectID] {
        var address = address(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &devices) == noErr
        else { return [] }
        return devices
    }

    static func isRunning(_ device: CMIOObjectID) -> Bool {
        var address = address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        var value: UInt32 = 0
        var used: UInt32 = 0
        return CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr
            && value != 0
    }

    /// Nil when the Mac has no camera.
    static var isAnyCameraRunning: Bool? {
        let all = devices()
        return all.isEmpty ? nil : all.contains(where: isRunning)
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

    /// Whether a menu item has a tick beside it.
    static func isTicked(_ item: AXUIElement) -> Bool {
        !((attribute(item, kAXMenuItemMarkCharAttribute) as? String) ?? "").isEmpty
    }

    static func windows(pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return (attribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    static func isMinimized(_ window: AXUIElement) -> Bool {
        (attribute(window, kAXMinimizedAttribute) as? Bool) == true
    }

    /// Makes the window the one that takes typing. An app can be in front with none, and some
    /// (FaceTime) then hide their controls and refuse to minimise.
    static func makeKey(_ window: AXUIElement) {
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    /// Brings the window back from the Dock, or sends it there.
    static func setMinimized(_ window: AXUIElement, _ minimized: Bool) {
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, minimized ? kCFBooleanTrue : kCFBooleanFalse)
    }

    /// Sends the window to the Dock. Some apps, FaceTime among them, only allow it while the
    /// window is in front and ignore the attribute, so the window's minimise button and then
    /// the Window menu are the fallbacks. Call it with the app in front.
    @discardableResult
    static func minimize(_ window: AXUIElement, pid: pid_t) async -> Bool {
        func wait() async -> Bool {
            for _ in 0..<10 where !isMinimized(window) { try? await Task.sleep(nanoseconds: 30_000_000) }
            return isMinimized(window)
        }
        setMinimized(window, true)
        if await wait() { return true }
        makeKey(window)
        try? await Task.sleep(nanoseconds: 60_000_000)
        if let button = attribute(window, kAXMinimizeButtonAttribute), CFGetTypeID(button as CFTypeRef) == AXUIElementGetTypeID(),
           (attribute(button as! AXUIElement, kAXEnabledAttribute) as? Bool) != false {
            AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
            if await wait() { return true }
        }
        if let item = menuItem(pid: pid, titles: ["Minimise", "Minimize"]),
           (attribute(item, kAXEnabledAttribute) as? Bool) != false {
            AXUIElementPerformAction(item, kAXPressAction as CFString)
            return await wait()
        }
        return false
    }

    /// Presses the element, or calls the named action the control asks for. Named actions
    /// come as "Name:Stop" followed by details.
    @discardableResult
    static func perform(_ control: CallControl, on element: AXUIElement) -> Bool {
        guard let wanted = control.action else {
            return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success,
              let action = (names as? [String])?.first(where: { $0.hasPrefix("Name:\(wanted)") }) else { return false }
        return AXUIElementPerformAction(element, action as CFString) == .success
    }

    /// Closes any popover or menu left open in the app, such as the menu a pop-up button opens.
    /// An open menu would hold up every other press in the app.
    static func closePopovers(in pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var open: [AXUIElement] = []
        func search(_ element: AXUIElement, depth: Int) {
            let role = attribute(element, kAXRoleAttribute) as? String
            if role == "AXMenu" || role == "AXPopover" {
                open.append(element)
                if role == "AXMenu" { return }
            }
            guard depth < 30, role != "AXMenuBar" else { return }
            for child in children(element) { search(child, depth: depth + 1) }
        }
        for root in children(app) { search(root, depth: 0) }
        // Innermost first: a menu opened from inside a popover closes before the popover.
        for element in open.reversed() { AXUIElementPerformAction(element, kAXCancelAction as CFString) }
    }

    /// The first element under `root` that the control matches.
    static func find(_ control: CallControl, under root: AXUIElement) -> AXUIElement? {
        func search(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            if control.matches(element) { return element }
            guard depth < 40 else { return nil }
            for child in children(element) {
                if let found = search(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return search(root, depth: 0)
    }

    /// The labels of the buttons and switches in the web page a window shows, read in one pass.
    /// Empty when the window shows no page the browser lets others read.
    static func pageLabels(in window: AXUIElement) -> [String] {
        var labels: [String] = []
        let names = [kAXRoleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute] as CFArray
        func walk(_ element: AXUIElement, depth: Int, inPage: Bool) {
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names, [], &values) == .success,
                  let list = values as? [Any], list.count == 3 else { return }
            let role = list[0] as? String
            if inPage, let role, ["AXButton", "AXCheckBox", "AXPopUpButton"].contains(role),
               let label = list[1] as? String, !label.isEmpty {
                labels.append(label)
            }
            guard depth < 40, role != "AXMenuBar" else { return }
            let page = inPage || role == "AXWebArea"
            for child in (list[2] as? [AXUIElement]) ?? [] { walk(child, depth: depth + 1, inPage: page) }
        }
        walk(window, depth: 0, inPage: false)
        return labels
    }

    /// The first element in the app's windows (and their popovers) that the control matches.
    static func find(_ control: CallControl, in pid: pid_t) -> AXUIElement? {
        func search(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            if control.matches(element) { return element }
            guard depth < 30 else { return nil }
            for child in children(element) {
                if let found = search(child, depth: depth + 1) { return found }
            }
            return nil
        }
        // The windows, and any menu open on its own (one a pop-up button opened).
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let menus = children(app).filter { (attribute($0, kAXRoleAttribute) as? String) == "AXMenu" }
        for root in windows(pid: pid) + menus {
            if let found = search(root, depth: 0) { return found }
        }
        return nil
    }

    /// Where the element is on screen, in the same coordinates the pointer uses.
    static func frame(_ element: AXUIElement) -> CGRect? {
        var frame = CGRect.zero
        guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute),
              AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &frame.size), frame.width > 0, frame.height > 0 else { return nil }
        return frame
    }

    /// Moves and sizes a window, in the Dock or hidden too. The position goes first, so the
    /// new size isn't cut short by the bottom of the screen, and again after, in case the size
    /// moved it.
    static func setFrame(_ window: AXUIElement, _ frame: CGRect) {
        var origin = frame.origin
        var size = frame.size
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
    }

    /// A sheet open over the window.
    static func sheet(in window: AXUIElement) -> AXUIElement? {
        children(window).first { (attribute($0, kAXRoleAttribute) as? String) == "AXSheet" }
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
        /// Known for apps whose menus show it.
        var muted: Bool?
        /// From the app's menu, else from whether a camera is running.
        var cameraOn: Bool?
    }

    @Published private(set) var call: Call?
    /// The call app's extras that are on now, such as captions.
    @Published private(set) var activeActions: Set<String> = []
    private var expectedActions: (value: Set<String>, until: Date)?
    /// For snapshots: shows a made-up call.
    func debugShow(_ call: Call?) { self.call = call }
    private var timer: Timer?
    /// While no call is found: looks again every two seconds, in case a call began without
    /// Core Audio saying so (a call app that already had the mic open, say).
    private var lookoutTimer: Timer?
    private var appObservers: [NSObjectProtocol] = []
    /// For the self-test: as if no call were going on, until set back.
    var debugIgnoreCalls = false
    /// Whether the tool is looking out for a call that hasn't been found yet.
    var isLookingOut: Bool { lookoutTimer != nil }
    private var listener: AudioObjectPropertyListenerBlock?
    private var listenedDevice: AudioObjectID?
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var cameraListeners: [CMIOObjectID: CMIOObjectPropertyListenerBlock] = [:]
    /// What a press changes the state to. The button shows it at once and keeps it until the
    /// app agrees, or for two seconds.
    private var expectedMuted: (value: Bool, until: Date)?
    private var expectedCamera: (value: Bool, until: Date)?
    /// Checks the app's state ten times a second for a few seconds after a press.
    private var confirmTimer: Timer?
    /// How many times the list of apps using the mic was checked, for the self-test.
    private(set) var refreshCount = 0
    private let settings = AppSettings.shared

    init() {
        super.init(id: "meeting", title: "Meeting controls", symbol: "video.fill",
                   summary: "During a Zoom, Teams, Webex, Slack, Discord, FaceTime or Google Meet call, shows mute and camera buttons in the notch.")
    }

    override var permissions: [PermissionKind] { settings.meetingCoverPanel ? [.accessibility, .screenRecording] : [.accessibility] }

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
        watchCameras()
        watchApps()
        refresh()
    }

    override func stop() {
        unwatchMicrophone()
        unwatchCameras()
        unwatchApps()
        timer?.invalidate()
        timer = nil
        lookoutTimer?.invalidate()
        lookoutTimer = nil
        confirmTimer?.invalidate()
        confirmTimer = nil
        expectedMuted = nil
        expectedCamera = nil
        call = nil
        super.stop()
    }

    override func settingsChanged() { updateActivity() }

    // MARK: Watching

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// Core Audio says when any app starts or stops using a microphone; only then is the list
    /// of apps checked, and every few seconds during a call. Watching each app, not the
    /// default microphone, also catches a call on a headset or AirPods, and a call that starts
    /// while another app already has the mic open.
    private func watchMicrophone() {
        var address = Self.address(kAudioHardwarePropertyProcessObjectList)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.watchProcesses()
                self?.refresh()
            }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block) == noErr {
            processListListener = block
            watchProcesses()
            return
        }
        // Without per-app updates, the default microphone starting or stopping will do.
        guard let device = MicrophoneUsers.defaultInputDevice else { return }
        var deviceAddress = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        let deviceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        if AudioObjectAddPropertyListenerBlock(device, &deviceAddress, .main, deviceBlock) == noErr {
            listener = deviceBlock
            listenedDevice = device
        }
    }

    /// Listens to each app's "using a microphone" flag, adding apps as they appear.
    private func watchProcesses() {
        let objects = Set(MicrophoneUsers.processObjects())
        for (object, block) in processListeners where !objects.contains(object) {
            var address = Self.address(kAudioProcessPropertyIsRunningInput)
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
            processListeners[object] = nil
        }
        for object in objects where processListeners[object] == nil {
            var address = Self.address(kAudioProcessPropertyIsRunningInput)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                DispatchQueue.main.async { self?.refresh() }
            }
            if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
                processListeners[object] = block
            }
        }
    }

    /// Apps opening, quitting, coming forward or being unhidden, and the Mac waking, can each
    /// turn mic use into a call (FaceTime's call sound runs in a system service that counts
    /// only while FaceTime is open) without any change in who uses the mic: each is a reason to
    /// look again, at once and once more as the app finishes opening.
    private func watchApps() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                                          NSWorkspace.didActivateApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                                          NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification]
        for name in names {
            appObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        MainActor.assumeIsolated { self?.refresh() }
                    }
                }
            })
        }
    }

    private func unwatchApps() {
        appObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        appObservers = []
    }

    /// Core Media says the moment a camera starts or stops, so the camera button follows a
    /// call's camera however it was switched.
    private func watchCameras() {
        for device in CameraUse.devices() where cameraListeners[device] == nil {
            var address = CameraUse.address(kCMIODevicePropertyDeviceIsRunningSomewhere)
            let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
                DispatchQueue.main.async { self?.refresh() }
            }
            if CMIOObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr {
                cameraListeners[device] = block
            }
        }
    }

    private func unwatchCameras() {
        for (device, block) in cameraListeners {
            var address = CameraUse.address(kCMIODevicePropertyDeviceIsRunningSomewhere)
            CMIOObjectRemovePropertyListenerBlock(device, &address, .main, block)
        }
        cameraListeners = [:]
    }

    private func unwatchMicrophone() {
        if let processListListener {
            var address = Self.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, processListListener)
            self.processListListener = nil
        }
        for (object, block) in processListeners {
            var address = Self.address(kAudioProcessPropertyIsRunningInput)
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
        }
        processListeners = [:]
        if let device = listenedDevice, let listener {
            var address = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
            AudioObjectRemovePropertyListenerBlock(device, &address, .main, listener)
        }
        listener = nil
        listenedDevice = nil
    }

    func refresh() {
        guard isRunning else { return }
        refreshCount += 1
        let found = debugIgnoreCalls ? nil : Self.detect(users: MicrophoneUsers.current())
        if let found {
            lookoutTimer?.invalidate()
            lookoutTimer = nil
            if call == nil && found.app.panelCamera != nil { Task { await ScreenCover.prepare() } }
            var next = Call(app: found.app, pid: found.pid, started: call?.app == found.app ? call!.started : Date())
            let state = Self.menuState(of: found.app, pid: found.pid)
            let stale = found.app.pressesInPlace && Self.pageIsStale(pid: found.pid)
            if call?.app != found.app { unseen = [:] }
            next.muted = Self.settle(seen("mute", state.muted, stale: stale), &expectedMuted)
            next.cameraOn = Self.settle(seen("camera", state.cameraOn, stale: stale) ?? CameraUse.isAnyCameraRunning, &expectedCamera)
            if next != call { call = next }
            // A call page is read once, rather than searched for each control.
            let page = found.app.pressesInPlace && found.app.inBrowser ? Self.meetPage(pid: found.pid) : nil
            func shows(_ control: CallControl) -> Bool {
                if let page, let label = control.label { return page.labels.contains { $0.hasPrefix(label) } }
                return AXHelpers.find(control, in: found.pid) != nil
            }
            var active = Set<String>()
            for action in found.app.actions {
                guard let onWhen = action.onWhen else { continue }
                if let known = action.knownWhen, !shows(known) {
                    // The app isn't showing whether it's on right now: keep what was known.
                    if activeActions.contains(action.id) { active.insert(action.id) }
                } else if shows(onWhen) {
                    active.insert(action.id)
                }
                if unseen[action.id] != nil, let on = seen(action.id, active.contains(action.id), stale: stale) {
                    if on { active.insert(action.id) } else { active.remove(action.id) }
                }
            }
            if let wanted = expectedActions {
                if active == wanted.value || Date() > wanted.until { expectedActions = nil } else { active = wanted.value }
            }
            if active != activeActions { activeActions = active }
            if pickerWatch == nil, let sharing = found.app.actions.first(where: \.opensSharingPicker), SharingPicker.window() != nil {
                // A share being started in the call app itself.
                watchSharingPicker(for: sharing, pid: found.pid)
            }
            if timer == nil {
                // Once a second, to follow changes made in the call app itself.
                let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        } else {
            if call != nil { call = nil }
            unseen = [:]
            timer?.invalidate()
            timer = nil
            if lookoutTimer == nil {
                // Every two seconds until a call is found; a few Core Audio and window-list reads.
                let lookout = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        // Apps or cameras that appeared without a word are watched from now on.
                        if self.processListListener != nil { self.watchProcesses() }
                        self.watchCameras()
                        self.refresh()
                    }
                }
                lookout.tolerance = 0.5
                RunLoop.main.add(lookout, forMode: .common)
                lookoutTimer = lookout
            }
            expectedMuted = nil
            expectedCamera = nil
            expectedActions = nil
            if !activeActions.isEmpty { activeActions = [] }
        }
        updateActivity()
    }

    /// Presses the call page hasn't shown yet, with what it showed before each and when. A page
    /// in the Dock or hidden keeps showing the old state until it's on screen again.
    private var unseen: [String: (before: Bool, stale: Date)] = [:]

    /// Notes a press made in the call page; a second press before the page shows the first
    /// cancels it out.
    private func noteUnseen(_ key: String, before: Bool?) {
        guard let before else { return }
        unseen[key] = unseen[key] == nil ? (before, Date()) : nil
    }

    /// What to show: the page's state, turned by a press it hasn't shown yet. Once the page
    /// shows something new, or has been on screen for a few seconds since (it rebuilds what it
    /// shows when it comes back), it's believed.
    private func seen(_ key: String, _ actual: Bool?, stale: Bool) -> Bool? {
        guard let press = unseen[key] else { return actual }
        if stale { unseen[key]?.stale = Date() }
        guard let actual else { return !press.before }
        if actual != press.before || (!stale && Date().timeIntervalSince(press.stale) > 4) {
            unseen[key] = nil
            return actual
        }
        return !actual
    }

    /// The state to show: what the app says, unless a press is still on its way to it.
    static func settle(_ actual: Bool?, _ expected: inout (value: Bool, until: Date)?) -> Bool? {
        guard let wanted = expected else { return actual }
        if actual == wanted.value || Date() > wanted.until {
            expected = nil
            return actual
        }
        return wanted.value
    }

    /// Shows the pressed state at once, then checks ten times a second until the app agrees.
    private func expect(muted: Bool? = nil, cameraOn: Bool? = nil) {
        guard var next = call else { return }
        if let muted {
            expectedMuted = (muted, Date().addingTimeInterval(2))
            next.muted = muted
        }
        if let cameraOn {
            expectedCamera = (cameraOn, Date().addingTimeInterval(2.5))
            next.cameraOn = cameraOn
        }
        call = next
        updateActivity()
        confirmTimer?.invalidate()
        let started = Date()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.refresh()
                let waiting = self.expectedMuted != nil || self.expectedCamera != nil || self.expectedActions != nil
                if !waiting || Date().timeIntervalSince(started) > 3 { timer.invalidate() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        confirmTimer = timer
    }

    /// Whether the call is muted and the camera is on, for apps whose menus say so.
    static func menuState(of app: MeetingApp, pid: pid_t) -> (muted: Bool?, cameraOn: Bool?) {
        var muted: Bool?
        var cameraOn: Bool?
        if let menu = app.muteMenu {
            if AXHelpers.menuItem(pid: pid, titles: [menu.unmute]) != nil { muted = true }
            // Some apps keep the item's name and tick it instead.
            else if let item = AXHelpers.menuItem(pid: pid, titles: [menu.mute]) { muted = AXHelpers.isTicked(item) }
        }
        if let menu = app.cameraMenu {
            if AXHelpers.menuItem(pid: pid, titles: [menu.stop]) != nil { cameraOn = true }
            else if AXHelpers.menuItem(pid: pid, titles: [menu.start]) != nil { cameraOn = false }
        }
        if app.muteButtons != nil || app.cameraButtons != nil, app.inBrowser, let page = meetPage(pid: pid) {
            func shows(_ label: String) -> Bool { page.labels.contains { $0.hasPrefix(label) } }
            if let buttons = app.muteButtons {
                if shows(buttons.unmute) { muted = true } else if shows(buttons.mute) { muted = false }
            }
            if let buttons = app.cameraButtons {
                if shows(buttons.start) { cameraOn = false } else if shows(buttons.stop) { cameraOn = true }
            }
        }
        return (muted, cameraOn)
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
            if owner == nil && app.services.contains(user.bundleID) { continue }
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

    static func meetWindow(pid: pid_t) -> AXUIElement? { meetPage(pid: pid)?.window }

    /// The browser window showing a Google Meet call, and the labels of the buttons in its page.
    /// Its title says Meet, and its page, when the browser lets it be read, shows Leave call: a
    /// lobby or a call that's over isn't a call.
    static func meetPage(pid: pid_t) -> (window: AXUIElement, labels: [String])? {
        if let last = lastPage, last.pid == pid, Date().timeIntervalSince(last.at) < 0.1 { return last.page }
        let sign = MeetingApp.catalogue.first { $0.inBrowser }?.inCallWhen?.label
        var page: (window: AXUIElement, labels: [String])?
        for window in AXHelpers.windows(pid: pid) {
            let title = AXHelpers.title(window) ?? ""
            guard title.hasPrefix("Meet") || title.contains("Google Meet") else { continue }
            let labels = AXHelpers.pageLabels(in: window)
            // A page that can't be read (another browser, or the screen locked): the title will do.
            if labels.isEmpty || sign == nil || labels.contains(where: { $0.hasPrefix(sign!) }) {
                page = (window, labels)
                break
            }
        }
        lastPage = (pid, Date(), page)
        return page
    }

    private static var lastPage: (pid: pid_t, at: Date, page: (window: AXUIElement, labels: [String])?)?

    /// Whether macOS has told the browser it may not record the screen ("Screen Recording access
    /// for Google Meet is turned off"), in an alert offering to open System Settings.
    static func needsPermission(pid: pid_t) -> Bool {
        AXHelpers.windows(pid: pid).contains { window in
            (AXHelpers.attribute(window, kAXSubroleAttribute) as? String) == "AXDialog" && !AXHelpers.isMinimized(window)
                && AXHelpers.find(CallControl(menuItem: "Open System Settings"), under: window) != nil
        }
    }

    /// Whether the browser shows a prompt of its own (Safari's "Allow to Share Screen").
    static func promptIsOpen(pid: pid_t) -> Bool {
        // A window in the Dock calls itself a dialog too.
        AXHelpers.windows(pid: pid).contains {
            (AXHelpers.attribute($0, kAXSubroleAttribute) as? String) == "AXDialog" && !AXHelpers.isMinimized($0)
        }
    }

    /// Whether the call page can't show changes right now: a page whose window is in the Dock
    /// or whose app is hidden keeps showing what it showed before, though its buttons still work.
    static func pageIsStale(pid: pid_t) -> Bool {
        if NSRunningApplication(processIdentifier: pid)?.isHidden == true { return true }
        return meetWindow(pid: pid).map(AXHelpers.isMinimized) ?? false
    }

    /// Presses the steps in the call page where its window is, without bringing it forward.
    /// A page in the Dock or hidden still takes presses, but shows nothing new until it's on
    /// screen. Meet keeps a menu's items in its page once the menu has been opened, so the last
    /// step is pressed straight away when it's there. When it isn't, the window comes out for a
    /// moment, behind your windows and under a still picture of the screen, and goes back.
    /// `until` is what to wait for before it goes back.
    /// The OK of Google Meet's own "Meet needs permission to screen share", shown when macOS's
    /// picker closes with nothing picked; the call's buttons are hidden until it's pressed.
    static func shareRefusal(pid: pid_t) -> AXUIElement? {
        // While it's up, the page has no call buttons: the whole page is read only then.
        guard let window = meetWindow(pid: pid), AXHelpers.pageLabels(in: window).count < 3 else { return nil }
        var refused = false
        var ok: AXUIElement?
        func walk(_ element: AXUIElement, depth: Int) {
            let role = AXHelpers.attribute(element, kAXRoleAttribute) as? String
            if role == "AXStaticText" {
                let text = [kAXValueAttribute, kAXDescriptionAttribute].compactMap { AXHelpers.attribute(element, $0) as? String }.joined()
                if text.contains("permission to screen share") { refused = true }
            }
            if role == "AXButton", ok == nil, AXHelpers.title(element) == "OK" { ok = element }
            guard depth < 40 else { return }
            for child in AXHelpers.children(element) { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return refused ? ok : nil
    }

    /// A control in a prompt of the browser's own (Safari's "Share Screen"), in a window of its own.
    static func inPrompt(_ control: CallControl, pid: pid_t) -> AXUIElement? {
        for dialog in AXHelpers.windows(pid: pid) where (AXHelpers.attribute(dialog, kAXSubroleAttribute) as? String) == "AXDialog"
            && !AXHelpers.isMinimized(dialog) {
            if let found = AXHelpers.find(control, under: dialog) { return found }
        }
        return nil
    }

    static func pressInPlace(_ steps: [CallControl], pid: pid_t, until done: CallControl? = nil, inPage: Bool = true,
                             closingAfter: Bool = false) async -> Bool {
        guard AXIsProcessTrusted(), let first = meetWindow(pid: pid), let last = steps.last,
              let running = NSRunningApplication(processIdentifier: pid) else { return false }
        // Looked up afresh each time: the window's element can change on its way to the Dock and back.
        var window: AXUIElement { lastPage = nil; return meetWindow(pid: pid) ?? first }
        func inPrompt(_ control: CallControl) -> AXUIElement? { Self.inPrompt(control, pid: pid) }
        func find(_ control: CallControl) -> AXUIElement? {
            AXHelpers.find(control, under: window) ?? inPrompt(control)
        }
        // A step after the first that answers the browser's own prompt is only looked for there:
        // searching a busy call page as well can take most of a second each time.
        func find(step index: Int) -> AXUIElement? {
            !inPage && index > 0 ? inPrompt(steps[index]) : find(steps[index])
        }
        let minimised = AXHelpers.isMinimized(first)
        let hidden = running.isHidden
        // Later steps in a prompt of the browser's own don't need the page on screen.
        let showing = inPage && steps.count > 1 && (minimised || hidden) && (debugBringOut || find(last) == nil)
        let front = NSWorkspace.shared.frontmostApplication
        var cover: ScreenCover?
        if showing {
            cover = await ScreenCover.show(over: NSScreen.screens.first.map { CGRect(origin: .zero, size: $0.frame.size) } ?? .zero)
            if hidden { running.unhide() }
            if minimised { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            // Out of the Dock takes about 0.6 s; the page catches up as it lands.
            for _ in 0..<50 where AXHelpers.isMinimized(window) || running.isHidden {
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        var pressed = true
        var opened = false
        for (index, step) in steps.enumerated() {
            // The next step already there (a menu Meet keeps in its page): go straight to it.
            if index + 1 < steps.count, !(showing && debugBringOut && index == 0), find(step: index + 1) != nil { continue }
            let looking = Date()
            var element = find(step: index)
            // A prompt can take a few seconds to come up on a busy Mac.
            let deadline = looking.addingTimeInterval(index == 0 ? 0.3 : inPage ? 2 : 6)
            while element == nil && Date() < deadline {
                try? await Task.sleep(nanoseconds: 30_000_000)
                element = find(step: index)
            }
            guard let element, AXHelpers.perform(step, on: element) else {
                meetingLog.info("step \(index + 1) of \(steps.count) not found or not pressed after \(Date().timeIntervalSince(looking), format: .fixed(precision: 2)) s")
                pressed = false
                break
            }
            meetingLog.info("step \(index + 1) of \(steps.count) pressed after \(Date().timeIntervalSince(looking), format: .fixed(precision: 2)) s")
            if index == 0 && steps.count > 1 { opened = true }
        }
        // What the first step opened (Meet's bar of reactions) is closed again, as it was.
        if pressed, closingAfter, opened, let opener = find(step: 0) {
            AXHelpers.perform(steps[0], on: opener)
        }
        if showing {
            if pressed, let done {
                for _ in 0..<50 where find(done) == nil { try? await Task.sleep(nanoseconds: 30_000_000) }
            }
            // Back as it was. The trip to the Dock takes about 0.6 s; asked again if it didn't go.
            for attempt in 0..<70 {
                if (!minimised || AXHelpers.isMinimized(window)) && (!hidden || running.isHidden) { break }
                if attempt % 35 == 0 {
                    if minimised { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
                    if hidden { running.hide() }
                }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            // The window coming out can bring its app forward: your app goes back in front.
            if let front, front.processIdentifier != pid {
                for _ in 0..<3 where NSWorkspace.shared.frontmostApplication?.processIdentifier != front.processIdentifier {
                    activate(front.processIdentifier)
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
            cover?.removeNow()
        }
        return pressed
    }

    /// Testing: brings the window out for a menu even when its items are in the page already,
    /// as they aren't before the menu has been opened in a call.
    static var debugBringOut = false

    // MARK: Controls

    // MARK: Reactions

    /// The emoji the call offers, in its order: those in its page once its bar of reactions has
    /// been opened in the call (Meet keeps them there after), else the app's usual set.
    func reactionChoices() -> [String] {
        guard let call, let reactions = call.app.reactions else { return [] }
        var seen = Set<String>()
        let shown = (Self.meetPage(pid: call.pid)?.labels ?? []).compactMap(Self.reactionEmoji).filter { seen.insert($0).inserted }
        return shown.count >= 3 ? shown : reactions.standard
    }

    /// The emoji a button's label starts with, when it's a reaction's.
    static func reactionEmoji(_ label: String) -> String? {
        guard let first = label.first, let scalar = first.unicodeScalars.first,
              scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && first.unicodeScalars.count > 1) else { return nil }
        return String(first)
    }

    /// Sends a reaction in the call page, wherever its window is, without bringing it forward;
    /// the bar of reactions is closed again if it was opened for it.
    func react(_ emoji: String) {
        guard let call, let reactions = call.app.reactions else { return }
        lastReaction = nil
        Task {
            self.lastRoute = "page"
            let sent = await Self.pressInPlace([reactions.opener, CallControl(emoji: emoji)], pid: call.pid, closingAfter: true)
            meetingLog.info("reaction \(sent ? "sent" : "not sent", privacy: .public)")
            self.lastReaction = sent
        }
    }

    /// Whether the last reaction was sent, once it's done.
    private(set) var lastReaction: Bool?

    func toggleMute() {
        guard let call else { return }
        if let buttons = call.app.muteButtons, let page = Self.meetPage(pid: call.pid),
           let element = AXHelpers.find(CallControl(label: buttons.mute), under: page.window)
               ?? AXHelpers.find(CallControl(label: buttons.unmute), under: page.window) {
            // Pressed in the page, wherever its window is.
            let wasMuted = (AXHelpers.attribute(element, kAXDescriptionAttribute) as? String)?.hasPrefix(buttons.unmute)
            guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else { return }
            lastRoute = "page"
            noteUnseen("mute", before: wasMuted)
        } else if let menu = call.app.muteMenu,
           let item = AXHelpers.menuItem(pid: call.pid, titles: [menu.mute, menu.unmute]),
           AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
            // Pressed in the menu, wherever the app's window is.
        } else if let combo = call.app.mute {
            lastRoute = "keys"
            Task { await Self.send(combo, to: call.pid, window: call.app.inBrowser ? Self.meetWindow(pid: call.pid) : nil) }
        } else {
            return
        }
        expect(muted: call.muted.map { !$0 })
    }

    func toggleCamera() {
        guard let call else { return }
        if let buttons = call.app.cameraButtons, let page = Self.meetPage(pid: call.pid),
           let element = AXHelpers.find(CallControl(label: buttons.stop), under: page.window)
               ?? AXHelpers.find(CallControl(label: buttons.start), under: page.window) {
            let wasOn = (AXHelpers.attribute(element, kAXDescriptionAttribute) as? String)?.hasPrefix(buttons.stop)
            guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else { return }
            lastRoute = "page"
            noteUnseen("camera", before: wasOn)
        } else if let menu = call.app.cameraMenu,
           let item = AXHelpers.menuItem(pid: call.pid, titles: [menu.start, menu.stop]) {
            AXUIElementPerformAction(item, kAXPressAction as CFString)
        } else if let control = call.app.cameraSwitch {
            let panel = call.app.panelCamera
            Task {
                if let panel, await CallPanel.press(panel) { return }
                await Self.press([control], in: call.pid, reveal: call.app.revealControls, returnFocus: true)
            }
        } else if let combo = call.app.camera {
            lastRoute = "keys"
            Task { await Self.send(combo, to: call.pid, window: call.app.inBrowser ? Self.meetWindow(pid: call.pid) : nil) }
        } else {
            return
        }
        expect(cameraOn: call.cameraOn.map { !$0 })
    }

    /// Adds people, shares the screen and so on: in macOS's Audio and Video Controls panel
    /// where the button is there, else in the call app's own window. Something
    /// that's on, like captions, is turned off instead, without leaving the app in front.
    func perform(_ action: MeetingAction) {
        // React only opens the emoji in the notch; sending one is `react`.
        guard let call, !action.picksReaction else { return }
        if let size = action.sheetSize {
            Task { await presentSheet(action, size: size, call: call) }
            return
        }
        let turningOff = action.onWhen != nil && activeActions.contains(action.id)
        let sharing = action.opensSharingPicker && !turningOff
        if action.onWhen != nil {
            var next = activeActions
            if turningOff { next.remove(action.id) } else { next.insert(action.id) }
            // A share takes a moment longer: macOS's picker comes first.
            expectedActions = (next, Date().addingTimeInterval(sharing || (action.answersPrompt && !turningOff) ? 5 : 3))
            activeActions = next
            expect()
        }
        if call.app.pressesInPlace && !action.opensSharingPicker {
            let steps = turningOff ? action.offSteps : action.steps
            let wasOn = action.onWhen.map { onWhen in
                Self.meetPage(pid: call.pid)?.labels.contains { $0.hasPrefix(onWhen.label ?? "\u{0}") } ?? false
            }
            let prompting = action.answersPrompt && !turningOff
            Task {
                self.lastRoute = "page"
                let front = NSWorkspace.shared.frontmostApplication
                // The browser's prompt opens in the middle of the screen and brings the browser
                // forward: it's answered under a picture of the screen, and your app comes back.
                // A slow prompt and picker can take a few seconds between them.
                let cover = prompting
                    ? await ScreenCover.show(over: NSScreen.screens.first.map { CGRect(origin: .zero, size: $0.frame.size) } ?? .zero, atMost: 8)
                    : nil
                let began = Date()
                meetingLog.info("\(action.title, privacy: .public)\(turningOff ? " off" : "", privacy: .public): front \(front?.bundleIdentifier ?? "-", privacy: .public), cover \(cover != nil)")
                var pressed = await Self.pressInPlace(steps, pid: call.pid, until: turningOff ? nil : action.onWhen, inPage: !prompting)
                meetingLog.info("steps \(pressed ? "pressed" : "failed", privacy: .public) after \(Date().timeIntervalSince(began), format: .fixed(precision: 2)) s")
                if prompting {
                    // After the browser's prompt, macOS's own sharing picker opens, where the
                    // whole screen is picked, or macOS says the browser may not record the screen.
                    var shared = false
                    if pressed {
                        var deadline = Date().addingTimeInterval(5)
                        var pressedAt = Date()
                        var sawPicker = false
                        while Date() < deadline, !Self.needsPermission(pid: call.pid) {
                            if SharingPicker.window() != nil {
                                sawPicker = true
                                meetingLog.info("macOS's picker open after \(Date().timeIntervalSince(began), format: .fixed(precision: 2)) s")
                                shared = await SharingPicker.shareEntireScreen()
                                meetingLog.info("picker \(shared ? "took the whole screen" : "didn't take it", privacy: .public) after \(Date().timeIntervalSince(began), format: .fixed(precision: 2)) s")
                                break
                            }
                            if let onWhen = action.onWhen, Self.meetPage(pid: call.pid)?.labels.contains(where: { $0.hasPrefix(onWhen.label ?? "\u{0}") }) == true {
                                shared = true
                                break
                            }
                            // Safari's prompt can miss a press that comes as it appears, most of
                            // all with your app in front: pressed again while it's still up.
                            if let answer = action.steps.last, Date().timeIntervalSince(pressedAt) > 0.5,
                               let button = Self.inPrompt(answer, pid: call.pid) {
                                AXHelpers.perform(answer, on: button)
                                pressedAt = Date()
                                deadline = min(began.addingTimeInterval(6.5), max(deadline, pressedAt.addingTimeInterval(3)))
                                meetingLog.info("Safari's prompt pressed again after \(Date().timeIntervalSince(began), format: .fixed(precision: 2)) s")
                            }
                            try? await Task.sleep(nanoseconds: 30_000_000)
                        }
                        // A picker that wouldn't take the choice is closed, sharing nothing.
                        if !shared, let picker = SharingPicker.window(), let cancel = SharingPicker.cancelButton(in: picker) {
                            AXUIElementPerformAction(cancel, kAXPressAction as CFString)
                        }
                        // Meet then says it needs permission, hiding the call's buttons: closed.
                        if !shared && sawPicker {
                            for _ in 0..<20 {
                                if let ok = Self.shareRefusal(pid: call.pid) {
                                    AXUIElementPerformAction(ok, kAXPressAction as CFString)
                                    meetingLog.info("Meet's message about permission closed")
                                    break
                                }
                                try? await Task.sleep(nanoseconds: 100_000_000)
                            }
                        }
                    }
                    meetingLog.info("share \(shared ? "on" : "not on", privacy: .public), permission alert \(Self.needsPermission(pid: call.pid)), front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-", privacy: .public)")
                    if Self.needsPermission(pid: call.pid) {
                        // macOS won't let the browser record the screen: its message is left in
                        // front for you to read, and nothing is shared.
                        cover?.removeNow()
                    } else {
                        if shared { await cover?.remove() } else { cover?.removeNow() }
                        // The prompt brings the browser forward, and the picker leaves Control
                        // Centre in front: your app goes back in front.
                        if let front, front.processIdentifier != call.pid {
                            for _ in 0..<3 where NSWorkspace.shared.frontmostApplication?.processIdentifier != front.processIdentifier {
                                Self.activate(front.processIdentifier)
                                try? await Task.sleep(nanoseconds: 120_000_000)
                            }
                        }
                        await CallPanel.giveFocusBack(to: front)
                    }
                    pressed = shared
                }
                // One press in a page that may not show it yet; more than one brought it on screen.
                if pressed, steps.count == 1, action.onWhen != nil { self.noteUnseen(action.id, before: wasOn) }
                if !pressed, action.onWhen != nil {
                    self.expectedActions = nil
                    if turningOff { self.activeActions.insert(action.id) } else { self.activeActions.remove(action.id) }
                }
                if action.endsCall { self.refresh() }
            }
            return
        }
        Task {
            var pressed: Bool
            let front = NSWorkspace.shared.frontmostApplication
            // The sharing picker opens in the middle of the screen, so a share covers it all.
            let cover = sharing && action.panelControl != nil && CallPanel.menuExtra() != nil
                ? await ScreenCover.show(over: NSScreen.screens.first.map { CGRect(origin: .zero, size: $0.frame.size) } ?? .zero)
                : nil
            if let panel = action.panelControl, await CallPanel.press(panel, restoreFocus: !sharing, cover: cover == nil) {
                // Pressed in macOS's own panel: no call window, no pointer.
                self.lastRoute = "panel"
                pressed = sharing ? await SharingPicker.shareEntireScreen() : true
                if sharing && pressed { await cover?.remove() } else { cover?.removeNow() }
                if sharing { await CallPanel.giveFocusBack(to: front) }
            } else {
                cover?.removeNow()
                self.lastRoute = "window"
                // Sharing picks the whole screen in the picker and then puts everything back as
                // it was, so you stay in your app while your screen is shared.
                pressed = await Self.press(turningOff ? action.offSteps : action.steps, in: call.pid,
                                           reveal: call.app.revealControls,
                                           returnFocus: action.endsCall || turningOff || sharing,
                                           finish: sharing ? { await SharingPicker.shareEntireScreen() } : nil)
            }
            if turningOff { AXHelpers.closePopovers(in: call.pid) }
            if action.endsCall { self.refresh() }
            if sharing && !pressed {
                self.expectedActions = nil
                self.activeActions.remove(action.id)
                // The picker is still open if the whole screen couldn't be picked: what you
                // pick there yourself shows here.
                if SharingPicker.window() != nil { self.watchSharingPicker(for: action, pid: call.pid) }
            }
        }
    }

    private var pickerWatch: Task<Void, Never>?
    private var sheetWatch: Task<Void, Never>?

    /// Opens the action's sheet (Add People) on its own in the middle of the screen: the call
    /// window is moved there at the sheet's size first, even from the Dock or hidden, so nothing
    /// but the sheet shows. Once the sheet closes, the window goes back where it was, as it was.
    private func presentSheet(_ action: MeetingAction, size: CGSize, call: Call) async {
        let pid = call.pid
        guard AXIsProcessTrusted(), let window = AXHelpers.windows(pid: pid).first, let original = AXHelpers.frame(window) else { return }
        if sheetWatch != nil, AXHelpers.sheet(in: window) != nil {
            // Already open: bring it back to the front.
            Self.activate(pid)
            return
        }
        // As things are now, before macOS's panel brings the app forward.
        let previous = Self.frontApp(other: pid)
        let wasHidden = NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
        let reveal = call.app.revealControls
        func putBack(_ shown: Shown?) async {
            for window in shown?.minimized ?? [] { await Self.minimize(window, pid: pid, reveal: reveal) }
            AXHelpers.setFrame(window, original)
            if let previous { Self.activate(previous.processIdentifier) }
            if wasHidden { NSRunningApplication(processIdentifier: pid)?.hide() }
        }
        let screen = NSScreen.screens.first?.frame ?? .zero
        func centred(_ size: CGSize) -> CGRect {
            CGRect(x: (screen.width - size.width) / 2, y: (screen.height - size.height) / 2, width: size.width, height: size.height)
        }
        AXHelpers.setFrame(window, centred(size))
        // Opened through macOS's panel while the window may still be in the Dock, so it comes
        // back with the sheet already on it.
        var pressed = false
        if let panel = action.panelControl {
            pressed = await CallPanel.press(panel, restoreFocus: false)
            lastRoute = "panel"
        }
        guard let shown = await Self.bringForward(pid) else {
            await putBack(nil)
            return
        }
        var sheet = await Self.sheet(in: window, within: pressed ? 2 : 0)
        if sheet == nil {
            lastRoute = "window"
            if await Self.press(action.steps, in: pid, reveal: call.app.revealControls, returnFocus: false) {
                sheet = await Self.sheet(in: window, within: 2)
            }
        }
        guard let sheet else {
            await putBack(shown)
            return
        }
        if let actual = AXHelpers.frame(sheet)?.size, abs(actual.width - size.width) > 1 || abs(actual.height - size.height) > 1 {
            AXHelpers.setFrame(window, centred(actual))
        }
        Self.activate(pid)
        sheetWatch = Task { @MainActor [weak self] in
            let giveUp = Date().addingTimeInterval(3600)
            while Date() < giveUp, NSRunningApplication(processIdentifier: pid) != nil, AXHelpers.sheet(in: window) != nil {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            if Date() < giveUp { await putBack(shown) }
            self?.sheetWatch = nil
        }
    }

    private static func sheet(in window: AXUIElement, within seconds: Double) async -> AXUIElement? {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if let sheet = AXHelpers.sheet(in: window) { return sheet }
            try? await Task.sleep(nanoseconds: 30_000_000)
        } while Date() < deadline
        return nil
    }
    /// How the last button reached the call: "panel" or "window". For the tests.
    private(set) var lastRoute = ""

    /// Follows the screen-sharing picker the press opened: picking a window or the screen
    /// there starts the share, so the button turns into Stop Sharing.
    private func watchSharingPicker(for action: MeetingAction, pid: pid_t) {
        pickerWatch?.cancel()
        pickerWatch = Task { @MainActor [weak self] in
            let shared = await SharingPicker.outcome()
            guard let self, !Task.isCancelled else { return }
            self.pickerWatch = nil
            guard shared, self.call?.pid == pid else { return }
            var next = self.activeActions
            next.insert(action.id)
            self.expectedActions = nil
            self.activeActions = next
        }
    }

    /// Brings the app forward, because some apps (FaceTime) show their call controls only in
    /// the window in front, then presses each control in turn: More, say, then an item in it.
    /// Goes back to the app that was in front if `returnFocus` is set or a control wasn't
    /// found. Returns whether every control was pressed.
    @discardableResult
    static func press(_ steps: [CallControl], in pid: pid_t, reveal: CallControl?, returnFocus: Bool,
                      finish: (() async -> Bool)? = nil) async -> Bool {
        guard AXIsProcessTrusted(), let shown = await bringForward(pid) else { return false }
        var pressed = true
        var pointerWasAt: CGPoint?
        let notch = AppModel.shared.notch
        for (index, step) in steps.enumerated() {
            // A menu already open from before: go straight to the item in it.
            if index + 1 < steps.count, AXHelpers.find(steps[index + 1], in: pid) != nil { continue }
            // The first control gets a moment to appear: longer while a window comes back from
            // the Dock, since the pointer can only show the controls once it's in place.
            let wait = index > 0 ? 1.2 : !shown.minimized.isEmpty ? 0.25 : shown.restored ? 0.15 : 0.1
            var element = await find(step, in: pid, within: wait)
            if element == nil, index == 0, let reveal {
                // FaceTime shows its controls only while the pointer is over the call, so the
                // pointer goes there until the presses are done, with the notch held open. It
                // moves a little now and then, in case the window was still settling.
                notch.lockInteraction()
                pointerWasAt = pointerOver(reveal, in: pid)
                if pointerWasAt == nil {
                    notch.unlockInteraction()
                } else {
                    let deadline = Date().addingTimeInterval(1.5)
                    var nudges = 0
                    while element == nil && Date() < deadline {
                        element = await find(step, in: pid, within: 0.15)
                        if element == nil {
                            nudges += 1
                            _ = pointerOver(reveal, in: pid, offset: nudges.isMultiple(of: 2) ? 0 : 6)
                        }
                    }
                }
            }
            guard let element, AXHelpers.perform(step, on: element) else {
                pressed = false
                break
            }
        }
        // What's left to do once the controls are pressed (picking the whole screen). If it
        // can't be done, the app stays in front to finish there.
        var finished = true
        if pressed, let finish { finished = await finish() }
        if (returnFocus && finished) || !pressed {
            // Before the pointer leaves: FaceTime only lets its window be minimised while its
            // controls show.
            try? await Task.sleep(nanoseconds: 80_000_000)
            await putBack(shown, pid: pid, reveal: reveal)
        }
        if let pointerWasAt {
            movePointer(to: pointerWasAt)
            notch.unlockInteraction()
        }
        return pressed && finished
    }

    /// Sends the call window back to the Dock, showing the app's controls with the pointer
    /// first if the app won't minimise without them.
    @discardableResult
    static func minimize(_ window: AXUIElement, pid: pid_t, reveal: CallControl?) async -> Bool {
        if await AXHelpers.minimize(window, pid: pid) { return true }
        guard let reveal else { return false }
        let notch = AppModel.shared.notch
        notch.lockInteraction()
        defer { notch.unlockInteraction() }
        guard let was = pointerOver(reveal, in: pid) else { return false }
        try? await Task.sleep(nanoseconds: 250_000_000)
        let done = await AXHelpers.minimize(window, pid: pid)
        movePointer(to: was)
        return done
    }

    /// Moves the pointer over the middle of the control (the call area), which is what shows
    /// some apps' call controls. Returns where the pointer was, to put it back.
    @discardableResult
    static func pointerOver(_ control: CallControl, in pid: pid_t, offset: CGFloat = 0) -> CGPoint? {
        guard let element = AXHelpers.find(control, in: pid), let frame = AXHelpers.frame(element),
              let was = CGEvent(source: nil)?.location else { return nil }
        // Two small moves, so the app sees the pointer arrive and then move over it.
        movePointer(to: CGPoint(x: frame.midX + offset, y: frame.midY + offset))
        movePointer(to: CGPoint(x: frame.midX + offset + 3, y: frame.midY + offset + 3))
        return was
    }

    static func movePointer(to point: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    /// What bringing a call app forward changed, so it can be put back.
    struct Shown {
        var previous: NSRunningApplication?
        var wasHidden = false
        var minimized: [AXUIElement] = []
        /// A window came back from the Dock, was reopened or unhidden, so its controls may
        /// take a moment to appear.
        var restored: Bool { wasHidden || reopened || !minimized.isEmpty }
        var reopened = false
    }

    /// Brings the app's call window to the front, wherever it is: behind other windows,
    /// minimised in the Dock, hidden, or closed. The app comes forward through Accessibility,
    /// which works from the background where asking macOS to switch apps can be refused.
    static func bringForward(_ pid: pid_t) async -> Shown? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        var shown = Shown(previous: frontApp(other: pid))
        if app.isHidden {
            shown.wasHidden = true
            app.unhide()
            for _ in 0..<20 where app.isHidden { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        var windows = AXHelpers.windows(pid: pid)
        if windows.isEmpty, let url = app.bundleURL {
            // The window was closed during the call: opening the app again shows it.
            shown.reopened = true
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            for _ in 0..<40 where windows.isEmpty {
                try? await Task.sleep(nanoseconds: 50_000_000)
                windows = AXHelpers.windows(pid: pid)
            }
        }
        let open = windows.filter { !AXHelpers.isMinimized($0) }
        if open.isEmpty {
            for window in windows where AXHelpers.isMinimized(window) {
                AXHelpers.setMinimized(window, false)
                shown.minimized.append(window)
            }
        }
        activate(pid)
        if let window = open.first ?? shown.minimized.first ?? windows.first {
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXHelpers.makeKey(window)
        }
        for _ in 0..<30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        return shown
    }

    /// The app the person is using, other than the call app: the app in front, or when that's
    /// something of the system's (Control Centre after the screen-sharing picker, say), the app
    /// that owns the frontmost ordinary window.
    static func frontApp(other pid: pid_t) -> NSRunningApplication? {
        func usable(_ app: NSRunningApplication?) -> Bool {
            guard let app else { return false }
            return app.processIdentifier != pid && app.activationPolicy == .regular
                && app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        let front = NSWorkspace.shared.frontmostApplication
        if usable(front) { return front }
        if front?.processIdentifier == pid { return nil }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where (window[kCGWindowLayer as String] as? Int) == 0 {
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let app = NSRunningApplication(processIdentifier: owner)
            if usable(app) { return app }
        }
        return nil
    }

    /// Puts back what `bringForward` changed: the call window returns to the Dock while its
    /// app is still in front (the only time some apps allow it), the app that was in front
    /// comes back, and an app that was hidden hides again.
    static func putBack(_ shown: Shown, pid: pid_t, reveal: CallControl? = nil) async {
        for window in shown.minimized { await minimize(window, pid: pid, reveal: reveal) }
        if let previous = shown.previous { activate(previous.processIdentifier) }
        if shown.wasHidden { NSRunningApplication(processIdentifier: pid)?.hide() }
    }

    /// Makes the app the one in front. Accessibility does this even from the background;
    /// asking macOS too covers apps that don't answer it.
    static func activate(_ pid: pid_t) {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.5)
        AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    private static func find(_ control: CallControl, in pid: pid_t, within seconds: Double) async -> AXUIElement? {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if let element = AXHelpers.find(control, in: pid) { return element }
            try? await Task.sleep(nanoseconds: 30_000_000)
        } while Date() < deadline
        return nil
    }

    /// Brings the app (and the right window) forward, presses the keys, then goes back to
    /// the app that was in front. Returns false if the app couldn't be brought forward.
    @discardableResult
    static func send(_ combo: KeyCombo, to pid: pid_t, window: AXUIElement? = nil) async -> Bool {
        guard AXIsProcessTrusted(), NSRunningApplication(processIdentifier: pid) != nil else { return false }
        let previous = NSWorkspace.shared.frontmostApplication
        activate(pid)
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
        if let previous, previous.processIdentifier != pid { activate(previous.processIdentifier) }
        return true
    }

    private func updateActivity() {
        guard let call else {
            if liveActivity != nil { liveActivity = nil }
            return
        }
        let mic: LiveActivity.Piece = call.muted == true
            ? .symbol("mic.slash.fill", .red)
            : .symbol("mic.fill", .white.opacity(0.9))
        liveActivity = LiveActivity(toolID: id, priority: ActivityPriority.call,
                                    leading: .symbol(call.app.inBrowser || call.app.name == "FaceTime" ? "video.fill" : "phone.fill", .green),
                                    trailing: mic, handlesClick: settings.meetingClickToMute && call.app.canMute)
    }

    override func liveActivityClicked() { toggleMute() }

    override func makeSettings() -> AnyView? { AnyView(MeetingSettings()) }
}

// MARK: - Views

private struct MeetingSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Toggle("Click the notch during a call to mute or unmute", isOn: $settings.meetingClickToMute)
        Toggle(isOn: $settings.meetingCoverPanel) {
            Text("Hide what the buttons open for a moment")
            Text("FaceTime's buttons work through the camera in the menu bar, whose panel opens for a moment, and Google Meet's window comes out of the Dock for a moment the first time captions are turned on in a call. A still picture of the screen covers them meanwhile. Needs Screen & System Audio Recording.")
        }
        LabeledContent("Mute or unmute") { ShortcutRecorder(actionID: "meeting.mute") }
        LabeledContent("Camera on or off") { ShortcutRecorder(actionID: "meeting.camera") }
        Text("The buttons use each app's own menus, shortcuts and call controls, so they follow the app's settings. For FaceTime, the camera, Add People, Desk View and Share Screen use macOS's Audio and Video Controls in the menu bar, so FaceTime can stay in the Dock or behind your windows; Add People comes up on its own in the middle of the screen. That panel opens for a moment, hidden under a still picture of the screen when the switch above is on. Share Screen shares your whole screen straight away and turns into Stop Sharing. Captions and End need FaceTime's own controls, which show only under the pointer, so the pointer visits its window for a moment and comes straight back. In Safari, Google Meet's buttons are pressed in its page wherever its window is, Share Screen shares your whole screen straight away once Google Meet may record the screen (Screen & System Audio Recording), and React sends the emoji you pick without bringing Meet forward; in other browsers, Meet's tab must be the one showing in its window.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// macOS's "Share a Window or Entire Screen" picker, which Control Centre shows when a call
/// app asks to share the screen.
@MainActor
enum SharingPicker {
    static func window() -> AXUIElement? {
        guard let centre = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first
        else { return nil }
        let app = AXUIElementCreateApplication(centre.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)
        return AXHelpers.children(app).first {
            (AXHelpers.attribute($0, kAXDescriptionAttribute) as? String) == "Shared Content Picker Controls"
        }
    }

    /// The picker's button that shares the whole main display: "Share Built-in Retina
    /// Display" on a MacBook.
    static func entireScreenButton(in picker: AXUIElement) -> AXUIElement? {
        var found: [(element: AXUIElement, label: String)] = []
        func search(_ element: AXUIElement, depth: Int) {
            if (AXHelpers.attribute(element, kAXRoleAttribute) as? String) == "AXButton",
               let label = (AXHelpers.attribute(element, kAXDescriptionAttribute) as? String) ?? AXHelpers.title(element),
               label.hasPrefix("Share "), !label.localizedCaseInsensitiveContains("window") {
                found.append((element, label))
            }
            guard depth < 8 else { return }
            for child in AXHelpers.children(element) { search(child, depth: depth + 1) }
        }
        search(picker, depth: 0)
        let main = NSScreen.screens.first?.localizedName
        return found.first(where: { main != nil && $0.label == "Share \(main!)" })?.element
            ?? found.first(where: { $0.label.localizedCaseInsensitiveContains("entire screen") })?.element
            ?? (found.count == 1 ? found.first?.element : nil)
    }

    /// For the tests: picks the test's own empty window in the picker instead of the screen.
    static var testPick: (() async -> Void)?

    /// Waits for the picker and picks the whole main display in it, with no pointer. True once
    /// the picker has closed with the screen picked.
    static func shareEntireScreen() async -> Bool {
        func wait() async { try? await Task.sleep(nanoseconds: 20_000_000) }
        var picker = window()
        let opened = Date().addingTimeInterval(3)
        while picker == nil && Date() < opened {
            await wait()
            picker = window()
        }
        guard let picker else { return false }
        if let testPick {
            await testPick()
            for _ in 0..<150 where window() != nil { await wait() }
            return window() == nil
        }
        var button = entireScreenButton(in: picker)
        let ready = Date().addingTimeInterval(1.5)
        while button == nil && Date() < ready {
            await wait()
            button = entireScreenButton(in: picker)
        }
        guard let button else { return false }
        // The picker may take a moment to take a choice: press again until it closes.
        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline {
            AXUIElementPerformAction(button, kAXPressAction as CFString)
            for _ in 0..<12 {
                if window() == nil { return true }
                await wait()
            }
        }
        return window() == nil
    }

    /// The picker's Cancel button.
    static func cancelButton(in picker: AXUIElement) -> AXUIElement? {
        func search(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            if (AXHelpers.attribute(element, kAXRoleAttribute) as? String) == "AXButton",
               [kAXDescriptionAttribute, kAXTitleAttribute].contains(where: { (AXHelpers.attribute(element, $0) as? String) == "Cancel" }) {
                return element
            }
            guard depth < 8 else { return nil }
            for child in AXHelpers.children(element) {
                if let found = search(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return search(picker, depth: 0)
    }

    /// What happened at the picker last opened: waits for it to open and close again. True if
    /// it closed just after a click anywhere but its Cancel button, which is picking a window or
    /// the screen; false after Cancel or Escape, or if no picker opened.
    static func outcome() async -> Bool {
        var picker = window()
        for _ in 0..<30 where picker == nil {
            try? await Task.sleep(nanoseconds: 100_000_000)
            picker = window()
        }
        guard picker != nil else { return false }
        final class Seen {
            var click: (point: CGPoint, at: Date)?
            var escaped = false
        }
        let seen = Seen()
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 { seen.escaped = true }
            } else if let point = event.cgEvent?.location {
                seen.click = (point, Date())
            }
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        var cancelFrame: CGRect?
        let deadline = Date().addingTimeInterval(600)
        while let open = window(), Date() < deadline {
            if cancelFrame == nil { cancelFrame = cancelButton(in: open).flatMap(AXHelpers.frame) }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard !seen.escaped, let click = seen.click, Date().timeIntervalSince(click.at) < 3 else { return false }
        return !(cancelFrame?.insetBy(dx: -2, dy: -2).contains(click.point) ?? false)
    }
}

/// macOS's Audio and Video Controls panel: the camera in the menu bar during a call, which
/// opens a Control Centre panel with the call app's own switches (camera, microphone, screen
/// sharing, adding people, Desk View). Pressing them there needs no call window and no pointer.
@MainActor
enum CallPanel {
    private static var queue: Task<Bool, Never>?

    /// The menu-bar item. macOS 26 and later keep it in MenuBarAgent, earlier ones in Control
    /// Centre.
    static func menuExtra() -> AXUIElement? {
        for bundle in ["com.apple.MenuBarAgent", "com.apple.controlcenter"] {
            guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { continue }
            let app = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.5)
            guard let bar = AXHelpers.attribute(app, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else { continue }
            if let item = search(bar as! AXUIElement, depth: 0, where: {
                (AXHelpers.attribute($0, kAXIdentifierAttribute) as? String) == "com.apple.menuextra.audiovideo"
            }) { return item }
        }
        return nil
    }

    /// The control in the open panel.
    static func find(_ control: CallControl) -> AXUIElement? {
        guard let centre = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first
        else { return nil }
        let app = AXUIElementCreateApplication(centre.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        for window in AXHelpers.children(app) where (AXHelpers.attribute(window, kAXRoleAttribute) as? String) == "AXWindow" {
            if let found = search(window, depth: 0, where: control.matches) { return found }
        }
        return nil
    }

    /// Opens the panel, presses the control and closes the panel again. Presses wait their
    /// turn, so quick presses don't open the panel over each other. False if the panel or the
    /// control isn't there.
    /// `restoreFocus` false leaves handing the keyboard back to the caller, for a press that
    /// opens something more in Control Centre (the sharing picker).
    /// `cover` lays a still picture of the screen over the panel while it's open, when that's
    /// switched on in Settings, so it isn't seen.
    static func press(_ control: CallControl, restoreFocus: Bool = true, cover: Bool = true) async -> Bool {
        await queued { await run(control, restoreFocus: restoreFocus, cover: cover) }
    }

    /// For the self-test: opens the panel and closes it again, pressing nothing in it.
    static func peek(cover: Bool) async -> Bool {
        await queued { await run(nil, restoreFocus: true, cover: cover) }
    }

    private static func queued(_ job: @escaping @MainActor () async -> Bool) async -> Bool {
        let previous = queue
        let task = Task { @MainActor () -> Bool in
            _ = await previous?.value
            return await job()
        }
        queue = task
        return await task.value
    }

    private static func run(_ control: CallControl?, restoreFocus: Bool, cover: Bool) async -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let front = NSWorkspace.shared.frontmostApplication
        defer { if restoreFocus { Task { await giveFocusBack(to: front) } } }
        var element = control.flatMap(find)
        var opened = false
        var screenCover: ScreenCover?
        if element == nil {
            guard let extra = menuExtra() else { return false }
            let extraFrame = AXHelpers.frame(extra)
            if cover, let extraFrame { screenCover = await ScreenCover.show(over: coverArea(extra: extraFrame)) }
            guard AXUIElementPerformAction(extra, kAXPressAction as CFString) == .success else {
                screenCover?.removeNow()
                return false
            }
            opened = true
            let deadline = Date().addingTimeInterval(1.5)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 20_000_000)
                if let control { element = find(control) } else if panelIsOpen() { break }
                if element != nil { break }
            }
            if let extraFrame { rememberPanel(extra: extraFrame) }
        }
        let pressed = control == nil ? opened : element.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false
        if opened { await close(control) }
        await screenCover?.remove()
        return pressed
    }

    /// Where a cover goes: the menu bar item and the panel under it, as it was the last time it
    /// opened, with room for its shadow.
    static func coverArea(extra: CGRect) -> CGRect {
        let bar = CGRect(x: extra.minX - 12, y: 0, width: extra.width + 24, height: extra.maxY + 6)
        let panel: CGRect
        if let saved = UserDefaults.standard.array(forKey: panelShapeKey) as? [Double], saved.count == 4 {
            panel = CGRect(x: extra.midX + saved[0], y: saved[1], width: saved[2], height: saved[3])
        } else {
            // Before the panel has been seen: room for any of macOS's call panels, whose window
            // reaches almost to the bottom of the screen.
            let height = NSScreen.screens.first?.frame.height ?? 900
            panel = CGRect(x: extra.midX - 420, y: 0, width: 840, height: height)
        }
        return bar.union(panel.insetBy(dx: -40, dy: -40))
    }

    private static let panelShapeKey = "meetingCallPanelShape"

    /// Notes where the open panel is, beside the menu bar item, for the next cover.
    private static func rememberPanel(extra: CGRect) {
        let windows = ScreenCover.controlCentreWindows().filter { $0.minY < extra.maxY + 60 && $0.intersects(extra.insetBy(dx: -500, dy: -100)) }
        guard let first = windows.first else { return }
        let panel = windows.dropFirst().reduce(first) { $0.union($1) }
        UserDefaults.standard.set([Double(panel.minX - extra.midX), Double(panel.minY), Double(panel.width), Double(panel.height)],
                                  forKey: panelShapeKey)
    }

    /// Closes the panel if it's still open (some switches close it themselves).
    private static func close(_ control: CallControl?) async {
        try? await Task.sleep(nanoseconds: 60_000_000)
        guard control.flatMap(find) != nil || panelIsOpen(), let extra = menuExtra() else { return }
        AXUIElementPerformAction(extra, kAXPressAction as CFString)
        for _ in 0..<25 where panelIsOpen() { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    /// The panel (and the sharing picker) leave Control Centre as the active app: hands the
    /// keyboard back to the app you were in, unless something else came forward meanwhile
    /// (FaceTime, to add people).
    static func giveFocusBack(to app: NSRunningApplication?) async {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let app, app.bundleIdentifier != "com.apple.controlcenter", app.processIdentifier != own else { return }
        // For a moment, since macOS can hand the focus on once more after the panel or picker
        // closes: to Control Centre or to NotchShelf itself, neither of which you were using.
        var activations = 0
        for _ in 0..<27 {
            try? await Task.sleep(nanoseconds: 30_000_000)
            guard let now = NSWorkspace.shared.frontmostApplication, now.processIdentifier != app.processIdentifier else { continue }
            if (now.bundleIdentifier == "com.apple.controlcenter" || now.processIdentifier == own) && activations < 3 {
                MeetingTool.activate(app.processIdentifier)
                activations += 1
            }
        }
    }

    /// Whether Control Centre shows a call panel: one with the call app's switches.
    static func panelIsOpen() -> Bool {
        guard let centre = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first
        else { return false }
        let app = AXUIElementCreateApplication(centre.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return AXHelpers.children(app).contains { window in
            (AXHelpers.attribute(window, kAXRoleAttribute) as? String) == "AXWindow"
                && search(window, depth: 0, where: { (AXHelpers.attribute($0, kAXIdentifierAttribute) as? String)?.hasSuffix("-device-toggle") == true }) != nil
        }
    }

    private static func search(_ element: AXUIElement, depth: Int, where match: (AXUIElement) -> Bool) -> AXUIElement? {
        if match(element) { return element }
        guard depth < 10 else { return nil }
        for child in AXHelpers.children(element) where (AXHelpers.attribute(child, kAXRoleAttribute) as? String) != "AXMenuBar" {
            if let found = search(child, depth: depth + 1, where: match) { return found }
        }
        return nil
    }
}
