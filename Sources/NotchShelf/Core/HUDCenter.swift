import SwiftUI

enum HUDKind: Equatable {
    case volume(level: Float, muted: Bool)
    case brightness(level: Float)
    case battery(percent: Int, charging: Bool, pluggedIn: Bool)
    case capsLock(on: Bool)
    case message(symbol: String, text: String)

    /// HUDs of the same category replace each other without restarting the animation.
    var category: String {
        switch self {
        case .volume: return "volume"
        case .brightness: return "brightness"
        case .battery: return "battery"
        case .capsLock: return "caps"
        case .message: return "message"
        }
    }

    var isMessage: Bool {
        if case .message = self { return true }
        return false
    }
}

struct HUDEvent: Equatable {
    var id = UUID()
    var kind: HUDKind
}

/// Short-lived notifications shown in the collapsed notch ("live activities").
@MainActor
final class HUDCenter: ObservableObject {
    static let shared = HUDCenter()

    @Published private(set) var current: HUDEvent?
    private var hideTask: Task<Void, Never>?

    func show(_ kind: HUDKind, duration: TimeInterval = 1.6) {
        if let current, current.kind.category == kind.category {
            self.current = HUDEvent(id: current.id, kind: kind)
        } else {
            current = HUDEvent(kind: kind)
        }
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.current = nil
        }
    }

    func message(_ text: String, symbol: String = "checkmark.circle.fill", duration: TimeInterval = 1.8) {
        show(.message(symbol: symbol, text: text), duration: duration)
    }

    func dismiss() {
        hideTask?.cancel()
        current = nil
    }
}
