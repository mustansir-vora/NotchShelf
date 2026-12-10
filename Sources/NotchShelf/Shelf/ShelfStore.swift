import AppKit
import SwiftUI

struct ShelfItem: Identifiable, Equatable, Codable {
    var id = UUID()
    var url: URL
    var addedAt = Date()
    var bookmark: Data?

    var name: String { url.lastPathComponent }
    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
}

/// An ordered collection of file references. Used both for the notch shelf (persisted)
/// and for the floating basket (temporary).
@MainActor
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem] = []
    @Published var selection: Set<UUID> = []

    let persistenceURL: URL?
    let label: String

    init(label: String, persistenceURL: URL?) {
        self.label = label
        self.persistenceURL = persistenceURL
        load()
    }

    var isEmpty: Bool { items.isEmpty }
    var urls: [URL] { items.map(\.url) }

    var selectedItems: [ShelfItem] { items.filter { selection.contains($0.id) } }

    /// The files an action should apply to: the selection if it contains `item`, otherwise `item` alone.
    func targets(for item: ShelfItem?) -> [ShelfItem] {
        guard let item else { return selectedItems.isEmpty ? items : selectedItems }
        if selection.contains(item.id) { return selectedItems }
        return [item]
    }

    func add(_ urls: [URL]) {
        var added: [UUID] = []
        for url in urls {
            let standardized = url.standardizedFileURL
            if let existing = items.first(where: { $0.url.standardizedFileURL == standardized }) {
                added.append(existing.id)
                continue
            }
            let bookmark = try? standardized.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let item = ShelfItem(url: standardized, bookmark: bookmark)
            items.append(item)
            added.append(item.id)
        }
        if !added.isEmpty { save() }
    }

    func remove(ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        save()
    }

    func remove(urls: [URL]) {
        let set = Set(urls.map { $0.standardizedFileURL })
        let ids = Set(items.filter { set.contains($0.url.standardizedFileURL) }.map(\.id))
        remove(ids: ids)
    }

    func replace(_ item: ShelfItem, with url: URL) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].url = url
        items[index].bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        save()
    }

    func clear() {
        items.removeAll()
        selection.removeAll()
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        save()
    }

    // MARK: Selection

    func click(_ item: ShelfItem, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
        } else if modifiers.contains(.shift), let anchor = items.firstIndex(where: { selection.contains($0.id) }),
                  let target = items.firstIndex(of: item) {
            let range = anchor <= target ? anchor...target : target...anchor
            selection = Set(items[range].map(\.id))
        } else {
            selection = [item.id]
        }
    }

    func selectAll() { selection = Set(items.map(\.id)) }

    // MARK: Persistence

    /// Drops references to files that no longer exist, trying bookmarks first so moved files are kept.
    func prune() {
        var changed = false
        for index in items.indices.reversed() {
            if items[index].exists { continue }
            if let data = items[index].bookmark {
                var stale = false
                if let resolved = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
                   FileManager.default.fileExists(atPath: resolved.path) {
                    items[index].url = resolved
                    changed = true
                    continue
                }
            }
            selection.remove(items[index].id)
            items.remove(at: index)
            changed = true
        }
        if changed { save() }
    }

    private func load() {
        guard let persistenceURL, let data = try? Data(contentsOf: persistenceURL),
              let decoded = try? JSONDecoder().decode([ShelfItem].self, from: data) else { return }
        items = decoded
        prune()
    }

    private func save() {
        guard let persistenceURL else { return }
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: persistenceURL, options: .atomic)
        }
    }
}
