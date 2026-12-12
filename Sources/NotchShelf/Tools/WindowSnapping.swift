import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

/// A place a window can be snapped to.
enum SnapZone: String, CaseIterable, Identifiable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, centerThird, lastThird, firstTwoThirds, lastTwoThirds
    case maximize, center

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftHalf: return "Left half"
        case .rightHalf: return "Right half"
        case .topHalf: return "Top half"
        case .bottomHalf: return "Bottom half"
        case .topLeft: return "Top left quarter"
        case .topRight: return "Top right quarter"
        case .bottomLeft: return "Bottom left quarter"
        case .bottomRight: return "Bottom right quarter"
        case .firstThird: return "First third"
        case .centerThird: return "Center third"
        case .lastThird: return "Last third"
        case .firstTwoThirds: return "First two thirds"
        case .lastTwoThirds: return "Last two thirds"
        case .maximize: return "Fill the screen"
        case .center: return "Center"
        }
    }

    /// The zone as fractions of the screen, origin at the top left (for drawing icons).
    /// Thirds are columns on a landscape screen.
    var unitRect: CGRect {
        switch self {
        case .leftHalf: return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf: return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .topHalf: return CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf: return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeft: return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight: return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft: return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight: return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .firstThird: return CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1)
        case .centerThird: return CGRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1)
        case .lastThird: return CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1)
        case .firstTwoThirds: return CGRect(x: 0, y: 0, width: 2.0 / 3, height: 1)
        case .lastTwoThirds: return CGRect(x: 1.0 / 3, y: 0, width: 2.0 / 3, height: 1)
        case .maximize: return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .center: return CGRect(x: 0.2, y: 0.15, width: 0.6, height: 0.7)
        }
    }

    private var isThird: Bool {
        [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds].contains(self)
    }

    /// Where a window goes, in Cocoa coordinates. `visible` is the screen's visible frame
    /// (without the menu bar and Dock); `current` is the window's frame now, used by Center.
    /// `gap` is the space between windows and around the screen's edges.
    func frame(in visible: CGRect, current: CGRect, gap: CGFloat = 0) -> CGRect {
        let outer = visible.insetBy(dx: gap / 2, dy: gap / 2)
        if self == .center {
            let width = min(current.width, visible.width - gap * 2)
            let height = min(current.height, visible.height - gap * 2)
            return CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2,
                          width: width, height: height).integral
        }
        var unit = unitRect
        // Thirds become rows on a portrait screen.
        if isThird && visible.height > visible.width {
            unit = CGRect(x: unit.minY, y: unit.minX, width: unit.height, height: unit.width)
        }
        // unitRect has its origin at the top; Cocoa's is at the bottom.
        let rect = CGRect(x: outer.minX + unit.minX * outer.width,
                          y: outer.maxY - unit.maxY * outer.height,
                          width: unit.width * outer.width,
                          height: unit.height * outer.height)
        return rect.insetBy(dx: gap / 2, dy: gap / 2).integral
    }

    /// The zone for a window dragged to `point` (Cocoa coordinates) on a screen whose full
    /// frame is `screen`, or nil away from the edges.
    static func forDrag(at point: CGPoint, screen: CGRect, edge: CGFloat = 5, corner: CGFloat = 36) -> SnapZone? {
        let left = point.x <= screen.minX + edge
        let right = point.x >= screen.maxX - edge - 1
        let top = point.y >= screen.maxY - edge - 1
        let bottom = point.y <= screen.minY + edge
        let nearTop = point.y >= screen.maxY - corner
        let nearBottom = point.y <= screen.minY + corner
        let nearLeft = point.x <= screen.minX + corner
        let nearRight = point.x >= screen.maxX - corner
        if (left && nearTop) || (top && nearLeft) { return .topLeft }
        if (right && nearTop) || (top && nearRight) { return .topRight }
        if (left && nearBottom) || (bottom && nearLeft) { return .bottomLeft }
        if (right && nearBottom) || (bottom && nearRight) { return .bottomRight }
        if left { return .leftHalf }
        if right { return .rightHalf }
        if top { return .maximize }
        if bottom {
            let third = (point.x - screen.minX) / screen.width
            return third < 1.0 / 3 ? .firstThird : third < 2.0 / 3 ? .centerThird : .lastThird
        }
        return nil
    }

    /// Keyboard shortcuts: Control-Option plus a key, a layout many Mac window tools share.
    var defaultShortcut: Shortcut? {
        let mods = controlKey | optionKey
        func key(_ code: Int, _ name: String) -> Shortcut { Shortcut(keyCode: code, modifiers: mods, display: "⌃⌥\(name)") }
        switch self {
        case .leftHalf: return key(kVK_LeftArrow, "←")
        case .rightHalf: return key(kVK_RightArrow, "→")
        case .topHalf: return key(kVK_UpArrow, "↑")
        case .bottomHalf: return key(kVK_DownArrow, "↓")
        case .topLeft: return key(kVK_ANSI_U, "U")
        case .topRight: return key(kVK_ANSI_I, "I")
        case .bottomLeft: return key(kVK_ANSI_J, "J")
        case .bottomRight: return key(kVK_ANSI_K, "K")
        case .firstThird: return key(kVK_ANSI_D, "D")
        case .centerThird: return key(kVK_ANSI_F, "F")
        case .lastThird: return key(kVK_ANSI_G, "G")
        case .firstTwoThirds: return key(kVK_ANSI_E, "E")
        case .lastTwoThirds: return key(kVK_ANSI_T, "T")
        case .maximize: return key(kVK_Return, "↩")
        case .center: return key(kVK_ANSI_C, "C")
        }
    }
}

/// Reads and moves other apps' windows through the Accessibility API.
enum WindowMover {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// The focused window of the frontmost app.
    static func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        guard let window = copy(element, kAXFocusedWindowAttribute),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return (window as! AXUIElement)
    }

    /// The window under a point (Cocoa coordinates).
    static func window(at point: CGPoint) -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
        let cg = CGPoint(x: point.x, y: ScreenGeometry.mainHeight - point.y)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(cg.x), Float(cg.y), &hit) == .success,
              var element = hit else { return nil }
        for _ in 0..<12 {
            if role(of: element) == kAXWindowRole { return element }
            if let window = copy(element, kAXWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() {
                return (window as! AXUIElement)
            }
            guard let parent = copy(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            element = parent as! AXUIElement
        }
        return nil
    }

    static func role(of element: AXUIElement) -> String? { copy(element, kAXRoleAttribute) as? String }

    static func pid(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }

    /// The window's frame in Cocoa coordinates.
    static func frame(of window: AXUIElement) -> CGRect? {
        guard let positionValue = copy(window, kAXPositionAttribute), let sizeValue = copy(window, kAXSizeAttribute)
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return ScreenGeometry.cocoa(fromCG: CGRect(origin: position, size: size))
    }

    /// Moves and resizes a window. Returns the frame it actually ended up with, since some
    /// windows have a minimum or fixed size.
    @discardableResult
    static func setFrame(_ frame: CGRect, of window: AXUIElement) -> CGRect? {
        let cg = ScreenGeometry.cg(fromCocoa: frame)
        let app = AXUIElementCreateApplication(pid(of: window))
        // Some apps animate every change while this is on, which makes snapping slow.
        let enhanced = copy(app, "AXEnhancedUserInterface") as? Bool ?? false
        if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        defer {
            if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        }
        var size = cg.size
        var origin = cg.origin
        // Size, then position, then size again: a window moving to another screen can be
        // limited by the screen it started on.
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) }
        if let value = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) }
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) }
        return self.frame(of: window)
    }

    private static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }
}

/// Window snapping: drag a window to an edge or corner, or use a shortcut.
@MainActor
final class WindowSnapTool: NotchTool {
    private let settings = AppSettings.shared
    private var monitors: [Any] = []
    private let preview = SnapPreview()
    /// Frames from before NotchShelf snapped a window, so it can be put back.
    private var savedFrames: [(window: AXUIElement, frame: CGRect)] = []

    // The drag being tracked.
    private var dragWindow: AXUIElement?
    private var dragStartPoint: CGPoint = .zero
    private var dragStartFrame: CGRect = .zero
    private var dragChecks = 0
    private var isDraggingWindow = false
    private var dragZone: SnapZone?
    private var awaitingDrag = false

    init() {
        super.init(id: "snap", title: "Window snapping", symbol: "rectangle.split.2x1",
                   summary: "Drag a window to an edge or corner to fill half, a quarter or a third of the screen, or use a shortcut.")
    }

    override var permissions: [PermissionKind] { [.accessibility] }

    func registerShortcuts() {
        let active: () -> Bool = { [weak self] in self?.isRunning ?? false }
        for zone in SnapZone.allCases {
            ShortcutCenter.shared.register(.init(
                id: "snap.\(zone.rawValue)", title: zone.title, defaultShortcut: zone.defaultShortcut,
                isActive: active, handler: { [weak self] in self?.snapFocusedWindow(to: zone) }))
        }
        ShortcutCenter.shared.register(.init(
            id: "snap.restore", title: "Restore the window's size",
            defaultShortcut: Shortcut(keyCode: kVK_Delete, modifiers: controlKey | optionKey, display: "⌃⌥⌫"),
            isActive: active, handler: { [weak self] in self?.restoreFocusedWindow() }))
    }

    override func start() {
        super.start()
        updateMonitors()
    }

    override func stop() {
        removeMonitors()
        preview.hide()
        super.stop()
    }

    override func settingsChanged() { updateMonitors() }

    private func updateMonitors() {
        if settings.snapByDragging { if monitors.isEmpty { addMonitors() } } else { removeMonitors() }
    }

    private func addMonitors() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event.type) }
        }) {
            monitors.append(global)
        }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        endDrag()
    }

    // MARK: Snapping

    /// Snaps the frontmost app's focused window. Used by shortcuts and the notch's buttons.
    func snapFocusedWindow(to zone: SnapZone) {
        guard WindowMover.isTrusted else {
            PermissionKind.accessibility.request()
            return
        }
        guard let window = WindowMover.focusedWindow() else {
            HUDCenter.shared.message("No window to move", symbol: "macwindow")
            return
        }
        snap(window, to: zone)
    }

    /// Moves a window into a zone on the screen it's mostly on. Returns its new frame.
    @discardableResult
    func snap(_ window: AXUIElement, to zone: SnapZone, on screen: NSScreen? = nil, savedFrame: CGRect? = nil) -> CGRect? {
        guard let current = WindowMover.frame(of: window) else { return nil }
        let target = screen ?? Self.screen(for: current)
        guard let target else { return nil }
        let frame = zone.frame(in: target.visibleFrame, current: current, gap: CGFloat(settings.snapGap))
        if !savedFrames.contains(where: { CFEqual($0.window, window) }) {
            savedFrames.append((window, savedFrame ?? current))
            if savedFrames.count > 40 { savedFrames.removeFirst() }
        }
        Haptics.play(.alignment)
        return WindowMover.setFrame(frame, of: window)
    }

    func restoreFocusedWindow() {
        guard WindowMover.isTrusted, let window = WindowMover.focusedWindow() else { return }
        restore(window)
    }

    @discardableResult
    func restore(_ window: AXUIElement) -> CGRect? {
        guard let index = savedFrames.firstIndex(where: { CFEqual($0.window, window) }) else { return nil }
        let frame = savedFrames.remove(at: index).frame
        return WindowMover.setFrame(frame, of: window)
    }

    func savedFrame(of window: AXUIElement) -> CGRect? {
        savedFrames.first { CFEqual($0.window, window) }?.frame
    }

    /// The screen showing most of a frame.
    static func screen(for frame: CGRect) -> NSScreen? {
        NSScreen.screens.max { a, b in
            let areaA = a.frame.intersection(frame)
            let areaB = b.frame.intersection(frame)
            return areaA.width * areaA.height < areaB.width * areaB.height
        } ?? NSScreen.main
    }

    // MARK: Dragging

    private func handle(_ type: NSEvent.EventType) {
        let point = NSEvent.mouseLocation
        switch type {
        case .leftMouseDown:
            // Just note where the press was: which window is under it is only asked once the
            // pointer actually drags, so ordinary clicks cost nothing.
            endDrag()
            dragStartPoint = point
            awaitingDrag = WindowMover.isTrusted
        case .leftMouseDragged:
            dragged(to: point)
        case .leftMouseUp:
            if isDraggingWindow, let zone = dragZone, let window = dragWindow {
                let screen = ScreenGeometry.screen(containing: point)
                let saved = dragStartFrame
                // Let the window server finish its own move first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.snap(window, to: zone, on: screen, savedFrame: saved)
                }
            }
            endDrag()
        default:
            break
        }
    }

    private func dragged(to point: CGPoint) {
        if awaitingDrag {
            guard hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y) > 3 else { return }
            awaitingDrag = false
            guard let window = WindowMover.window(at: dragStartPoint), WindowMover.pid(of: window) != getpid(),
                  let frame = WindowMover.frame(of: window) else { return }
            dragWindow = window
            dragStartFrame = frame
            return
        }
        guard let window = dragWindow else { return }
        if !isDraggingWindow {
            // Work out whether this drag is moving the window, or selecting text, resizing…
            guard hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y) > 4 else { return }
            dragChecks += 1
            guard dragChecks <= 12, let frame = WindowMover.frame(of: window) else {
                if dragChecks > 12 { dragWindow = nil }
                return
            }
            let moved = frame.origin != dragStartFrame.origin
            let sameSize = abs(frame.width - dragStartFrame.width) < 1 && abs(frame.height - dragStartFrame.height) < 1
            guard moved && sameSize else { return }
            isDraggingWindow = true
            restoreSizeWhileDragging(window, frame: frame, pointer: point)
        }
        guard let screen = ScreenGeometry.screen(containing: point) else { return }
        let zone = SnapZone.forDrag(at: point, screen: screen.frame)
        guard zone != dragZone else { return }
        dragZone = zone
        if let zone {
            let current = WindowMover.frame(of: window) ?? dragStartFrame
            preview.show(zone.frame(in: screen.visibleFrame, current: current, gap: CGFloat(settings.snapGap)))
        } else {
            preview.hide()
        }
    }

    /// A snapped window dragged away goes back to the size it had before, keeping the
    /// pointer at the same spot along its title bar.
    private func restoreSizeWhileDragging(_ window: AXUIElement, frame: CGRect, pointer: CGPoint) {
        guard settings.snapRestoreOnDrag,
              let index = savedFrames.firstIndex(where: { CFEqual($0.window, window) }) else { return }
        let saved = savedFrames.remove(at: index).frame
        let fraction = (pointer.x - frame.minX) / max(1, frame.width)
        let origin = CGPoint(x: pointer.x - saved.width * fraction, y: frame.maxY - saved.height)
        WindowMover.setFrame(CGRect(origin: origin, size: saved.size), of: window)
        dragStartFrame = CGRect(origin: origin, size: saved.size)
    }

    var isPreviewShowing: Bool { preview.shownFrame != nil }

    private func endDrag() {
        awaitingDrag = false
        dragWindow = nil
        dragChecks = 0
        isDraggingWindow = false
        dragZone = nil
        preview.hide()
    }

    /// Whether macOS's own edge tiling is on too (macOS 15 and later), which would fight
    /// with drag snapping.
    static var systemTilingIsOn: Bool {
        guard #available(macOS 15.0, *) else { return false }
        return UserDefaults(suiteName: "com.apple.WindowManager")?.object(forKey: "EnableTilingByEdgeDrag") as? Bool ?? true
    }

    override func makeSettings() -> AnyView? { AnyView(SnapSettings()) }
}

/// The translucent box showing where a dragged window will go.
@MainActor
final class SnapPreview {
    private var panel: NSPanel?

    private(set) var shownFrame: CGRect?

    func show(_ frame: CGRect) {
        let panel = self.panel ?? makePanel(frame)
        self.panel = panel
        shownFrame = frame
        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        shownFrame = nil
        panel?.orderOut(nil)
    }

    private func makePanel(_ frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 2
        effect.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        let tint = NSView()
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
        tint.autoresizingMask = [.width, .height]
        effect.addSubview(tint)
        panel.contentView = effect
        tint.frame = effect.bounds
        return panel
    }
}

// MARK: - Views

/// A tiny screen with the zone filled in.
struct SnapGlyph: View {
    let zone: SnapZone
    var height: CGFloat = 24

    var body: some View {
        GeometryReader { geo in
            let inner = CGRect(origin: .zero, size: geo.size).insetBy(dx: 2, dy: 2)
            let unit = zone.unitRect
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.08))
                RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.3), lineWidth: 1)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.accentColor.opacity(0.9))
                    .frame(width: max(2, unit.width * inner.width - 1), height: max(2, unit.height * inner.height - 1))
                    .offset(x: inner.minX + unit.minX * inner.width + 0.5, y: inner.minY + unit.minY * inner.height + 0.5)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .contentShape(Rectangle())
    }
}

private struct SnapSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Toggle("Snap windows dragged to a screen edge or corner", isOn: $settings.snapByDragging)
        if settings.snapByDragging && WindowSnapTool.systemTilingIsOn {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("macOS also tiles windows dragged to an edge. Turn off \"Drag windows to screen edges to tile\" in Desktop & Dock so the two don't clash.")
                    .font(.callout)
                Spacer()
                Button("Open") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!)
                }
            }
        }
        Toggle("Put a window back to its size when it's dragged away", isOn: $settings.snapRestoreOnDrag)
        Stepper("Gap between windows: \(settings.snapGap) pt", value: $settings.snapGap, in: 0...40, step: 2)
        DisclosureGroup("Keyboard shortcuts") {
            ForEach(SnapZone.allCases) { zone in
                LabeledContent(zone.title) { ShortcutRecorder(actionID: "snap.\(zone.rawValue)") }
            }
            LabeledContent("Restore the window's size") { ShortcutRecorder(actionID: "snap.restore") }
        }
    }
}
