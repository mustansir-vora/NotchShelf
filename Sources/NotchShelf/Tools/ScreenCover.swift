import AppKit
import ScreenCaptureKit

/// A still picture of part of the screen, laid over that part for a moment, so something macOS
/// has to show to do a job (the call panel in the menu bar, the sharing picker) comes and goes
/// out of sight. It needs Screen Recording; without it nothing is covered.
@MainActor
final class ScreenCover {
    /// Above Control Centre's panels and the sharing picker.
    static let level = NSWindow.Level.screenSaver
    /// What it covers, in screen points with the origin at the top left.
    let area: CGRect
    let windowNumber: Int
    /// The picture shown.
    let image: CGImage
    private let panel: NSPanel
    private var removed = false
    /// NotchShelf's own windows (the notch, the basket), lifted above the cover meanwhile so
    /// they stay live, with the levels they go back to.
    private var lifted: [(window: NSWindow, level: NSWindow.Level)] = []

    /// For the self-test: how long the last picture took to take.
    private(set) static var lastCaptureTime: TimeInterval = 0
    /// For the self-test: lets screen pictures include the cover, to check it looks the same
    /// as what it covers.
    static var debugCapturable = false

    /// For the self-test: a fresh picture of the area as it looks now, the cover included and
    /// NotchShelf's other windows left out, as in the cover's own picture.
    static func picture(of area: CGRect, cover: ScreenCover) async -> CGImage? {
        let main = CGMainDisplayID()
        guard let screen = NSScreen.screens.first,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == main }) ?? content.displays.first else { return nil }
        let others = content.windows.filter { $0.owningApplication?.processID == getpid() && $0.windowID != CGWindowID(cover.windowNumber) }
        let filter = SCContentFilter(display: display, excludingWindows: others)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.sourceRect = area
        config.width = Int(area.width * scale)
        config.height = Int(area.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        if let name = screen.colorSpace?.cgColorSpace?.name { config.colorSpaceName = name }
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private static var filter: SCContentFilter?
    private static var filterDisplay: CGDirectDisplayID?

    static var isWanted: Bool { AppSettings.shared.meetingCoverPanel && CGPreflightScreenCaptureAccess() }

    /// Gets ready to take pictures, so the first cover isn't slowed down.
    static func prepare() async {
        guard isWanted else { return }
        _ = await contentFilter()
    }

    private static func contentFilter() async -> SCContentFilter? {
        let main = CGMainDisplayID()
        if let filter, filterDisplay == main { return filter }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == main }) ?? content.displays.first
        else { return nil }
        // NotchShelf's own windows are left out of the picture: they stay live above the cover.
        let mine = content.applications.filter { $0.processID == getpid() }
        let made = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        filter = made
        filterDisplay = display.displayID
        return made
    }

    /// Takes a picture of the area and puts it up over it. Nil when covering isn't wanted or
    /// possible; the job then goes ahead uncovered.
    static func show(over area: CGRect, atMost seconds: Double = 4) async -> ScreenCover? {
        guard isWanted, let screen = NSScreen.screens.first else { return nil }
        let area = area.intersection(CGRect(origin: .zero, size: screen.frame.size)).integral
        // A window of NotchShelf's at the normal level there (Settings) can't be lifted above
        // the cover without coming in front of your other windows afterwards: no cover then.
        let ordinary = NSApp.windows.contains {
            $0.isVisible && $0.level.rawValue <= NSWindow.Level.normal.rawValue && ScreenGeometry.cg(fromCocoa: $0.frame).intersects(area)
        }
        guard !area.isEmpty, !ordinary, let filter = await contentFilter() else { return nil }
        let started = Date()
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.sourceRect = area
        config.width = Int(area.width * scale)
        config.height = Int(area.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        let space = screen.colorSpace?.cgColorSpace
        if let name = space?.name { config.colorSpaceName = name }
        guard var image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
            // The screens may have changed: start afresh next time.
            Self.filter = nil
            return nil
        }
        if let space, let tagged = image.copy(colorSpace: space) { image = tagged }
        lastCaptureTime = Date().timeIntervalSince(started)
        let cover = ScreenCover(image: image, area: area, scale: scale, atMost: seconds)
        // A frame for the window server to draw it before what it hides appears.
        CATransaction.flush()
        try? await Task.sleep(nanoseconds: 30_000_000)
        return cover
    }

    private init(image: CGImage, area: CGRect, scale: CGFloat, atMost seconds: Double) {
        self.area = area
        self.image = image
        let frame = ScreenGeometry.cocoa(fromCG: area)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = Self.level
        // The picture is solid, but the window says it isn't: windows under it still count as
        // seen, so a call page brought out under it keeps showing what changes.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Kept out of screen sharing and recordings, which see what's really there.
        panel.sharingType = Self.debugCapturable ? .readOnly : .none
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resize
        view.layer?.contentsScale = scale
        panel.contentView = view
        panel.setFrame(frame, display: true)
        for window in NSApp.windows where window !== panel && window.isVisible
            && window.level.rawValue > NSWindow.Level.normal.rawValue && window.level.rawValue <= Self.level.rawValue {
            lifted.append((window, window.level))
            window.level = NSWindow.Level(rawValue: Self.level.rawValue + 1)
        }
        panel.orderFrontRegardless()
        windowNumber = panel.windowNumber
        // Never left up by mistake.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated { self?.takeDown() }
        }
    }

    /// Takes the picture away once Control Centre shows nothing under it any more: its panels
    /// fade out after they close, and the menu bar item's highlight goes a moment later.
    func remove(within seconds: Double = 0.8) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, Self.controlCentreShows(in: area) {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        takeDown()
    }

    /// Takes the picture away at once, for a job that left something on screen to answer.
    func removeNow() { takeDown() }

    private func takeDown() {
        guard !removed else { return }
        removed = true
        panel.orderOut(nil)
        for (window, level) in lifted where window.level.rawValue == Self.level.rawValue + 1 { window.level = level }
        lifted = []
    }

    /// Whether a Control Centre panel or picker is on screen over the area.
    static func controlCentreShows(in area: CGRect) -> Bool {
        !controlCentreWindows().filter { $0.intersects(area) }.isEmpty
    }

    /// Where Control Centre's panels and pickers are on screen now (not its menu bar items).
    static func controlCentreWindows() -> [CGRect] {
        guard let centre = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first
        else { return [] }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == centre.processIdentifier,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.height > 40 else { return nil }
            return rect
        }
    }
}
