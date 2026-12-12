import SwiftUI

/// Observable state that drives the notch's SwiftUI views.
@MainActor
final class NotchViewModel: ObservableObject {
    enum State { case collapsed, expanded }

    enum Activity: Equatable {
        case none
        case hud(HUDEvent)
        case media
        case shelf(Int)
        case dragHint
        /// Something a tool shows (focus timer, agent status…).
        case tool(LiveActivity)
    }

    enum DropZone { case shelf, airDrop, convert }

    @Published var state: State = .collapsed
    @Published var tab: NotchTab = AppSettings.shared.lastTab {
        didSet { AppSettings.shared.lastTab = tab }
    }
    /// Size of the hardware notch (or of the virtual pill on Macs without one).
    @Published var notchSize = CGSize(width: 185, height: 32)
    @Published var hasNotch = true
    @Published var activity: Activity = .none
    @Published var isHovering = false
    /// True while something that isn't from our own shelf is being dragged anywhere on screen.
    @Published var incomingDrag = false
    /// Where a file dragged over the notch goes: the shelf (with AirDrop) when it's left of the
    /// camera's centre, Convert when it's right of it, as their tabs sit. Nil until the drag
    /// is near enough to say.
    @Published var dragTab: NotchTab?
    @Published var dropZone: DropZone?
    /// Frame of the AirDrop drop zone in hosting-view coordinates (top-left origin).
    @Published var airDropFrame: CGRect = .zero

    // MARK: Geometry

    var isExpanded: Bool { state == .expanded }

    /// Radius of the concave "ears" where the notch meets the top edge of the screen.
    var earRadius: CGFloat { hasNotch ? (isExpanded ? 14 : 7) : 0 }
    private let collapsedEar: CGFloat = 7

    var bottomRadius: CGFloat {
        if isExpanded { return 26 }
        return hasNotch ? 11 : collapsedSize.height / 2
    }

    var topOffset: CGFloat { hasNotch ? 0 : 5 }

    /// Height of the expanded header row, which sits beside the hardware notch.
    var headerHeight: CGFloat { hasNotch ? max(notchSize.height, 30) : 36 }

    var expandedSize: CGSize {
        let settings = AppSettings.shared
        return CGSize(width: expandedWidth(left: NotchTab.leftTabs.filter(settings.isEnabled).count,
                                           tools: NotchTab.toolTabs.filter(settings.isEnabled).count),
                      height: headerHeight + 196)
    }

    /// The widest the open notch can get, with every tab switched on. The window is made at
    /// least this wide so switching tools on never clips the notch.
    var widestExpandedWidth: CGFloat {
        expandedWidth(left: NotchTab.leftTabs.count, tools: NotchTab.toolTabs.count)
    }

    /// The open notch fits the widest side of the header: the tabs on the left, or the tool
    /// tabs, the shelf's three buttons and Settings on the right, on both sides of the camera.
    /// It keeps one width whichever tab is showing.
    private func expandedWidth(left: Int, tools: Int) -> CGFloat {
        let right = CGFloat(tools) * 32 + (tools > 0 ? 11 : 0) + 4 * 28
        let side = max(CGFloat(left) * 32, right)
        return max(720, notchSize.width + 530, notchSize.width + 16 + 2 * side + 52)
    }

    /// Width of the gap in the middle of the collapsed notch (the camera housing).
    var centerWidth: CGFloat {
        if hasNotch { return notchSize.width }
        return activity == .none ? notchSize.width : 40
    }

    var sideWidth: CGFloat {
        switch activity {
        case .none: return 0
        case .hud(let event):
            if event.kind.isMessage || hudStyle == .expanded { return 0 }
            switch event.kind {
            case .volume, .brightness:
                if hudStyle == .linear { return AppSettings.shared.hudShowPercent ? 98 : 84 }
                return 62
            default: return 66
            }
        case .media: return notchSize.height + 14
        case .shelf, .dragHint: return notchSize.height + 6
        case .tool(let activity): return activity.sideWidth ?? notchSize.height + 6
        }
    }

    var collapsedSize: CGSize {
        let ears = hasNotch ? collapsedEar * 2 : 0
        if case .hud(let event) = activity {
            if event.kind.isMessage {
                return CGSize(width: max(centerWidth + 90, 250) + ears, height: notchSize.height + 34)
            }
            if hudStyle == .expanded {
                return CGSize(width: max(centerWidth + 150, 320) + ears, height: notchSize.height + 54)
            }
        }
        return CGSize(width: centerWidth + sideWidth * 2 + ears, height: notchSize.height)
    }

    var currentSize: CGSize { isExpanded ? expandedSize : collapsedSize }

    var hudStyle: HUDStyle { AppSettings.shared.hudStyle }

    /// The view the user is looking at: while a file is dragged over the notch, the shelf or
    /// Convert, whichever side of the camera it's on.
    var visibleTab: NotchTab { incomingDrag ? dragTab ?? tab : tab }

    /// On Macs without a notch the idle pill can be hidden until it has something to show.
    var isIdleHidden: Bool {
        !hasNotch && AppSettings.shared.hideIdlePill && !isExpanded && activity == .none && !isHovering
    }
}
