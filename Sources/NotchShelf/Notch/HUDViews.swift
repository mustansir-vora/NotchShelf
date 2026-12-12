import SwiftUI

// MARK: - Collapsed notch (live activities and HUDs)

struct CollapsedNotchView: View {
    @ObservedObject var vm: NotchViewModel
    let model: AppModel
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Group {
            switch vm.activity {
            case .none:
                Color.clear
            case .hud(let event):
                if case .message(let symbol, let text) = event.kind {
                    MessageHUD(symbol: symbol, text: text, notchHeight: vm.notchSize.height)
                } else if settings.hudStyle == .expanded {
                    ExpandedHUD(kind: event.kind, notchHeight: vm.notchSize.height)
                } else {
                    sides(hugging: true) {
                        HUDIcon(kind: event.kind, style: settings.hudStyle)
                    } trailing: {
                        HUDValue(kind: event.kind, style: settings.hudStyle)
                    }
                }
            case .media:
                sides {
                    MediaArtwork(media: model.media, size: vm.notchSize.height - 10, corner: 5)
                } trailing: {
                    MediaBars(media: model.media)
                }
            case .shelf(let count):
                sides {
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                } trailing: {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                }
            case .tool(let activity):
                sides {
                    LiveActivityPieceView(piece: activity.leading)
                } trailing: {
                    LiveActivityPieceView(piece: activity.trailing)
                }
            case .dragHint:
                // Each side shows where a drop on that side goes: the shelf on the left, Convert
                // on the right. The side the pointer is on is lit.
                sides {
                    dragHintIcon(settings.shelfEnabled ? "tray.and.arrow.down.fill" : "arrow.down",
                                 lit: vm.dragTab != .convert || !settings.shelfEnabled)
                } trailing: {
                    dragHintIcon(settings.isEnabled(.convert) ? NotchTab.convert.symbol : "arrow.down",
                                 lit: vm.dragTab != .shelf || !settings.isEnabled(.convert))
                }
            }
        }
    }

    private func dragHintIcon(_ symbol: String, lit: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: symbol == "arrow.down" ? 12 : 13, weight: symbol == "arrow.down" ? .bold : .semibold))
            .foregroundStyle(lit ? Color.accentColor : .white.opacity(0.45))
            .symbolEffect(.pulse, isActive: lit)
            .animation(.easeOut(duration: 0.15), value: lit)
    }

    private func sides<L: View, T: View>(hugging: Bool = false, @ViewBuilder leading: () -> L,
                                         @ViewBuilder trailing: () -> T) -> some View {
        HStack(spacing: 0) {
            leading()
                .padding(.leading, hugging ? 12 : 0)
                .frame(width: vm.sideWidth, alignment: hugging ? .leading : .center)
            Spacer(minLength: vm.centerWidth)
            trailing()
                .padding(.trailing, hugging ? 12 : 0)
                .frame(width: vm.sideWidth, alignment: hugging ? .trailing : .center)
        }
        .padding(.horizontal, vm.hasNotch ? 7 : 0)
        .frame(height: vm.notchSize.height)
    }
}

// MARK: - HUD building blocks

/// What a HUD event shows, independent of the style it is drawn in.
private struct HUDInfo {
    let kind: HUDKind
    let tint: Color

    init(kind: HUDKind) {
        self.kind = kind
        let settings = AppSettings.shared
        switch kind {
        case .battery(let percent, let charging, let pluggedIn):
            if charging || pluggedIn { tint = .green } else if percent <= 20 { tint = .red } else { tint = settings.hudTint }
        case .capsLock(let on):
            tint = on ? (settings.hudMatchAccent ? .accentColor : .green) : .white.opacity(0.6)
        default:
            tint = settings.hudTint
        }
    }

    /// 0…1 for things that have a level.
    var level: Double? {
        switch kind {
        case .volume(let level, let muted): return muted ? 0 : Double(level)
        case .brightness(let level): return Double(level)
        case .battery(let percent, _, _): return Double(percent) / 100
        default: return nil
        }
    }

    var label: String {
        switch kind {
        case .volume(_, let muted): return muted ? "Muted" : "Volume"
        case .brightness: return "Brightness"
        case .battery(_, let charging, let pluggedIn): return charging ? "Charging" : (pluggedIn ? "Plugged In" : "Battery")
        case .capsLock: return "Caps Lock"
        case .message(_, let text): return text
        }
    }

    var valueText: String {
        switch kind {
        case .volume(let level, let muted): return muted ? "0%" : "\(Int((level * 100).rounded()))%"
        case .brightness(let level): return "\(Int((level * 100).rounded()))%"
        case .battery(let percent, _, _): return "\(percent)%"
        case .capsLock(let on): return on ? "On" : "Off"
        case .message: return ""
        }
    }

    /// Symbol plus an optional variable value (waves / rays that fill with the level).
    var symbol: (name: String, variable: Double?) {
        switch kind {
        case .volume(let level, let muted):
            if muted || level == 0 { return ("speaker.slash.fill", nil) }
            return ("speaker.wave.3.fill", Double(level))
        case .brightness(let level):
            return ("sun.max.fill", Double(level))
        case .battery(let percent, let charging, let pluggedIn):
            if charging || pluggedIn { return ("battery.100percent.bolt", nil) }
            let name = percent <= 10 ? "battery.0percent" : percent <= 35 ? "battery.25percent"
                : percent <= 60 ? "battery.50percent" : percent <= 85 ? "battery.75percent" : "battery.100percent"
            return (name, nil)
        case .capsLock(let on):
            return (on ? "capslock.fill" : "capslock", nil)
        case .message(let symbol, _):
            return (symbol, nil)
        }
    }
}

/// Optional coloured glow behind HUD elements.
private struct HUDGlow: ViewModifier {
    let color: Color
    @ObservedObject private var settings = AppSettings.shared

    func body(content: Content) -> some View {
        let on = settings.hudGlow
        content
            .shadow(color: on ? color.opacity(0.9) : .clear, radius: on ? 2.5 : 0)
            .shadow(color: on ? color.opacity(0.55) : .clear, radius: on ? 8 : 0)
    }
}

private extension View {
    func hudGlow(_ color: Color) -> some View { modifier(HUDGlow(color: color)) }
}

private struct HUDIcon: View {
    let kind: HUDKind
    let style: HUDStyle
    var size: CGFloat = 14
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let info = HUDInfo(kind: kind)
        let symbol = info.symbol
        Image(systemName: symbol.name, variableValue: symbol.variable)
            .symbolRenderingMode(style == .hierarchical ? .hierarchical : .monochrome)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(info.tint)
            .contentTransition(.symbolEffect(.replace))
            .hudGlow(info.tint)
    }
}

private struct HUDValue: View {
    let kind: HUDKind
    let style: HUDStyle
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let info = HUDInfo(kind: kind)
        let showPercent = settings.hudShowPercent
        switch kind {
        case .volume, .brightness:
            if let level = info.level, style == .linear {
                // Linear: the bar, with the number after it when percentages are on.
                HStack(spacing: 6) {
                    LevelBar(level: level, tint: info.tint, width: showPercent ? 46 : 56, height: 5)
                    if showPercent {
                        valueText(info, size: 11).frame(width: 30, alignment: .trailing)
                    }
                }
            } else if let level = info.level, !showPercent {
                LevelBar(level: level, tint: info.tint, width: 36, height: 5)
            } else {
                valueText(info)
            }
        case .battery:
            if let level = info.level, !showPercent {
                LevelBar(level: level, tint: info.tint, width: 36, height: 5)
            } else {
                valueText(info)
            }
        default:
            valueText(info)
        }
    }

    private func valueText(_ info: HUDInfo, size: CGFloat = 12) -> some View {
        Text(info.valueText)
            .font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(info.tint)
            .contentTransition(.numericText())
            .hudGlow(info.tint)
            .animation(.snappy(duration: 0.2), value: info.valueText)
    }
}

/// "Notch expands" style: the notch grows into a small panel below the camera.
private struct ExpandedHUD: View {
    let kind: HUDKind
    let notchHeight: CGFloat
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let info = HUDInfo(kind: kind)
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight)
            VStack(spacing: 7) {
                HStack(spacing: 8) {
                    HUDIcon(kind: kind, style: .hierarchical, size: 15)
                        .frame(width: 22)
                    Text(info.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer(minLength: 4)
                    // Caps Lock's On/Off isn't a percentage, so it always shows.
                    if info.level == nil || settings.hudShowPercent {
                        Text(info.valueText)
                            .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(info.tint)
                            .contentTransition(.numericText())
                            .animation(.snappy(duration: 0.2), value: info.valueText)
                    }
                }
                if let level = info.level {
                    LevelBar(level: level, tint: info.tint, width: nil, height: 6)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            .frame(maxHeight: .infinity)
        }
    }
}

private struct LevelBar: View {
    let level: Double
    let tint: Color
    let width: CGFloat?
    let height: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(tint)
                    .frame(width: max(height, max(0, min(1, level)) * geo.size.width))
                    .opacity(level <= 0 ? 0 : 1)
                    .hudGlow(tint)
            }
        }
        .frame(width: width, height: height)
        .animation(.spring(response: 0.25, dampingFraction: 0.9), value: level)
    }
}

private struct MessageHUD: View {
    let symbol: String
    let text: String
    let notchHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight)
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(text)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
        }
    }
}
