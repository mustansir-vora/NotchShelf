import Combine
import SwiftUI

// MARK: - Notch tab

/// The notch's Tools tab: a tile for each tool that's switched on. Up to three share the
/// width; more scroll sideways.
struct ToolsTabView: View {
    @ObservedObject var center: ToolCenter
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let tools = center.enabledTools
        if tools.isEmpty {
            EmptyStateView(symbol: "square.grid.2x2", title: "No tools switched on",
                           subtitle: "Choose tools in Settings › Tools")
        } else {
            GeometryReader { geo in
                let spacing: CGFloat = 12
                let shown = CGFloat(min(tools.count, 3))
                let width = max(200, (geo.size.width - spacing * (shown - 1)) / shown)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: spacing) {
                        ForEach(tools) { tool in
                            ToolTile(tool: tool)
                                .frame(width: width, height: geo.size.height)
                        }
                    }
                }
                .scrollDisabled(tools.count <= 3)
            }
        }
    }
}

private struct ToolTile: View {
    let tool: NotchTool

    var body: some View {
        WidgetCard {
            tool.makePanel()
        }
        .onAppear { tool.isVisible = true }
        .onDisappear { tool.isVisible = false }
    }
}

/// Title row used at the top of each tool tile.
struct ToolTileHeader<Accessory: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            accessory
        }
        .frame(height: 16)
    }
}

extension ToolTileHeader where Accessory == EmptyView {
    init(symbol: String, title: String) {
        self.init(symbol: symbol, title: title) { EmptyView() }
    }
}

// MARK: - Closed notch

/// One side of a tool's live activity in the closed notch.
struct LiveActivityPieceView: View {
    let piece: LiveActivity.Piece

    var body: some View {
        switch piece {
        case .symbol(let name, let tint, let pulse):
            Image(systemName: name)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.pulse, isActive: pulse)
        case .text(let text, let tint):
            Text(text)
                .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText())
        case .ring(let progress, let tint):
            ZStack {
                Circle().stroke(tint.opacity(0.25), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, progress)))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 14, height: 14)
        case .dot(let color, let pulse):
            PulsingDot(color: color, pulsing: pulse)
        }
    }
}

private struct PulsingDot: View {
    let color: Color
    let pulsing: Bool
    @LocalState private var bright = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .shadow(color: color.opacity(0.8), radius: bright ? 5 : 1)
            .opacity(pulsing && !bright ? 0.45 : 1)
            .onAppear {
                guard pulsing else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { bright = true }
            }
    }
}

// MARK: - Settings

struct ToolsSettings: View {
    @ObservedObject private var center = ToolCenter.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Text("Tools appear in the notch's Tools tab, and some show their status beside the camera. Each one runs only while it's switched on.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(center.tools) { tool in
                ToolSettingsSection(tool: tool, center: center)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ToolSettingsSection: View {
    let tool: NotchTool
    @ObservedObject var center: ToolCenter
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let on = center.isEnabled(tool)
        Section {
            Toggle(isOn: Binding(get: { center.isEnabled(tool) }, set: { center.setEnabled(tool, $0) })) {
                HStack(spacing: 10) {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tool.title).font(.headline)
                        Text(tool.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if on {
                ForEach(tool.permissions) { kind in
                    PermissionRow(kind: kind, reason: "Needed by \(tool.title)")
                }
                if let extra = tool.makeSettings() {
                    extra
                }
            }
        }
    }
}

/// A permission's state with a button to grant it or open System Settings.
struct PermissionRow: View {
    let kind: PermissionKind
    let reason: String
    @LocalState private var status: PermissionStatus = .unknown
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: kind.symbol)
                .frame(width: 22)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(kind.title)
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch status {
            case .granted:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
            case .unknown:
                Text("Asked when first used").font(.caption).foregroundStyle(.secondary)
                Button("Open Settings") { kind.openSettings() }
            case .denied:
                Button("Open Settings") { kind.openSettings() }
            case .notAsked:
                Button("Allow…") { kind.request() }
            }
        }
        .onAppear { status = kind.status }
        .onReceive(timer) { _ in
            let now = kind.status
            if now != status { status = now }
        }
    }
}

/// Settings › Privacy: every permission something switched on needs, and its state.
struct PrivacySettings: View {
    @ObservedObject private var center = ToolCenter.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Text("NotchShelf asks for a permission only when something that needs it is switched on. Nothing is sent off your Mac unless you ask for it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Permissions in use") {
                let rows = uses
                if rows.isEmpty {
                    Text("Nothing switched on needs a permission.").foregroundStyle(.secondary)
                }
                ForEach(rows, id: \.kind) { row in
                    PermissionRow(kind: row.kind, reason: row.reason)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Each permission with the features currently using it.
    private var uses: [(kind: PermissionKind, reason: String)] {
        var reasons: [PermissionKind: [String]] = [:]
        if settings.showCalendar { reasons[.calendars, default: []].append("the calendar on Home") }
        if settings.replaceSystemHUD { reasons[.accessibility, default: []].append("replacing the volume and brightness pop-ups") }
        if settings.pasteOnSelect { reasons[.accessibility, default: []].append("pasting clipboard items for you") }
        for tool in center.enabledTools {
            for kind in tool.permissions { reasons[kind, default: []].append(tool.title) }
        }
        return PermissionKind.allCases.compactMap { kind in
            guard let list = reasons[kind] else { return nil }
            return (kind, "Used for " + list.joined(separator: ", "))
        }
    }
}
