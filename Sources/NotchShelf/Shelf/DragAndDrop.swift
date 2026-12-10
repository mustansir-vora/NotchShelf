import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Drop target

/// Hosting view that reacts to the first click even when its window isn't key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Root view of the notch and basket windows. It hosts the SwiftUI content and receives
/// drags itself, so drop handling works the same no matter which SwiftUI view is under the cursor.
final class DropContainerView: NSView {
    let hostingView: NSView

    /// Called on enter and every move with the location in hosting-view (top-left origin)
    /// coordinates. Return [] to refuse the drop at that point.
    var dragOperation: ((NSDraggingInfo, CGPoint) -> NSDragOperation)?
    var onDragExit: (() -> Void)?
    var onDrop: ((NSDraggingInfo, CGPoint) -> Bool)?
    private var lastOperation: NSDragOperation = []

    init<Content: View>(rootView: Content) {
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.sizingOptions = []
        self.hostingView = hosting
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .clear
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        registerForDraggedTypes(DropImporter.acceptedTypes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func location(of info: NSDraggingInfo) -> CGPoint {
        let point = hostingView.convert(info.draggingLocation, from: nil)
        if hostingView.isFlipped { return point }
        return CGPoint(x: point.x, y: hostingView.bounds.height - point.y)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        lastOperation = dragOperation?(sender, location(of: sender)) ?? .copy
        return lastOperation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragExit?()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragExit?()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        lastOperation != []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDrop?(sender, location(of: sender)) ?? false
    }
}

/// Turns whatever was dropped (files, file promises, images, links, text) into file URLs.
@MainActor
enum DropImporter {
    static var acceptedTypes: [NSPasteboard.PasteboardType] {
        var types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string, .tiff, .png, .pdf, .rtf, .html]
        types.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        return types
    }

    static func importItems(from pasteboard: NSPasteboard, completion: @escaping ([URL]) -> Void) {
        // 1. Real files.
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            completion(urls)
            return
        }

        // 2. File promises (Photos, Mail attachments, images dragged from browsers…).
        if let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           !receivers.isEmpty {
            let folder = Paths.ensure(Paths.stash.appendingPathComponent(String(UUID().uuidString.prefix(8))))
            let queue = OperationQueue()
            let collector = URLCollector()
            let group = DispatchGroup()
            for receiver in receivers {
                group.enter()
                receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                    if error == nil { collector.append(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                let urls = collector.urls
                if urls.isEmpty {
                    completion(importNonFileContent(from: pasteboard))
                } else {
                    completion(urls)
                }
            }
            return
        }

        completion(importNonFileContent(from: pasteboard))
    }

    private static func importNonFileContent(from pasteboard: NSPasteboard) -> [URL] {
        // 3. Images.
        if pasteboard.canReadObject(forClasses: [NSImage.self], options: nil),
           let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let url = Paths.uniqueURL(in: Paths.stash, name: Paths.timestampName(prefix: "Image", ext: "png"))
            if (try? png.write(to: url)) != nil { return [url] }
        }

        // 4. Web links become .webloc files.
        if let links = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            let web = links.filter { !$0.isFileURL }
            if !web.isEmpty {
                return web.compactMap { link in
                    let name = (link.host ?? "Link").replacingOccurrences(of: "/", with: "-") + ".webloc"
                    let url = Paths.uniqueURL(in: Paths.stash, name: name)
                    let plist: [String: String] = ["URL": link.absoluteString]
                    guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
                          (try? data.write(to: url)) != nil else { return nil }
                    return url
                }
            }
        }

        // 5. Plain text.
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            let firstLine = text.split(separator: "\n").first.map(String.init) ?? "Text"
            var title = String(firstLine.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
            title = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            if title.isEmpty { title = "Text" }
            let url = Paths.uniqueURL(in: Paths.stash, name: "\(title).txt")
            if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil { return [url] }
        }
        return []
    }
}

private final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []
    func append(_ url: URL) { lock.lock(); storage.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return storage }
}

// MARK: - Drag source

/// Transparent AppKit overlay on top of a shelf tile (or the "drag all" handle). It handles
/// selection clicks, double-click to open, right-click menus and multi-file drags out.
final class FileDragSourceView: NSView, NSDraggingSource {
    /// nil means "all items in the store".
    var item: ShelfItem?
    weak var store: ShelfStore?
    private var mouseDownEvent: NSEvent?
    private var selectionChangedOnDown = false
    private var draggedURLs: [URL] = []

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        mouseDownEvent = event
        selectionChangedOnDown = false
        guard let store, let item else { return }
        if event.clickCount == 2 {
            FileActions.open(store.targets(for: item).map(\.url))
            mouseDownEvent = nil
            return
        }
        let modifiers = event.modifierFlags
        if !store.selection.contains(item.id) || modifiers.contains(.command) || modifiers.contains(.shift) {
            store.click(item, modifiers: modifiers)
            selectionChangedOnDown = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if mouseDownEvent != nil, !selectionChangedOnDown, let item, let store {
            store.click(item, modifiers: [])
        }
        mouseDownEvent = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent, let store else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard hypot(dx, dy) > 4 else { return }
        mouseDownEvent = nil

        let targets = item.map { store.targets(for: $0) } ?? store.items
        guard !targets.isEmpty else { return }
        draggedURLs = targets.map(\.url)
        let origin = convert(down.locationInWindow, from: nil)
        let draggingItems: [NSDraggingItem] = targets.enumerated().map { index, target in
            let draggingItem = NSDraggingItem(pasteboardWriter: target.url as NSURL)
            let image = Thumbnails.shared.cached(for: target.url, size: 56) ?? Thumbnails.shared.icon(for: target.url)
            let offset = CGFloat(min(index, 6)) * 4
            draggingItem.setDraggingFrame(
                NSRect(x: origin.x - 28 + offset, y: origin.y - 28 - offset, width: 56, height: 56), contents: image)
            return draggingItem
        }
        AppModel.shared.notch.beginOutgoingDrag()
        let session = beginDraggingSession(with: draggingItems, event: down, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic] : [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let sharedInternally = AppModel.shared.notch.endOutgoingDrag()
        if operation != [], !sharedInternally, AppSettings.shared.removeAfterDragOut {
            store?.remove(urls: draggedURLs)
        }
        draggedURLs = []
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let store else { return }
        if let item, !store.selection.contains(item.id) {
            store.selection = [item.id]
        }
        let menu = ShelfMenu.build(store: store, item: item, anchor: self)
        AppModel.shared.notch.lockInteraction()
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        AppModel.shared.notch.unlockInteraction()
    }
}

struct FileDragSource: NSViewRepresentable {
    var item: ShelfItem?
    let store: ShelfStore

    func makeNSView(context: Context) -> FileDragSourceView {
        let view = FileDragSourceView()
        view.item = item
        view.store = store
        return view
    }

    func updateNSView(_ view: FileDragSourceView, context: Context) {
        view.item = item
        view.store = store
    }
}

/// Lets a borderless window be moved by dragging this area.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}
