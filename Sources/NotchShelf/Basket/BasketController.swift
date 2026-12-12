import AppKit
import Combine
import SwiftUI

@MainActor
final class BasketViewModel: ObservableObject {
    @Published var isTargeted = false
}

/// The floating basket summoned by jiggling the pointer while dragging files.
@MainActor
final class BasketController {
    let store: ShelfStore
    let vm = BasketViewModel()
    private var panel: KeyablePanel?
    private var container: DropContainerView?
    private var cancellables = Set<AnyCancellable>()
    private let size = CGSize(width: 320, height: 250)

    init(store: ShelfStore) {
        self.store = store
        // Close automatically once everything has been dragged out.
        store.$items
            .map(\.isEmpty)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] empty in
                guard let self, empty, !AppModel.shared.dragMonitor.isDragging else { return }
                self.hide()
            }
            .store(in: &cancellables)
    }

    var isVisible: Bool { panel?.isVisible ?? false }
    var debugContentView: NSView? { panel?.contentView }

    func show(at point: NSPoint) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        var origin = NSPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        if let frame = screen?.visibleFrame {
            origin.x = min(max(origin.x, frame.minX + 8), frame.maxX - size.width - 8)
            origin.y = min(max(origin.y, frame.minY + 8), frame.maxY - size.height - 8)
        }
        let wasVisible = panel.isVisible
        panel.setFrame(NSRect(origin: origin, size: size), display: true, animate: wasVisible)
        if !wasVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().alphaValue = 1
            }
            Haptics.play(.levelChange)
        }
    }

    func showCentered() {
        let frame = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        show(at: NSPoint(x: frame.midX, y: frame.midY))
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                panel.alphaValue = 1
            }
        })
    }

    /// Called when a drag ends anywhere: an empty basket that received nothing goes away.
    func dragEnded() {
        guard isVisible else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, self.store.isEmpty, !self.vm.isTargeted else { return }
            self.hide()
        }
    }

    private func makePanel() -> KeyablePanel {
        let panel = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true

        let container = DropContainerView(rootView: BasketView(store: store, vm: vm) { [weak self] in
            self?.store.clear()
            self?.hide()
        }.notchAccent())
        container.dragOperation = { [weak self] info, _ in
            guard let self else { return [] }
            if let source = info.draggingSource as? FileDragSourceView, source.store === self.store { return [] }
            if !self.vm.isTargeted {
                self.vm.isTargeted = true
                Haptics.play(.alignment)
            }
            return .copy
        }
        container.onDragExit = { [weak self] in self?.vm.isTargeted = false }
        container.onDrop = { [weak self] info, _ in
            guard let self else { return false }
            self.vm.isTargeted = false
            DropImporter.importItems(from: info.draggingPasteboard) { urls in
                self.store.add(urls)
                if !urls.isEmpty { Haptics.play(.levelChange) }
            }
            return true
        }
        panel.contentView = container
        self.container = container
        return panel
    }
}

private struct BasketView: View {
    @ObservedObject var store: ShelfStore
    @ObservedObject var vm: BasketViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            header
            if store.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "basket.fill")
                        .font(.system(size: 30, weight: .medium))
                        .symbolEffect(.bounce, value: vm.isTargeted)
                    Text("Drop files here")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(vm.isTargeted ? Color.white : Color.white.opacity(0.65))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(vm.isTargeted ? Color.accentColor.opacity(0.3) : Color.white.opacity(0.04)))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                        .foregroundStyle(vm.isTargeted ? Color.accentColor : Color.white.opacity(0.25)))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 2)], spacing: 2) {
                        ForEach(store.items) { item in
                            ItemTile(item: item, store: store, size: 48)
                        }
                    }
                }
                .background(Color.white.opacity(0.0001).onTapGesture { store.selection.removeAll() })
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: vm.isTargeted ? 2 : 0))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ZStack {
                VisualEffectBackground(material: .hudWindow)
                Color.black.opacity(0.3)
            })
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "basket.fill").foregroundStyle(Color.accentColor)
                Text(store.items.isEmpty ? "Basket" : "Basket · \(store.items.count)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
            }
            .frame(maxWidth: .infinity, minHeight: 24)
            .contentShape(Rectangle())
            .background(WindowDragArea())

            if !store.items.isEmpty {
                ZStack {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                    FileDragSource(item: nil, store: store)
                }
                .frame(width: 26, height: 24)
                .help("Drag all files")
                IconButton(symbol: "airplayaudio", help: "AirDrop all", size: 12) { FileActions.airDrop(store.urls) }
                IconButton(symbol: "tray.and.arrow.up.fill", help: "Move all to Shelf", size: 12) {
                    AppModel.shared.shelf.add(store.urls)
                    store.clear()
                }
            }
            IconButton(symbol: "xmark", help: "Close basket", size: 11, action: onClose)
        }
    }
}
