import AppKit

/// What the user chose to capture. Rects are in global Cocoa coordinates (origin at the
/// bottom left of the main screen).
enum CaptureTarget: Equatable {
    case area(CGRect)
    case window(CGWindowID, CGRect)
    case display(CGDirectDisplayID, CGRect)

    var rect: CGRect {
        switch self {
        case .area(let rect), .window(_, let rect), .display(_, let rect): return rect
        }
    }
}

/// A window on screen, as the window server lists it.
struct OnScreenWindow {
    let id: CGWindowID
    let pid: pid_t
    /// Global Cocoa coordinates.
    let frame: CGRect

    /// Ordinary app windows on screen, front to back. Our own windows are left out.
    static func list() -> [OnScreenWindow] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = getpid()
        return info.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 40, bounds.height > 40,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { return nil }
            return OnScreenWindow(id: id, pid: pid, frame: ScreenGeometry.cocoa(fromCG: bounds))
        }
    }
}

/// Converts between the window server's coordinates (origin at the top left of the main
/// screen, y down) and Cocoa's (origin at the bottom left, y up).
enum ScreenGeometry {
    static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func cocoa(fromCG rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func cg(fromCocoa rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
}

/// Full-screen overlay for picking an area or a window, like macOS's own screenshot tool:
/// drag for an area, Space switches to picking a window, Return takes the whole screen and
/// Escape cancels.
@MainActor
final class CaptureOverlay {
    enum Mode { case area, window }

    private(set) var mode: Mode
    private var panels: [OverlayPanel] = []
    private var continuation: CheckedContinuation<CaptureTarget?, Never>?
    private var previousApp: NSRunningApplication?
    private let windows: [OnScreenWindow]
    /// Where an area drag started, and where the pointer is now (global Cocoa coordinates).
    private(set) var dragStart: CGPoint?
    private(set) var pointer: CGPoint = NSEvent.mouseLocation
    let verb: String

    /// The overlay that's on screen, so a second shortcut press doesn't stack another.
    private static var current: CaptureOverlay?

    private init(mode: Mode, verb: String) {
        self.mode = mode
        self.verb = verb
        windows = OnScreenWindow.list()
    }

    /// Shows the overlay and waits for a choice. Nil means the user cancelled.
    static func pick(_ mode: Mode, verb: String = "Capture") async -> CaptureTarget? {
        if current != nil { return nil }
        let overlay = CaptureOverlay(mode: mode, verb: verb)
        current = overlay
        defer { current = nil }
        return await withCheckedContinuation { continuation in
            overlay.continuation = continuation
            overlay.show()
        }
    }

    static var isShowing: Bool { current != nil }

    private func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        panels = NSScreen.screens.map { OverlayPanel(screen: $0, overlay: self) }
        NSApp.activate(ignoringOtherApps: true)
        for panel in panels { panel.orderFrontRegardless() }
        let under = ScreenGeometry.screen(containing: NSEvent.mouseLocation)
        (panels.first { $0.screen == under } ?? panels.first)?.makeKey()
        NSCursor.crosshair.push()
        redraw()
    }

    func finish(_ target: CaptureTarget?) {
        guard let continuation else { return }
        self.continuation = nil
        NSCursor.pop()
        for panel in panels { panel.orderOut(nil) }
        panels = []
        if let previousApp, previousApp != NSRunningApplication.current {
            previousApp.activate()
        }
        // Let the window server take the overlay off screen before anything is captured.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { continuation.resume(returning: target) }
    }

    // MARK: Events from the panels

    var hoveredWindow: OnScreenWindow? {
        guard mode == .window else { return nil }
        return windows.first { NSMouseInRect(pointer, $0.frame, false) }
    }

    /// The area being dragged, limited to the screen the drag started on.
    var selection: CGRect? {
        guard let dragStart else { return nil }
        var rect = CGRect(x: min(dragStart.x, pointer.x), y: min(dragStart.y, pointer.y),
                          width: abs(pointer.x - dragStart.x), height: abs(pointer.y - dragStart.y))
        if let screen = ScreenGeometry.screen(containing: dragStart) {
            rect = rect.intersection(screen.frame)
        }
        return rect.integral
    }

    func mouseMoved(to point: CGPoint) {
        pointer = point
        redraw()
    }

    func mouseDown(at point: CGPoint) {
        pointer = point
        if mode == .area { dragStart = point }
        redraw()
    }

    func mouseUp(at point: CGPoint) {
        pointer = point
        switch mode {
        case .area:
            if let rect = selection, rect.width >= 4, rect.height >= 4 {
                finish(.area(rect))
            } else {
                dragStart = nil
                redraw()
            }
        case .window:
            if let window = hoveredWindow { finish(.window(window.id, window.frame)) }
        }
    }

    func key(_ code: UInt16) {
        switch Int(code) {
        case 53:  // Escape
            finish(nil)
        case 49:  // Space
            mode = mode == .area ? .window : .area
            dragStart = nil
            redraw()
        case 36, 76:  // Return, Enter: the whole screen under the pointer
            if let screen = ScreenGeometry.screen(containing: pointer) {
                finish(.display(ScreenGeometry.displayID(of: screen), screen.frame))
            }
        default:
            break
        }
    }

    private func redraw() {
        for panel in panels { panel.contentView?.needsDisplay = true }
    }
}

private final class OverlayPanel: NSPanel {
    init(screen: NSScreen, overlay: CaptureOverlay) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        setFrame(screen.frame, display: false)
        contentView = OverlayView(overlay: overlay)
    }

    override var canBecomeKey: Bool { true }
}

private final class OverlayView: NSView {
    weak var overlay: CaptureOverlay?

    init(overlay: CaptureOverlay) {
        self.overlay = overlay
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private func global(_ event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    override func mouseMoved(with event: NSEvent) { overlay?.mouseMoved(to: global(event)) }
    override func mouseDragged(with event: NSEvent) { overlay?.mouseMoved(to: global(event)) }
    override func mouseDown(with event: NSEvent) { overlay?.mouseDown(at: global(event)) }
    override func mouseUp(with event: NSEvent) { overlay?.mouseUp(at: global(event)) }
    override func rightMouseDown(with event: NSEvent) { overlay?.finish(nil) }
    override func keyDown(with event: NSEvent) { overlay?.key(event.keyCode) }

    /// Converts a global Cocoa rect to this view's coordinates.
    private func local(_ rect: CGRect) -> CGRect {
        guard let origin = window?.frame.origin else { return rect }
        return rect.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let overlay else { return }
        switch overlay.mode {
        case .area:
            NSColor.black.withAlphaComponent(0.22).setFill()
            if let selection = overlay.selection {
                let hole = local(selection)
                let path = NSBezierPath(rect: bounds)
                path.append(NSBezierPath(rect: hole).reversed)
                path.fill()
                NSColor.white.withAlphaComponent(0.9).setStroke()
                let border = NSBezierPath(rect: hole.insetBy(dx: -0.5, dy: -0.5))
                border.lineWidth = 1
                border.stroke()
                drawLabel("\(Int(selection.width)) × \(Int(selection.height))",
                          near: CGPoint(x: hole.maxX, y: hole.minY))
            } else {
                bounds.fill()
                drawHint()
            }
        case .window:
            if let window = overlay.hoveredWindow {
                let rect = local(window.frame)
                NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
                rect.fill()
                NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
                let border = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
                border.lineWidth = 2
                border.stroke()
            }
            drawHint()
        }
    }

    private func drawHint() {
        guard let overlay, let window,
              NSMouseInRect(overlay.pointer, window.frame, false) else { return }
        let text = overlay.mode == .area
            ? "\(overlay.verb): drag over an area · Space for a window · Return for the whole screen · Esc to cancel"
            : "\(overlay.verb): click a window · Space for an area · Esc to cancel"
        let point = CGPoint(x: bounds.midX, y: bounds.minY + 60)
        drawLabel(text, centeredAt: point)
    }

    private func attributed(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ])
    }

    private func drawPill(_ string: NSAttributedString, in rect: CGRect) {
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        string.draw(at: CGPoint(x: rect.minX + 10, y: rect.minY + (rect.height - string.size().height) / 2))
    }

    private func drawLabel(_ text: String, near corner: CGPoint) {
        let string = attributed(text)
        let size = CGSize(width: string.size().width + 20, height: 24)
        var rect = CGRect(x: corner.x - size.width, y: corner.y - size.height - 6, width: size.width, height: size.height)
        if rect.minY < bounds.minY + 4 { rect.origin.y = corner.y + 6 }
        rect.origin.x = max(bounds.minX + 4, rect.minX)
        drawPill(string, in: rect)
    }

    private func drawLabel(_ text: String, centeredAt point: CGPoint) {
        let string = attributed(text)
        let size = CGSize(width: string.size().width + 20, height: 26)
        drawPill(string, in: CGRect(x: point.x - size.width / 2, y: point.y, width: size.width, height: size.height))
    }
}

/// A thin frame drawn around the area being recorded. It belongs to NotchShelf, which every
/// recording leaves out, so it never shows up in the video.
@MainActor
final class RecordingFrame {
    private var panel: NSPanel?

    func show(around rect: CGRect) {
        let outset = rect.insetBy(dx: -3, dy: -3)
        let panel = NSPanel(contentRect: outset, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: CGRect(origin: .zero, size: outset.size))
        view.wantsLayer = true
        view.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
        view.layer?.borderWidth = 2
        view.layer?.cornerRadius = 3
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}
