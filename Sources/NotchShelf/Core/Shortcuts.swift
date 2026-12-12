import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A key plus modifiers, in Carbon's terms (what RegisterEventHotKey takes).
struct Shortcut: Equatable {
    var keyCode: Int
    var modifiers: Int
    /// How it reads in Settings, e.g. "⌘⇧Space".
    var display: String

    static let clipboardDefault = Shortcut(keyCode: kVK_Space, modifiers: cmdKey | shiftKey, display: "⌘⇧Space")

    /// The shortcut a key press makes, or nil when it has no modifier (a bare letter would
    /// take that key away from every app). Function keys work on their own.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)
        let isFunctionKey = Self.functionKeys[code] != nil
        guard !flags.isEmpty || isFunctionKey else { return nil }
        var carbon = 0
        if flags.contains(.command) { carbon |= cmdKey }
        if flags.contains(.option) { carbon |= optionKey }
        if flags.contains(.control) { carbon |= controlKey }
        if flags.contains(.shift) { carbon |= shiftKey }
        let key = Self.keyName(code: code, characters: event.charactersIgnoringModifiers)
        self.init(keyCode: code, modifiers: carbon, display: Self.symbols(for: carbon) + key)
    }

    init(keyCode: Int, modifiers: Int, display: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.display = display
    }

    /// Modifier symbols in the order macOS menus use: ⌃⌥⇧⌘.
    static func symbols(for carbon: Int) -> String {
        var text = ""
        if carbon & controlKey != 0 { text += "⌃" }
        if carbon & optionKey != 0 { text += "⌥" }
        if carbon & shiftKey != 0 { text += "⇧" }
        if carbon & cmdKey != 0 { text += "⌘" }
        return text
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
    ]

    private static let namedKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    static func keyName(code: Int, characters: String?) -> String {
        if let name = functionKeys[code] ?? namedKeys[code] { return name }
        return (characters ?? "?").uppercased()
    }

    var dictionary: [String: Any] { ["keyCode": keyCode, "modifiers": modifiers, "display": display] }

    init?(dictionary: [String: Any]) {
        guard let code = dictionary["keyCode"] as? Int, let modifiers = dictionary["modifiers"] as? Int,
              let display = dictionary["display"] as? String else { return nil }
        self.init(keyCode: code, modifiers: modifiers, display: display)
    }
}

/// Every global keyboard shortcut in the app. Features register an action with a default;
/// the user can change or clear each one in Settings, and the choice is saved.
@MainActor
final class ShortcutCenter: ObservableObject {
    static let shared = ShortcutCenter()

    struct Action {
        let id: String
        let title: String
        let defaultShortcut: Shortcut?
        /// Whether the feature behind the shortcut is switched on.
        let isActive: () -> Bool
        let handler: () -> Void
        /// Called when the shortcut's key is let go, for hold-to-use features like dictation.
        var onRelease: (() -> Void)? = nil
    }

    private(set) var actions: [Action] = []
    private var hotKeys: [String: HotKey] = [:]
    /// Bumped whenever a shortcut changes, so Settings redraws.
    @Published private(set) var revision = 0
    private var paused = false
    private static let defaultsKey = "shortcuts"

    func register(_ action: Action) {
        actions.removeAll { $0.id == action.id }
        actions.append(action)
        refresh()
    }

    /// The saved shortcut, or the default when the user hasn't changed it. Nil when cleared.
    func shortcut(for id: String) -> Shortcut? {
        let saved = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) ?? [:]
        if let entry = saved[id] {
            if let text = entry as? String, text == "none" { return nil }
            if let dict = entry as? [String: Any] { return Shortcut(dictionary: dict) }
        }
        return actions.first { $0.id == id }?.defaultShortcut
    }

    func setShortcut(_ shortcut: Shortcut?, for id: String) {
        var saved = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) ?? [:]
        saved[id] = shortcut?.dictionary ?? "none"
        UserDefaults.standard.set(saved, forKey: Self.defaultsKey)
        revision += 1
        refresh()
    }

    /// Goes back to the action's default shortcut.
    func resetShortcut(for id: String) {
        var saved = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) ?? [:]
        saved.removeValue(forKey: id)
        UserDefaults.standard.set(saved, forKey: Self.defaultsKey)
        revision += 1
        refresh()
    }

    func unregister(_ id: String) {
        actions.removeAll { $0.id == id }
        hotKeys[id]?.unregister()
        hotKeys[id] = nil
    }

    /// Whether the action's shortcut is registered with macOS right now.
    func isLive(_ id: String) -> Bool { hotKeys[id] != nil }

    /// Which action already uses this shortcut, if any (so Settings can warn about clashes).
    func owner(of shortcut: Shortcut, except id: String) -> Action? {
        actions.first { action in
            action.id != id && self.shortcut(for: action.id).map {
                $0.keyCode == shortcut.keyCode && $0.modifiers == shortcut.modifiers
            } == true
        }
    }

    /// Registers the shortcuts of features that are on and drops the rest.
    func refresh() {
        for action in actions {
            let wanted = !paused && action.isActive() ? shortcut(for: action.id) : nil
            if let existing = hotKeys[action.id], existing.shortcut == wanted { continue }
            hotKeys[action.id]?.unregister()
            hotKeys[action.id] = nil
            if let wanted {
                let handler = action.handler
                let release = action.onRelease
                hotKeys[action.id] = HotKey(shortcut: wanted, handler: {
                    MainActor.assumeIsolated { handler() }
                }, onRelease: release.map { release in { MainActor.assumeIsolated { release() } } })
            }
        }
    }

    /// While Settings records a new shortcut, the existing ones mustn't fire.
    func setPaused(_ value: Bool) {
        paused = value
        refresh()
    }
}

/// A button in Settings that shows a shortcut and records a new one when clicked.
struct ShortcutRecorder: View {
    let actionID: String
    @ObservedObject private var center = ShortcutCenter.shared
    @LocalState private var recording = false
    @LocalState private var monitor: Any? = nil
    @LocalState private var clash: String? = nil

    var body: some View {
        let _ = center.revision
        let current = center.shortcut(for: actionID)
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 4) {
                Button {
                    recording ? stopRecording() : startRecording()
                } label: {
                    Text(recording ? "Type a shortcut…" : (current?.display ?? "None"))
                        .frame(minWidth: 96)
                }
                if current != nil && !recording {
                    Button {
                        center.setShortcut(nil, for: actionID)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Clear the shortcut")
                }
            }
            if let clash {
                Text(clash).font(.caption).foregroundStyle(.orange)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        clash = nil
        recording = true
        center.setPaused(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if Int(event.keyCode) == kVK_Escape {
                    stopRecording()
                } else if let shortcut = Shortcut(event: event) {
                    if let other = center.owner(of: shortcut, except: actionID) {
                        clash = "Already used for “\(other.title)”"
                    } else {
                        center.setShortcut(shortcut, for: actionID)
                        stopRecording()
                    }
                } else {
                    NSSound.beep()
                }
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            center.setPaused(false)
        }
    }
}

// MARK: - Carbon hot key

/// System-wide keyboard shortcut via Carbon (no Accessibility permission needed).
final class HotKey {
    let shortcut: Shortcut
    private var reference: EventHotKeyRef?
    private let identifier: UInt32
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var releaseHandlers: [UInt32: () -> Void] = [:]
    private static var nextIdentifier: UInt32 = 1
    private static var handlerInstalled = false

    init?(shortcut: Shortcut, handler: @escaping () -> Void, onRelease: (() -> Void)? = nil) {
        self.shortcut = shortcut
        Self.installHandler()
        identifier = Self.nextIdentifier
        Self.nextIdentifier += 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x4E_53_48_46), id: identifier)  // 'NSHF'
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(shortcut.modifiers), hotKeyID,
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr else { return nil }
        Self.handlers[identifier] = handler
        Self.releaseHandlers[identifier] = onRelease
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        Self.handlers[identifier] = nil
        Self.releaseHandlers[identifier] = nil
    }

    deinit { unregister() }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let id = hotKeyID.id
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            DispatchQueue.main.async {
                if released { HotKey.releaseHandlers[id]?() } else { HotKey.handlers[id]?() }
            }
            return noErr
        }, 2, &specs, nil, nil)
    }
}
