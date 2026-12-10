import SwiftUI

/// Search + filter state shared by the notch tab and the hotkey window.
@MainActor
final class ClipboardBrowserState: ObservableObject {
    @Published var query = ""
    @Published var favoritesOnly = false
    @Published var selectedID: UUID?

    func filtered(_ items: [ClipboardItem]) -> [ClipboardItem] {
        items.filter { (!favoritesOnly || $0.favorite) && $0.matches(query) }
    }
}

struct ClipboardSearchBar: View {
    @ObservedObject var state: ClipboardBrowserState
    var focused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                TextField("Search clipboard", text: $state.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .focused(focused)
                if !state.query.isEmpty {
                    Button { state.query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))

            Button { state.favoritesOnly.toggle() } label: {
                Image(systemName: state.favoritesOnly ? "star.fill" : "star")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(state.favoritesOnly ? Color.yellow : Color.white.opacity(0.55))
                    .frame(width: 28, height: 26)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Show favorites only")
        }
    }
}

struct ClipboardList: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var state: ClipboardBrowserState
    var onPick: (ClipboardItem) -> Void

    var body: some View {
        let items = state.filtered(store.items)
        if items.isEmpty {
            EmptyStateView(symbol: "doc.on.clipboard",
                           title: store.items.isEmpty ? "No clipboard history yet" : "No matches",
                           subtitle: store.items.isEmpty ? "Copy something and it will show up here" : "Try a different search")
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { item in
                            ClipboardRow(item: item, store: store, selected: state.selectedID == item.id) {
                                onPick(item)
                            }
                            .id(item.id)
                        }
                    }
                }
                .onChange(of: state.selectedID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) } }
                }
            }
        }
    }
}

struct ClipboardRow: View {
    let item: ClipboardItem
    @ObservedObject var store: ClipboardStore
    let selected: Bool
    let onPick: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            preview
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title.isEmpty ? " " : item.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(meta)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovering || item.favorite {
                Button { store.toggleFavorite(item) } label: {
                    Image(systemName: item.favorite ? "star.fill" : "star")
                        .foregroundStyle(item.favorite ? Color.yellow : Color.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help(item.favorite ? "Unfavorite" : "Favorite")
            }
            if hovering {
                if item.kind == .image {
                    Button { store.extractText(from: item) } label: {
                        Image(systemName: "text.viewfinder").foregroundStyle(.white.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .help("Copy text from image (OCR)")
                }
                Button { store.delete(item) } label: {
                    Image(systemName: "trash").foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("Delete")
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.45) : Color.white.opacity(hovering ? 0.08 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onPick)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copy") { store.copy(item) }
            Button(item.favorite ? "Remove from Favorites" : "Add to Favorites") { store.toggleFavorite(item) }
            if item.kind == .image { Button("Copy Text from Image") { store.extractText(from: item) } }
            if item.kind == .file { Button("Add to Shelf") { AppModel.shared.shelf.add(item.fileURLs) } }
            if item.kind == .link, let text = item.text, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                Button("Open Link") { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button("Delete", role: .destructive) { store.delete(item) }
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch item.kind {
        case .image:
            if let image = store.image(for: item) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                symbol("photo")
            }
        case .file:
            if let first = item.fileURLs.first {
                FileThumbnail(url: first, size: 30)
            } else {
                symbol("doc")
            }
        case .link:
            symbol("link")
        case .text:
            symbol("text.alignleft")
        }
    }

    private func symbol(_ name: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.1))
            Image(systemName: name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private var meta: String {
        let time = RelativeDateTimeFormatter().localizedString(for: item.date, relativeTo: Date())
        if let app = item.sourceApp { return "\(app) · \(time)" }
        return time
    }
}

/// Clipboard tab inside the expanded notch.
struct ClipboardTabView: View {
    @ObservedObject var store: ClipboardStore
    @StateObject private var state = ClipboardBrowserState()
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 6) {
            ClipboardSearchBar(state: state, focused: $searchFocused)
            ClipboardList(store: store, state: state) { item in
                AppModel.shared.pickClipboardItem(item)
            }
        }
    }
}
