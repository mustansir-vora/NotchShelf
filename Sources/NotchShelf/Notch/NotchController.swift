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
    /// Opened from the menu bar: stay open until the pointer visits it or the user clicks elsewhere.
    private var pinned = false
    private var screenFrame: NSRect = .zero

    private let panelSize = CGSize(width: 820, height: 330)

    func start() {
        let rootView = NotchRootView(vm: vm, model: AppModel.shared)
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
    func debugPointer(_ point: NSPoint) { updatePointer(point) }
    func debugDrag(began: Bool, at point: NSPoint) {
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

    func expand(tab: NotchTab? = nil, pin: Bool = false) {
        expandTask?.cancel()
        collapseTask?.cancel()
        if let tab { vm.tab = tab }
        if pin { pinned = true }
        guard vm.state != .expanded else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            vm.state = .expanded
        }
        panel.ignoresMouseEvents = false
        Haptics.play(.levelChange)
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
        updatePointer(NSEvent.mouseLocation)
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
            self.expand(tab: self.hoverTab)
        }
    }

    private func scheduleCollapse() {
        guard collapseTask == nil else { return }
        collapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, !Task.isCancelled else { return }
            self.collapseTask = nil
            if self.canAutoCollapse && !self.expandedZone.contains(NSEvent.mouseLocation) {
                self.collapse()
            }
        }
    }

    /// The view hovering opens: Home by default, otherwise the last one used.
    private var hoverTab: NotchTab {
        if settings.hoverOpensHome && settings.homeEnabled { return .home }
        if settings.isEnabled(vm.tab) { return vm.tab }
        return NotchTab.allCases.first { settings.isEnabled($0) } ?? .home
    }

    private var canAutoCollapse: Bool { lockCount == 0 && !outgoingDrag && !pinned }

    private var expandedZone: NSRect { visibleRect.insetBy(dx: -14, dy: -14) }

    func lockInteraction() { lockCount += 1 }

    func unlockInteraction() {
        lockCount = max(0, lockCount - 1)
        updatePointer(NSEvent.mouseLocation)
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
        updatePointer(NSEvent.mouseLocation)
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
        let point = NSEvent.mouseLocation
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            if vm.state == .collapsed, hoverZone.contains(point), event.type == .leftMouseDown {
                expand(tab: hoverTab)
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
        guard !fromOurShelf, settings.shelfEnabled else { return }
        vm.incomingDrag = true
        recomputeActivity()
    }

    private func dragMoved(to point: NSPoint) {
        updatePointer(point)
        guard vm.incomingDrag else { return }
        if vm.state == .collapsed {
            var zone = visibleRect.insetBy(dx: -70, dy: -45)
            zone.size.height = screenFrame.maxY - zone.minY
            if zone.contains(point) { expand(tab: .shelf) }
        }
    }

    private func dragEnded() {
        vm.incomingDrag = false
        vm.dropZone = nil
        recomputeActivity()
        updatePointer(NSEvent.mouseLocation)
    }

    private func configureDrops() {
        container.dragOperation = { [weak self] info, point in
            guard let self, self.settings.shelfEnabled else { return [] }
            let fromShelf = (info.draggingSource as? FileDragSourceView)?.store === AppModel.shared.shelf
            let overAirDrop = self.settings.airDropZone && self.vm.airDropFrame.contains(point)
            if self.vm.state == .collapsed { self.expand(tab: .shelf) }
            let zone: NotchViewModel.DropZone?
            if fromShelf {
                // Shelf files can only be dropped on AirDrop (they're already stored).
                zone = overAirDrop ? .airDrop : nil
            } else {
                if !self.vm.incomingDrag { self.vm.incomingDrag = true }
                zone = overAirDrop ? .airDrop : .shelf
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
            self.vm.dropZone = nil
            self.vm.incomingDrag = false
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
                self.vm.tab = .shelf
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
        } else if vm.incomingDrag && settings.shelfEnabled {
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
        updatePointer(NSEvent.mouseLocation)
    }
}
