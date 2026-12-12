import AppKit
import Combine
import SwiftUI

/// Borderless panel that sits above the menu bar, over the notch.
final class NotchPanel: NSPanel {
    var allowsKey = true

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

/// Owns the notch window: placement on screen, hover/drag tracking, expand/collapse and drops.
@MainActor
final class NotchController {
    let vm = NotchViewModel()
    private let settings = AppSettings.shared
    private var panel: NotchPanel!
    private var container: DropContainerView!
    private var monitors: [Any] = []
    private var cancellables = Set<AnyCancellable>()
    private var expandTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    private var lockCount = 0
    private var outgoingDrag = false
    /// Set when files dragged from the shelf were dropped on our own AirDrop zone.
    private var outgoingSharedInternally = false
    /// A drag that began inside the open notch (a screenshot from the Capture tab, selected
    /// text) leaves the view alone until it has been taken out of the notch.
    private var dragStartedInNotch = false
    /// Opened from the menu bar: stay open until the pointer visits it or the user clicks elsewhere.
    private var pinned = false
    private var screenFrame: NSRect = .zero

    private var panelSize = CGSize(width: 820, height: 330)

    func start() {
        let rootView = NotchRootView(vm: vm, model: AppModel.shared).notchAccent()
        container = DropContainerView(rootView: rootView)
        panel = NotchPanel(contentRect: NSRect(origin: .zero, size: panelSize))
        panel.contentView = container
        panel.ignoresMouseEvents = true
        configureDrops()
        layoutForScreen()
        panel.orderFrontRegardless()

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.layoutForScreen() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.panel.orderFrontRegardless() }
            .store(in: &cancellables)

        installMouseMonitors()
        observeActivity()
    }

    var debugContentView: NSView? { panel.contentView }
    var debugScreenFrame: NSRect { screenFrame }
    var debugIgnoresMouse: Bool { panel.ignoresMouseEvents }
    /// Self-tests drive the pointer; while they do, the real mouse is ignored so moving it
    /// can't upset a test. `debugReleasePointer` hands control back.
    func debugPointer(_ point: NSPoint) {
        debugPointerLocation = point
        updatePointer(point)
    }
    func debugReleasePointer() { debugPointerLocation = nil }
    private var debugPointerLocation: NSPoint?
    private var pointerLocation: NSPoint { debugPointerLocation ?? NSEvent.mouseLocation }
    func debugDrag(began: Bool, at point: NSPoint) {
        debugPointerLocation = point
        if began { dragBegan() }
        dragMoved(to: point)
    }
    func debugDragEnded() { dragEnded() }

    // MARK: Placement

    /// Prefers the built-in display (the one with a notch); falls back to the main display.
    private var targetScreen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }

    func layoutForScreen() {
        guard let screen = targetScreen else { return }
        screenFrame = screen.frame
        let insets = screen.safeAreaInsets
        if insets.top > 0 {
            let left = screen.auxiliaryTopLeftArea?.width ?? 0
            let right = screen.auxiliaryTopRightArea?.width ?? 0
            let width = left > 0 && right > 0 ? screen.frame.width - left - right : 185
            vm.hasNotch = true
            vm.notchSize = CGSize(width: width, height: insets.top)
        } else {
            vm.hasNotch = false
            vm.notchSize = CGSize(width: 170, height: 30)
        }
        panelSize.width = max(820, (vm.widestExpandedWidth + 40).rounded(.up))
        let origin = NSPoint(x: screenFrame.midX - panelSize.width / 2, y: screenFrame.maxY - panelSize.height)
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
    }

    /// The notch's visible rectangle in screen coordinates (target size, ignoring animation).
    private var visibleRect: NSRect {
        let size = vm.currentSize
        return NSRect(x: screenFrame.midX - size.width / 2,
                      y: screenFrame.maxY - vm.topOffset - size.height,
                      width: size.width, height: size.height)
    }

    private var hoverZone: NSRect {
        var rect = vm.isIdleHidden
            ? NSRect(x: screenFrame.midX - vm.notchSize.width / 2, y: screenFrame.maxY - vm.notchSize.height - 6,
                     width: vm.notchSize.width, height: vm.notchSize.height + 6)
            : visibleRect
        rect = rect.insetBy(dx: -8, dy: -4)
        rect.size.height = screenFrame.maxY - rect.minY  // reach the very top edge
        return rect
    }

    // MARK: Expand / collapse

    /// `haptic` is for opening without a click (hovering, dragging a file over it): a click on a
    /// Force Touch trackpad is a haptic already, and a second one feels like a double click.
    func expand(tab: NotchTab? = nil, pin: Bool = false, haptic: Bool = false) {
        expandTask?.cancel()
        collapseTask?.cancel()
        if let tab { vm.tab = tab }
        if pin { pinned = true }
        guard vm.state != .expanded else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            vm.state = .expanded
        }
        panel.ignoresMouseEvents = false
        if haptic { Haptics.play(.levelChange) }
        AppModel.shared.shelf.prune()
    }

    func collapse() {
        expandTask?.cancel()
        collapseTask?.cancel()
        pinned = false
        guard vm.state != .collapsed else { return }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
            vm.state = .collapsed
            vm.dropZone = nil
        }
        relinquishKeyFocus()
        updatePointer(pointerLocation)
    }

    func toggle(tab: NotchTab) {
        if vm.isExpanded && vm.tab == tab { collapse() } else { expand(tab: tab, pin: true) }
    }

    /// A non-activating panel can hold keyboard focus; give it back when we collapse so
    /// typing never lands in a hidden search field.
    private func relinquishKeyFocus() {
        guard panel.isKeyWindow else { return }
        panel.allowsKey = false
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        panel.allowsKey = true
    }

    private func scheduleExpand() {
        expandTask?.cancel()
        let delay = settings.hoverDelay
        expandTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.vm.isHovering, NSEvent.pressedMouseButtons == 0 else { return }
            self.openToCurrent(haptic: true)
        }
    }

    private func scheduleCollapse() {
        guard collapseTask == nil else { return }
        collapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, !Task.isCancelled else { return }
            self.collapseTask = nil
            if self.canAutoCollapse && !self.expandedZone.contains(pointerLocation) {
                self.collapse()
            }
        }
    }

    /// Opens the notch (by hovering or clicking) at whatever is happening right now.
    func openToCurrent(haptic: Bool = false) {
        expand(tab: openingTarget.tab, haptic: haptic)
    }

    /// Where opening the notch lands. What's happening right now comes first, ranked the way
    /// the closed notch ranks it: a recording, dictation, a call, a timer or a coding agent
    /// opens that tool's tab, a conversion opens Convert and other file jobs the Shelf, music
    /// opens Home. With
    /// nothing happening, it's Home or the last view used, as set in Settings.
    var openingTarget: (tab: NotchTab, toolID: String?) {
        if let active = activeTarget { return active }
        if settings.hoverOpensHome && settings.homeEnabled { return (.home, nil) }
        if settings.isEnabled(vm.tab) { return (vm.tab, nil) }
        return (NotchTab.leftTabs.first { settings.isEnabled($0) } ?? .home, nil)
    }

    /// The tab for what's happening right now, or nil when nothing is. HUDs (volume and the
    /// like), the always-on CPU readout and the shelf's item count don't count: they're
    /// not something to go to.
    var activeTarget: (tab: NotchTab, toolID: String?)? {
        var candidates: [(priority: Int, tab: NotchTab, toolID: String?)] = []
        if let tool = ToolCenter.shared.topActivity, tool.priority > ActivityPriority.stats {
            if tool.toolID == "fileJob" {
                // Conversions show their progress in the Convert tab's job list; other file jobs
                // end up on the Shelf.
                if ConvertQueue.shared.isBusy && settings.isEnabled(.convert) {
                    candidates.append((tool.priority, .convert, "convert"))
                } else if settings.shelfEnabled {
                    candidates.append((tool.priority, .shelf, nil))
                }
            } else if let tab = NotchTab.tab(forTool: tool.toolID), settings.isEnabled(tab) {
                candidates.append((tool.priority, tab, tool.toolID))
            }
        }
        if settings.mediaEnabled && settings.homeEnabled && AppModel.shared.media.isPlaying {
            candidates.append((ActivityPriority.media, .home, nil))
        }
        guard let best = candidates.max(by: { $0.priority < $1.priority }) else { return nil }
        return (best.tab, best.toolID)
    }

    private var canAutoCollapse: Bool { lockCount == 0 && !outgoingDrag && !pinned }

    private var expandedZone: NSRect { visibleRect.insetBy(dx: -14, dy: -14) }

    func lockInteraction() { lockCount += 1 }

    func unlockInteraction() {
        lockCount = max(0, lockCount - 1)
        updatePointer(pointerLocation)
    }

    func beginOutgoingDrag() {
        outgoingDrag = true
        outgoingSharedInternally = false
    }

    /// Returns true if the files went to our own AirDrop zone (so they stay on the shelf).
    @discardableResult
    func endOutgoingDrag() -> Bool {
        outgoingDrag = false
        let shared = outgoingSharedInternally
        outgoingSharedInternally = false
        updatePointer(pointerLocation)
        return shared
    }

    // MARK: Pointer tracking

    private func installMouseMonitors() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown]
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: false) }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, local: true) }
            return event
        }
        monitors = [global as Any, local as Any]

        let drags = AppModel.shared.dragMonitor
        drags.onDragBegan = { [weak self] in self?.dragBegan() }
        drags.onDragMoved = { [weak self] point in self?.dragMoved(to: point) }
        drags.onDragEnded = { [weak self] in self?.dragEnded() }
    }

    private func handle(_ event: NSEvent, local: Bool) {
        let point = pointerLocation
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            if vm.state == .collapsed, hoverZone.contains(point), event.type == .leftMouseDown {
                if case .tool(let activity) = vm.activity, activity.handlesClick {
                    ToolCenter.shared.activityClicked(activity)
                } else {
                    openToCurrent()
                }
                return
            }
            if vm.state == .expanded, !local, !expandedZone.contains(point), lockCount == 0 {
                // Clicked somewhere else on screen.
                collapse()
                return
            }
        }
        updatePointer(point)
    }

    private func updatePointer(_ point: NSPoint) {
        switch vm.state {
        case .collapsed:
            let inside = hoverZone.contains(point)
            panel.ignoresMouseEvents = !inside
            guard inside != vm.isHovering else { return }
            vm.isHovering = inside
            if inside {
                if settings.expandOnHover && NSEvent.pressedMouseButtons == 0 { scheduleExpand() }
            } else {
                expandTask?.cancel()
            }
        case .expanded:
            let inside = expandedZone.contains(point)
            panel.ignoresMouseEvents = !visibleRect.insetBy(dx: -4, dy: -4).contains(point)
            vm.isHovering = inside
            if inside {
                pinned = false
                collapseTask?.cancel()
                collapseTask = nil
            } else if canAutoCollapse {
                scheduleCollapse()
            }
        }
    }

    // MARK: Drags arriving from elsewhere

    private func dragBegan() {
        let fromOurShelf = outgoingDrag
        let point = pointerLocation
        guard !fromOurShelf, takesDrops else { return }
        dragStartedInNotch = vm.isExpanded && visibleRect.contains(point)
        vm.dragTab = nil
        vm.incomingDrag = true
        if vm.state == .collapsed { updateDragTarget(at: point) }
        recomputeActivity()
    }

    private func dragMoved(to point: NSPoint) {
        updatePointer(point)
        guard vm.incomingDrag else { return }
        var zone = visibleRect.insetBy(dx: -70, dy: -45)
        zone.size.height = screenFrame.maxY - zone.minY
        let near = zone.contains(point)
        // While the notch is closed the side only lights up its half of the drag hint; an open
        // notch changes view only once the drag comes near it.
        if vm.state == .collapsed || near { updateDragTarget(at: point) }
        if vm.state == .collapsed && near && vm.dragTab != nil { expand() }
    }

    private func dragEnded() {
        vm.incomingDrag = false
        vm.dragTab = nil
        vm.dropZone = nil
        dragStartedInNotch = false
        recomputeActivity()
        updatePointer(pointerLocation)
    }

    /// Where a file drag at `x` (screen coordinates) goes: the shelf left of the camera's
    /// centre, Convert right of it, matching where their tabs sit. With only one of them
    /// switched on, everything goes there. Once a side is picked, the pointer has to go
    /// `sideMargin` past the centre to change it, so resting on the line doesn't flicker.
    private func dragTarget(atX x: CGFloat, current: NotchTab?) -> NotchTab? {
        Self.dragTarget(offset: x - screenFrame.midX, current: current,
                        shelf: settings.shelfEnabled, convert: settings.isEnabled(.convert))
    }

    /// `offset` is the pointer's distance right of the camera's centre (negative is left).
    static func dragTarget(offset: CGFloat, current: NotchTab?, shelf: Bool, convert: Bool) -> NotchTab? {
        guard shelf && convert else { return shelf ? .shelf : convert ? .convert : nil }
        switch current {
        case .shelf?: return offset > sideMargin ? .convert : .shelf
        case .convert?: return offset < -sideMargin ? .shelf : .convert
        default: return offset < 0 ? .shelf : .convert
        }
    }

    static let sideMargin: CGFloat = 12

    /// Dropped files have somewhere to go: the shelf or Convert is switched on.
    private var takesDrops: Bool { settings.shelfEnabled || settings.isEnabled(.convert) }

    /// Points the incoming drag at the shelf or Convert for where it is now.
    private func updateDragTarget(at point: NSPoint) {
        if dragStartedInNotch {
            guard !expandedZone.contains(point) else { return }
            dragStartedInNotch = false
        }
        let target = dragTarget(atX: point.x, current: vm.dragTab)
        if vm.dragTab != target { vm.dragTab = target }
    }

    private func configureDrops() {
        container.dragOperation = { [weak self] info, point in
            guard let self else { return [] }
            let fromShelf = (info.draggingSource as? FileDragSourceView)?.store === AppModel.shared.shelf
            let overAirDrop = self.settings.airDropZone && self.vm.airDropFrame.contains(point)
            if !fromShelf {
                guard self.takesDrops else { return [] }
                if !self.vm.incomingDrag { self.vm.incomingDrag = true }
                // `point` is in the panel's top-left coordinates.
                let frame = self.panel.frame
                self.updateDragTarget(at: NSPoint(x: frame.minX + point.x, y: frame.maxY - point.y))
            }
            if self.vm.state == .collapsed { self.expand(haptic: true) }
            let zone: NotchViewModel.DropZone?
            switch self.vm.visibleTab {
            case .convert:
                zone = .convert
            case .shelf:
                // Shelf files can only be dropped on AirDrop (they're already stored).
                zone = overAirDrop ? .airDrop : fromShelf ? nil : .shelf
            default:
                // A drag that began in this view (a screenshot from the Capture tab) has
                // nowhere to go until it's taken out of the notch.
                zone = nil
            }
            if self.vm.dropZone != zone {
                self.vm.dropZone = zone
                if zone != nil { Haptics.play(.alignment) }
            }
            return zone == nil ? [] : .copy
        }
        container.onDragExit = { [weak self] in self?.vm.dropZone = nil }
        container.onDrop = { [weak self] info, point in
            guard let self else { return false }
            let fromShelf = (info.draggingSource as? FileDragSourceView)?.store === AppModel.shared.shelf
            let toAirDrop = self.settings.airDropZone && self.vm.airDropFrame.contains(point)
            let pasteboard = info.draggingPasteboard
            let target = self.vm.visibleTab
            let toConvert = target == .convert
            if target == .shelf || target == .convert { self.vm.tab = target }
            self.vm.dropZone = nil
            self.vm.incomingDrag = false
            self.vm.dragTab = nil
            if toConvert {
                // Files go to the Convert tab; shelf files are used where they are.
                if fromShelf, let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
                    Haptics.play(.levelChange)
                    ToolCenter.shared.convert.add(urls)
                    return true
                }
                DropImporter.importItems(from: pasteboard) { urls in
                    guard !urls.isEmpty else { return }
                    Haptics.play(.levelChange)
                    ToolCenter.shared.convert.add(urls)
                }
                return true
            }
            if fromShelf {
                guard toAirDrop,
                      let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                                        options: [.urlReadingFileURLsOnly: true]) as? [URL],
                      !urls.isEmpty else { return false }
                self.outgoingSharedInternally = true
                Haptics.play(.levelChange)
                FileActions.airDrop(urls)
                return true
            }
            DropImporter.importItems(from: pasteboard) { urls in
                guard !urls.isEmpty else { return }
                Haptics.play(.levelChange)
                if toAirDrop {
                    FileActions.airDrop(urls)
                } else {
                    AppModel.shared.shelf.add(urls)
                }
            }
            return true
        }
    }

    // MARK: Live activities

    private func observeActivity() {
        let model = AppModel.shared
        let triggers: [AnyPublisher<Void, Never>] = [
            HUDCenter.shared.$current.map { _ in () }.eraseToAnyPublisher(),
            model.media.$info.map { _ in () }.eraseToAnyPublisher(),
            model.shelf.$items.map { _ in () }.eraseToAnyPublisher(),
            ToolCenter.shared.$activities.map { _ in () }.eraseToAnyPublisher(),
            settings.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(triggers)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.recomputeActivity() }
            .store(in: &cancellables)
        recomputeActivity()
    }

    func recomputeActivity() {
        let model = AppModel.shared
        let next: NotchViewModel.Activity
        if let event = HUDCenter.shared.current {
            next = .hud(event)
        } else if vm.incomingDrag {
            next = .dragHint
        } else {
            // Otherwise the most urgent of: tools' live activities, music, the shelf count.
            var candidates: [(priority: Int, activity: NotchViewModel.Activity)] = []
            if let tool = ToolCenter.shared.topActivity {
                candidates.append((tool.priority, .tool(tool)))
            }
            if settings.mediaEnabled && settings.mediaLiveActivity && model.media.isPlaying {
                candidates.append((ActivityPriority.media, .media))
            }
            if settings.shelfEnabled && settings.showShelfBadge && !model.shelf.items.isEmpty {
                candidates.append((ActivityPriority.shelf, .shelf(model.shelf.items.count)))
            }
            next = candidates.max { $0.priority < $1.priority }?.activity ?? .none
        }
        guard next != vm.activity else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.78)) {
            vm.activity = next
        }
        updatePointer(pointerLocation)
    }
}
