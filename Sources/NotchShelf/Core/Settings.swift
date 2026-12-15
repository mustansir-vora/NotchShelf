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
    /// Tabs left of the camera. Tools holds the small tools (focus timer, stats, agents).
    case home, shelf, clipboard, tools
    /// Tabs right of the camera: one per larger tool, shown while that tool is on.
    case capture, windows, dictation, meeting, convert, messages
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "Home"
        case .shelf: return "Shelf"
        case .clipboard: return "Clipboard"
        case .tools: return "Tools"
        case .capture: return "Screen capture"
        case .windows: return "Windows"
        case .dictation: return "Dictation"
        case .meeting: return "Meeting"
        case .convert: return "Convert"
        case .messages: return "Messages"
        }
    }
    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .shelf: return "tray.full.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .tools: return "square.grid.2x2.fill"
        case .capture: return "camera.viewfinder"
        case .windows: return "rectangle.split.2x1.fill"
        case .dictation: return "mic.fill"
        case .meeting: return "video.fill"
        case .convert: return "arrow.triangle.2.circlepath"
        case .messages: return "message.fill"
        }
    }

    static let leftTabs: [NotchTab] = [.home, .shelf, .clipboard, .tools]
    static let toolTabs: [NotchTab] = [.capture, .windows, .dictation, .meeting, .convert, .messages]
    /// Small tools that share the Tools tab instead of having a tab each.
    static let bundledToolIDs = ["focusTimer", "systemStats", "agentStatus"]

    /// The tool a tool tab belongs to.
    var toolID: String? {
        switch self {
        case .capture: return "capture"
        case .windows: return "snap"
        case .dictation: return "dictation"
        case .meeting: return "meeting"
        case .convert: return "convert"
        case .messages: return "messages"
        default: return nil
        }
    }

    /// The tab that shows a tool: its own tab, or Tools for the bundled ones.
    static func tab(forTool id: String) -> NotchTab? {
        if let own = toolTabs.first(where: { $0.toolID == id }) { return own }
        return bundledToolIDs.contains(id) ? .tools : nil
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
    /// Highlights use the Mac's accent colour; off, they're red (and the HUD white).
    @Pref("hudMatchAccent") var hudMatchAccent = true
    @Pref("hudShowPercent") var hudShowPercent = true

    // Clipboard
    @Pref("clipboardEnabled") var clipboardEnabled = true
    @Pref("clipboardLimit") var clipboardLimit = 200
    @Pref("clipboardHotkey") var clipboardHotkey = true
    /// Picking a clipboard item also pastes it when the cursor is somewhere that takes a paste.
    @Pref("pasteIntoFocused") var pasteOnSelect = true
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
    @Pref("captureWatchScreenshots") var captureWatchScreenshots = true
    @Pref("captureCopyToClipboard") var captureCopyToClipboard = false
    @Pref("captureWindowShadow") var captureWindowShadow = true
    @Pref("captureSystemAudio") var captureSystemAudio = false
    @Pref("captureMicrophone") var captureMicrophone = false
    @Pref("captureShowClicks") var captureShowClicks = true
    @Pref("captureHEVC") var captureHEVC = false
    @Pref("snapByDragging") var snapByDragging = true
    @Pref("snapRestoreOnDrag") var snapRestoreOnDrag = true
    @Pref("snapGap") var snapGap = 0
    /// Empty means the Mac's own language.
    @Pref("dictationLanguage") var dictationLanguage = ""
    @Pref("dictationCopyOnly") var dictationCopyOnly = false
    @Pref("dictationShowText") var dictationShowText = true
    @Pref("meetingClickToMute") var meetingClickToMute = false
    /// Covers macOS's call panel with a still picture of the screen while the buttons use it.
    @Pref("meetingCoverPanel") var meetingCoverPanel = true
    /// With YouTube Music playing, its own lyrics come first, LRCLIB's after.
    @Pref("lyricsFromYouTubeMusic") var lyricsFromYouTubeMusic = true

    // Convert
    /// Use Pages, Keynote and Numbers for Office files when they're installed.
    @Pref("convertUseIWork") var convertUseIWork = true

    // Share links (Settings › Shelf). The R2 secret key is in the keychain, not here.
    /// The decrypt page links point to. Empty means NotchShelf's own page on GitHub Pages.
    @Pref("sharePageURL") var sharePageURL = ""
    @Pref("r2AccountID") var r2AccountID = ""
    @Pref("r2Bucket") var r2Bucket = ""
    @Pref("r2AccessKey") var r2AccessKey = ""

    // Messages
    @Pref("messagesShowInNotch") var messagesShowInNotch = true
    /// Show what a new message says, not only who sent it.
    @Pref("messagesShowText") var messagesShowText = true
    @Pref("messagesContactNames") var messagesContactNames = true
    /// Experimental: reply to any app's notification banner from the notch.
    @Pref("bannerReplies") var bannerReplies = false
    var dictationLocale: Locale { dictationLanguage.isEmpty ? .current : Locale(identifier: dictationLanguage) }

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
        case .tools: return enabledTools.contains { NotchTab.bundledToolIDs.contains($0) }
        default: return tab.toolID.map(enabledTools.contains) ?? false
        }
    }

    /// Colour used by the HUD level bars and icons.
    var hudTint: Color { hudMatchAccent ? .accentColor : .white }
    /// The colour of every highlight: the accent colour, or red.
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

/// Gives NotchShelf's own windows (the notch, the basket, the clipboard window) one highlight
/// colour: the Mac's accent colour, or red with "Use the system accent colour" off.
/// `Color.accentColor` and switches, sliders and progress bars inside all follow it.
struct NotchAccent: ViewModifier {
    @ObservedObject private var settings = AppSettings.shared

    func body(content: Content) -> some View {
        let colour: Color? = settings.hudMatchAccent ? nil : .red
        content.accentColor(colour).tint(colour)
    }
}

extension View {
    func notchAccent() -> some View { modifier(NotchAccent()) }
}
