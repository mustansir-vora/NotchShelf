import AppKit
import SwiftUI

/// Shelf screen: AirDrop zone on the left, file storage on the right. Both are always
/// visible and both accept drops; the one under the pointer lights up while dragging.
struct ShelfTabView: View {
    @ObservedObject var vm: NotchViewModel
    @ObservedObject var store: ShelfStore
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        HStack(spacing: 10) {
            if settings.airDropZone {
                AirDropZone(vm: vm, store: store)
                    .frame(width: 124)
                    .background(GeometryReader { geo in
                        Color.clear
                            .onAppear { vm.airDropFrame = geo.frame(in: .global) }
                            .onChange(of: geo.frame(in: .global)) { _, frame in vm.airDropFrame = frame }
                    })
                    .onDisappear { vm.airDropFrame = .zero }
            }
            StorageZone(vm: vm, store: store)
        }
    }
}

/// Dashed drop-zone styling shared by both zones.
private struct ZoneBackground: ViewModifier {
    let active: Bool
    let dragging: Bool

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.32) : Color.white.opacity(dragging ? 0.07 : 0.05)))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: active ? 2 : 1.3, dash: [6, 5]))
                    .foregroundStyle(active ? Color.accentColor : Color.white.opacity(dragging ? 0.35 : 0.16)))
            .scaleEffect(active ? 1.015 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.75), value: active)
            .animation(.easeOut(duration: 0.15), value: dragging)
    }
}

private struct AirDropZone: View {
    @ObservedObject var vm: NotchViewModel
    @ObservedObject var store: ShelfStore
    @LocalState private var hovering = false

    static let icon: NSImage = NSSharingService(named: .sendViaAirDrop)?.image
        ?? NSImage(systemSymbolName: "dot.radiowaves.up.forward", accessibilityDescription: "AirDrop")
        ?? NSImage()

    var body: some View {
        let active = vm.dropZone == .airDrop
        Button(action: send) {
            VStack(spacing: 6) {
                Image(nsImage: Self.icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 46, height: 46)
                    .shadow(color: Color.accentColor.opacity(active ? 0.8 : 0), radius: 10)
                    .scaleEffect(active ? 1.12 : (hovering ? 1.05 : 1))
                Text("AirDrop")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(hint(active: active))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(ZoneBackground(active: active, dragging: vm.incomingDrag))
        .onHover { hovering = $0 }
        .help("Drop files here to AirDrop them, or click to send the selected shelf files")
    }

    private func hint(active: Bool) -> String {
        if active { return "Release to share" }
        if vm.incomingDrag { return "Drop to share" }
        if !store.selection.isEmpty { return "Click to send \(store.selection.count) selected" }
        if !store.items.isEmpty { return "Click to send all" }
        return "Drop files to share"
    }

    private func send() {
        let urls = store.selectedItems.isEmpty ? store.urls : store.selectedItems.map(\.url)
        guard !urls.isEmpty else {
            HUDCenter.shared.message("Drop files on AirDrop to share", symbol: "info.circle.fill")
            return
        }
        Haptics.play(.generic)
        FileActions.airDrop(urls)
    }
}

private struct StorageZone: View {
    @ObservedObject var vm: NotchViewModel
    @ObservedObject var store: ShelfStore

    var body: some View {
        let active = vm.dropZone == .shelf
        ZStack {
            if store.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(active ? Color.white : Color.white.opacity(0.35))
                        .symbolEffect(.bounce, value: active)
                    Text(active ? "Release to keep it here" : "Drop files here")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                    Text("Files stay on the shelf until you drag them out")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 2) {
                        ForEach(store.items) { item in
                            ItemTile(item: item, store: store)
                        }
                    }
                    .padding(.horizontal, 6)
                    .frame(maxHeight: .infinity)
                }
                .background(Color.white.opacity(0.0001).onTapGesture { store.selection.removeAll() })
                if active {
                    Text("Release to add")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 6)
                        .transition(.opacity.combined(with: .scale))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(ZoneBackground(active: active, dragging: vm.incomingDrag))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
