import AppKit
import SwiftUI

/// Search + filter state shared by the notch tab and the hotkey window.
@MainActor
final class ClipboardBrowserState: ObservableObject {
    @Published var query = ""
    @Published var pinnedOnly = false
    @Published var selectedID: UUID?

    /// Matching items, pinned ones first, each group newest first.
    func filtered(_ items: [ClipboardItem]) -> [ClipboardItem] {
        let matching = items.filter { (!pinnedOnly || $0.pinned) && $0.matches(query) }
        return matching.filter(\.pinned) + matching.filter { !$0.pinned }
    }
}

struct ClipboardSearchBar: View {
    @ObservedObject var state: ClipboardBrowserState
    var focused: FocusState<Bool>.Binding
    /// Return in the search field (the notch's Clipboard tab picks the top match).
    var onSubmit: (() -> Void)? = nil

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
                    .onSubmit { onSubmit?() }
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

            Button { state.pinnedOnly.toggle() } label: {
                Image(systemName: state.pinnedOnly ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(state.pinnedOnly ? Color.orange : Color.white.opacity(0.55))
                    .frame(width: 28, height: 26)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("Show pinned items only")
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
            if hovering || item.pinned {
                Button { store.togglePin(item) } label: {
                    Image(systemName: item.pinned ? "pin.fill" : "pin")
                        .foregroundStyle(item.pinned ? Color.orange : Color.white.opacity(0.5))
                        .rotationEffect(.degrees(item.pinned ? 0 : 45))
                }
                .buttonStyle(.plain)
                .help(item.pinned ? "Unpin" : "Pin to the top")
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
            if item.isRich { Button("Copy as Plain Text") { store.copy(item, plain: true) } }
            if let color = item.color {
                Button("Copy as \(color.hexString)") { Self.copyString(color.hexString) }
                Button("Copy as \(color.rgbString)") { Self.copyString(color.rgbString) }
            }
            if item.kind == .text, let text = item.text {
                Menu("Transform") {
                    ForEach(TextTransform.Group.allCases, id: \.self) { group in
                        Menu(group.rawValue) {
                            ForEach(TextTransform.all.filter { $0.group == group }) { transform in
                                Button(transform.title) { Self.transform(text, with: transform) }
                            }
                        }
                    }
                    Divider()
                    Button("Open in Data Workspace") { DataWorkspace.shared.show(text: text) }
                }
            }
            Button(item.pinned ? "Unpin" : "Pin to the Top") { store.togglePin(item) }
            if item.kind == .image { Button("Copy Text from Image") { store.extractText(from: item) } }
            if item.kind == .file { Button("Add to Shelf") { AppModel.shared.shelf.add(item.fileURLs) } }
            if item.kind == .link, let text = item.text, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                Button("Open Link") { NSWorkspace.shared.open(url) }
            }
            if let app = item.sourceApp, item.sourceBundleID != nil {
                Button("Don't Keep Copies from \(app)") { store.excludeApp(of: item) }
            }
            Divider()
            Button("Delete", role: .destructive) { store.delete(item) }
        }
    }

    /// Runs a text tool on a clip and copies the result, which becomes a new clip.
    static func transform(_ text: String, with transform: TextTransform) {
        do {
            let result = try transform.apply(text)
            copyString(result)
            HUDCenter.shared.message("\(transform.title): copied", symbol: "wand.and.stars")
        } catch {
            HUDCenter.shared.message(error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 3)
        }
    }

    /// Puts text on the clipboard; the history picks it up like any other copy.
    static func copyString(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
            if let color = item.color {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(color.swiftUI)
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.25)))
            } else {
                symbol(item.isRich ? "textformat" : "text.alignleft")
            }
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
        let age = Date().timeIntervalSince(item.date)
        let time = age < 10 ? "Just now" : RelativeDateTimeFormatter().localizedString(for: item.date, relativeTo: Date())
        var parts: [String] = []
        if item.isRich { parts.append("Formatted") }
        if let app = item.sourceApp { parts.append(app) }
        parts.append(time)
        return parts.joined(separator: " · ")
    }
}

/// Clipboard tab inside the expanded notch.
struct ClipboardTabView: View {
    @ObservedObject var store: ClipboardStore
    @StateObject private var state = ClipboardBrowserState()
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 6) {
            ClipboardSearchBar(state: state, focused: $searchFocused) {
                // Return picks the highlighted item, or the top one.
                let items = state.filtered(store.items)
                if let item = items.first(where: { $0.id == state.selectedID }) ?? items.first {
                    AppModel.shared.pickClipboardItem(item)
                }
            }
            ClipboardList(store: store, state: state) { item in
                AppModel.shared.pickClipboardItem(item)
            }
        }
    }
}
