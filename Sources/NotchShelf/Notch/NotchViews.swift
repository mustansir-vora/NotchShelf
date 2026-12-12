import SwiftUI

struct NotchRootView: View {
    @ObservedObject var vm: NotchViewModel
    let model: AppModel
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            notch
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
    }

    private var notch: some View {
        let size = vm.currentSize
        let shape = NotchShape(earRadius: vm.earRadius, bottomRadius: vm.bottomRadius)
        return ZStack(alignment: .top) {
            if vm.isExpanded {
                ExpandedNotchView(vm: vm, model: model)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top)).animation(.easeOut(duration: 0.22).delay(0.06)),
                        removal: .opacity.animation(.easeIn(duration: 0.1))))
            } else {
                CollapsedNotchView(vm: vm, model: model)
                    .transition(.opacity.animation(.easeInOut(duration: 0.15)))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background(shape.fill(Color.black))
        .clipShape(shape)
        .overlay {
            if !vm.hasNotch {
                shape.stroke(Color.white.opacity(0.08), lineWidth: 1)
            }
        }
        .shadow(color: .black.opacity(vm.isExpanded ? 0.45 : 0), radius: 14, y: 6)
        .scaleEffect(vm.isHovering && !vm.isExpanded ? 1.04 : 1, anchor: .top)
        .opacity(vm.isIdleHidden ? 0 : 1)
        .padding(.top, vm.topOffset)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: vm.state)
        .animation(.spring(response: 0.4, dampingFraction: 0.78), value: vm.activity)
        .animation(.easeOut(duration: 0.18), value: vm.isHovering)
    }
}

// MARK: - Expanded

struct ExpandedNotchView: View {
    @ObservedObject var vm: NotchViewModel
    let model: AppModel
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .padding(.horizontal, vm.earRadius + 14)
                .padding(.top, 6)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            tabButtons(NotchTab.leftTabs)
            Spacer(minLength: vm.hasNotch ? vm.notchSize.width + 16 : 16)
            // Each larger tool has its own tab, right of the camera.
            let toolTabs = NotchTab.toolTabs.filter { settings.isEnabled($0) }
            if !toolTabs.isEmpty {
                tabButtons(toolTabs)
                Rectangle().fill(Color.white.opacity(0.15)).frame(width: 1, height: 14).padding(.horizontal, 2)
            }
            HeaderActions(vm: vm, model: model)
        }
        .padding(.horizontal, vm.earRadius + 12)
        .frame(height: vm.headerHeight)
    }

    private func tabButtons(_ tabs: [NotchTab]) -> some View {
        HStack(spacing: 2) {
            ForEach(tabs.filter { settings.isEnabled($0) }) { tab in
                // No haptic here: on a Force Touch trackpad the click is one already.
                TabButton(tab: tab, selected: vm.visibleTab == tab) { vm.tab = tab }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch vm.visibleTab {
        case .home: HomeView(model: model)
        case .shelf: ShelfTabView(vm: vm, store: model.shelf)
        case .clipboard: ClipboardTabView(store: model.clipboard)
        case .tools: ToolsTabView(center: ToolCenter.shared)
        case .capture: CaptureTabView(tool: ToolCenter.shared.capture)
        case .windows: WindowsTabView(tool: ToolCenter.shared.snap)
        case .dictation: DictationTabView(tool: ToolCenter.shared.dictation)
        case .meeting: MeetingTabView(tool: ToolCenter.shared.meeting)
        case .convert: ConvertTabView(tool: ToolCenter.shared.convert, vm: vm)
        case .messages: MessagesTabView(tool: ToolCenter.shared.messages)
        }
    }
}

private struct TabButton: View {
    let tab: NotchTab
    let selected: Bool
    let action: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: tab.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Color.white : Color.white.opacity(hovering ? 0.8 : 0.45))
                .frame(width: 30, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(selected ? 0.16 : (hovering ? 0.08 : 0))))
        }
        .buttonStyle(.plain)
        .help(tab.title)
        .onHover { hovering = $0 }
    }
}

struct IconButton: View {
    let symbol: String
    var help: String = ""
    var size: CGFloat = 13
    let action: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.6))
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.1 : 0)))
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
    }
}

private struct HeaderActions: View {
    @ObservedObject var vm: NotchViewModel
    let model: AppModel
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var clipboard: ClipboardStore

    init(vm: NotchViewModel, model: AppModel) {
        self.vm = vm
        self.model = model
        self.shelf = model.shelf
        self.clipboard = model.clipboard
    }

    var body: some View {
        HStack(spacing: 2) {
            if !vm.incomingDrag {
                switch vm.visibleTab {
                case .shelf where !shelf.items.isEmpty:
                    ZStack {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(width: 26, height: 24)
                        FileDragSource(item: nil, store: shelf)
                    }
                    .frame(width: 26, height: 24)
                    .help("Drag all files")
                    IconButton(symbol: "doc.zipper", help: "Compress all to ZIP") {
                        let urls = shelf.urls
                        Task { @MainActor in
                            if let zip = await FileActions.zip(urls) {
                                shelf.add([zip])
                                HUDCenter.shared.message("ZIP created")
                            }
                        }
                    }
                    IconButton(symbol: "xmark.bin", help: "Clear shelf") { shelf.clear() }
                case .clipboard where !clipboard.items.isEmpty:
                    IconButton(symbol: "xmark.bin", help: "Clear history (keeps favorites)") { clipboard.clearHistory() }
                default:
                    EmptyView()
                }
            }
            IconButton(symbol: "gearshape.fill", help: "Settings") {
                model.notch.collapse()
                model.showSettings()
            }
        }
    }
}

// MARK: - Shared pieces

struct ItemTile: View {
    let item: ShelfItem
    @ObservedObject var store: ShelfStore
    var size: CGFloat = 56

    var body: some View {
        let selected = store.selection.contains(item.id)
        VStack(spacing: 5) {
            FileThumbnail(url: item.url, size: size)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            Text(item.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
                .truncationMode(.middle)
                .allowsTightening(true)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.center)
                .frame(width: max(size + 22, 74), height: 26, alignment: .top)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.45) : Color.clear))
        .overlay(FileDragSource(item: item, store: store))
        .help(item.url.path)
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
                .foregroundStyle(Color.white.opacity(0.15)))
    }
}
