import AppKit

/// Watches for drag-and-drop sessions anywhere on screen and detects the "jiggle"
/// gesture (shaking the pointer left and right while dragging).
///
/// Global mouse-dragged events aren't reliably delivered while another app runs a drag
/// session, so while the button is down we poll the pointer and the drag pasteboard.
@MainActor
final class DragMonitor {
    var onDragBegan: (() -> Void)?
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?
    var onJiggle: ((NSPoint) -> Void)?

    private(set) var isDragging = false
    private var downChangeCount = 0
    private var timer: Timer?
    private var monitors: [Any] = []

    // Jiggle detection state
    private var lastX: CGFloat?
    private var direction: CGFloat = 0
    private var travel: CGFloat = 0
    private var reversals: [Date] = []
    private var lastJiggle = Date.distantPast

    func start() {
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDown() }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.mouseDown() }
            return event
        }
        monitors = [global as Any, local as Any]
    }

    private func mouseDown() {
        downChangeCount = NSPasteboard(name: .drag).changeCount
        resetJiggle()
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            finish()
            return
        }
        if !isDragging {
            let pasteboard = NSPasteboard(name: .drag)
            guard pasteboard.changeCount != downChangeCount, !(pasteboard.types ?? []).isEmpty else { return }
            isDragging = true
            onDragBegan?()
        }
        let point = NSEvent.mouseLocation
        onDragMoved?(point)
        detectJiggle(at: point)
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        if isDragging {
            isDragging = false
            onDragEnded?()
        }
    }

    private func resetJiggle() {
        lastX = nil
        direction = 0
        travel = 0
        reversals.removeAll()
    }

    private func detectJiggle(at point: NSPoint) {
        defer { lastX = point.x }
        guard let lastX else { return }
        let dx = point.x - lastX
        guard abs(dx) >= 1 else { return }
        let now = Date()
        let newDirection: CGFloat = dx > 0 ? 1 : -1
        if newDirection == direction {
            travel += abs(dx)
        } else {
            if travel >= 28 { reversals.append(now) }
            direction = newDirection
            travel = abs(dx)
        }
        reversals.removeAll { now.timeIntervalSince($0) > 0.9 }
        if reversals.count >= AppSettings.shared.jiggleReversalsNeeded, now.timeIntervalSince(lastJiggle) > 0.8 {
            reversals.removeAll()
            lastJiggle = now
            onJiggle?(point)
        }
    }
}
