import AppKit
import SwiftUI
import Combine

/// A UserDefaults-backed property that publishes changes through the enclosing ObservableObject.
@propertyWrapper
struct Pref<Value> {
    let key: String
    let defaultValue: Value

    init(wrappedValue: Value, _ key: String) {
        self.key = key
        self.defaultValue = wrappedValue
    }

    @available(*, unavailable, message: "Pref can only be used inside an ObservableObject class")
    var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }

    static subscript<Owner: ObservableObject>(
        _enclosingInstance owner: Owner,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<Owner, Value>,
        storage storageKeyPath: ReferenceWritableKeyPath<Owner, Pref<Value>>
    ) -> Value where Owner.ObjectWillChangePublisher == ObservableObjectPublisher {
        get {
            let pref = owner[keyPath: storageKeyPath]
            return UserDefaults.standard.object(forKey: pref.key) as? Value ?? pref.defaultValue
        }
        set {
            owner.objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: owner[keyPath: storageKeyPath].key)
        }
    }
}

enum NotchTab: String, CaseIterable, Identifiable {
    case home, shelf, clipboard, tools
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "Home"
        case .shelf: return "Shelf"
        case .clipboard: return "Clipboard"
        case .tools: return "Tools"
        }
    }
    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .shelf: return "tray.full.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .tools: return "square.grid.2x2.fill"
        }
    }
}

/// How volume / brightness / battery / Caps Lock changes are drawn in the notch.
enum HUDStyle: String, CaseIterable, Identifiable {
    /// Icon on the left, slim level bar on the right, beside the camera.
    case linear
    /// Icon whose waves/rays fill with the level, percentage on the right.
    case hierarchical
    /// The notch grows downwards into a larger panel with label, value and bar.
    case expanded

    var id: String { rawValue }
    var title: String {
        switch self {
        case .linear: return "Linear"
        case .hierarchical: return "Hierarchical"
        case .expanded: return "Notch expands"
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    // General
    @Pref("expandOnHover") var expandOnHover = true
    @Pref("hoverDelay") var hoverDelay = 0.12
    @Pref("hapticFeedback") var hapticFeedback = true
    @Pref("showMenuBarIcon") var showMenuBarIcon = true
    @Pref("hideIdlePill") var hideIdlePill = true
    @Pref("lastTab") var lastTabRaw = NotchTab.home.rawValue
    /// Hovering opens Home (Now Playing + calendar); otherwise the last used view.
    @Pref("hoverOpensHome") var hoverOpensHome = true

    // Shelf & basket
    @Pref("shelfEnabled") var shelfEnabled = true
    @Pref("removeAfterDragOut") var removeAfterDragOut = true
    @Pref("basketEnabled") var basketEnabled = true
    @Pref("jiggleSensitivity") var jiggleSensitivity = 2  // 1 = low, 2 = medium, 3 = high
    @Pref("airDropZone") var airDropZone = true
    @Pref("showShelfBadge") var showShelfBadge = true

    // Home: media + calendar
    @Pref("mediaEnabled") var mediaEnabled = true
    @Pref("mediaLiveActivity") var mediaLiveActivity = true
    /// Bundle ID of the player Home's Open button launches; empty means Automatic.
    @Pref("musicPlayerApp") var musicPlayerApp = ""
    @Pref("showCalendar") var showCalendar = true
    /// The calendar card shows the whole month instead of the day wheel and its events.
    @Pref("calendarMonthView") var calendarMonthView = false

    // HUDs
    @Pref("volumeHUD") var volumeHUD = true
    @Pref("brightnessHUD") var brightnessHUD = true
    @Pref("replaceSystemHUD") var replaceSystemHUD = false
    @Pref("batteryHUD") var batteryHUD = true
    @Pref("capsLockHUD") var capsLockHUD = true
    @Pref("hudStyle") var hudStyleRaw = HUDStyle.linear.rawValue
    @Pref("hudGlow") var hudGlow = true
    @Pref("hudMatchAccent") var hudMatchAccent = false
    @Pref("hudShowPercent") var hudShowPercent = true

    // Clipboard
    @Pref("clipboardEnabled") var clipboardEnabled = true
    @Pref("clipboardLimit") var clipboardLimit = 200
    @Pref("clipboardHotkey") var clipboardHotkey = true
    @Pref("pasteOnSelect") var pasteOnSelect = false
    @Pref("ignoreConcealed") var ignoreConcealed = true
    /// Bundle IDs whose copies are never kept.
    @Pref("clipboardExcludedApps") var clipboardExcludedApps: [String] = ["com.apple.keychainaccess", "com.apple.Passwords"]

    /// Folder for "Save to…" in the shelf menu. Empty means Downloads.
    @Pref("saveFolderPath") var saveFolderPath = ""

    // Tools (Settings › Tools): IDs of the tools that are switched on.
    @Pref("enabledTools") var enabledTools: [String] = []
    @Pref("focusWorkMinutes") var focusWorkMinutes = 25
    @Pref("focusShortBreakMinutes") var focusShortBreakMinutes = 5
    @Pref("focusLongBreakMinutes") var focusLongBreakMinutes = 15
    @Pref("focusSessionsPerRound") var focusSessionsPerRound = 4
    @Pref("focusAutoStart") var focusAutoStart = false
    @Pref("focusSound") var focusSound = true
    @Pref("focusShowInNotch") var focusShowInNotch = true
    @Pref("statsShowInNotch") var statsShowInNotch = false
    @Pref("agentsShowInNotch") var agentsShowInNotch = true

    var lastTab: NotchTab {
        get { NotchTab(rawValue: lastTabRaw) ?? .home }
        set { lastTabRaw = newValue.rawValue }
    }

    var hudStyle: HUDStyle {
        get { HUDStyle(rawValue: hudStyleRaw) ?? .linear }
        set { hudStyleRaw = newValue.rawValue }
    }

    var homeEnabled: Bool { mediaEnabled || showCalendar }

    func isEnabled(_ tab: NotchTab) -> Bool {
        switch tab {
        case .home: return homeEnabled
        case .shelf: return shelfEnabled
        case .clipboard: return clipboardEnabled
        case .tools: return !enabledTools.isEmpty
        }
    }

    /// Colour used by the HUD level bars and icons.
    var hudTint: Color { hudMatchAccent ? .accentColor : .white }
    /// Calendar highlight for today and the selected day: the accent colour, or red.
    var accentHighlight: Color { hudMatchAccent ? .accentColor : .red }

    /// Number of horizontal direction changes needed to summon the basket.
    var jiggleReversalsNeeded: Int {
        switch jiggleSensitivity {
        case 1: return 6
        case 3: return 3
        default: return 4
        }
    }
}

/// Trackpad haptics (needs a Force Touch trackpad and a finger resting on it).
@MainActor
enum Haptics {
    static func play(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        guard AppSettings.shared.hapticFeedback else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
