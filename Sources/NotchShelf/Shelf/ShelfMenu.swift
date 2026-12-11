import AppKit
import Quartz
import UniformTypeIdentifiers

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func fire() { handler() }
}

/// Builds the right-click menu for shelf and basket items.
@MainActor
enum ShelfMenu {
    static func build(store: ShelfStore, item: ShelfItem?, anchor: NSView) -> NSMenu {
        let targets = store.targets(for: item)
        let urls = targets.map(\.url)
        let count = urls.count
        let plural = count == 1 ? "" : " \(count) Items"
        let menu = NSMenu()
        menu.autoenablesItems = false

        let allImages = !urls.isEmpty && urls.allSatisfy(FileActions.isImage)
        let allVideos = !urls.isEmpty && urls.allSatisfy(FileActions.isVideo)
        let allPDFOrImages = !urls.isEmpty && urls.allSatisfy { FileActions.isImage($0) || FileActions.isPDF($0) }
        let isShelf = store === AppModel.shared.shelf

        menu.addItem(ClosureMenuItem("Open\(plural)", symbol: "arrow.up.forward.app") { FileActions.open(urls) })
        menu.addItem(ClosureMenuItem("Quick Look", symbol: "eye") { FileActions.quickLook(urls) })
        menu.addItem(ClosureMenuItem("Show in Finder", symbol: "folder") { FileActions.reveal(urls) })
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem("Copy\(plural)", symbol: "doc.on.doc") { FileActions.copyFiles(urls) })
        menu.addItem(ClosureMenuItem(count == 1 ? "Copy Path" : "Copy Paths", symbol: "link") { FileActions.copyPaths(urls) })
        menu.addItem(ClosureMenuItem("Share…", symbol: "square.and.arrow.up") { FileActions.share(urls, from: anchor) })
        menu.addItem(ClosureMenuItem("AirDrop", symbol: "airplayaudio") { FileActions.airDrop(urls) })
        menu.addItem(.separator())

        // Conversions and tools
        if allImages {
            let convert = NSMenuItem(title: "Convert Image", action: nil, keyEquivalent: "")
            convert.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
            let submenu = NSMenu()
            for (title, type) in [("PNG", UTType.png), ("JPEG", .jpeg), ("HEIC", .heic), ("TIFF", .tiff),
                                  ("BMP", .bmp), ("GIF", .gif)] {
                submenu.addItem(ClosureMenuItem(title) {
                    let results = urls.compactMap { FileActions.convertImage($0, to: type) }
                    finish(results, store: store, message: "Converted to \(title)")
                })
            }
            convert.submenu = submenu
            menu.addItem(convert)
            menu.addItem(ClosureMenuItem("Compress Image", symbol: "arrow.down.right.and.arrow.up.left") {
                let results = urls.compactMap { FileActions.compressImage($0) }
                finish(results, store: store, message: "Compressed")
            })
            menu.addItem(ClosureMenuItem("Remove Background", symbol: "person.crop.rectangle") {
                Task { @MainActor in
                    HUDCenter.shared.message("Removing background…", symbol: "wand.and.stars", duration: 8)
                    var results: [URL] = []
                    for url in urls {
                        if let out = await FileActions.removeBackground(url) { results.append(out) }
                    }
                    finish(results, store: store, message: "Background removed")
                }
            })
        }
        if allVideos {
            let compress = NSMenuItem(title: "Compress Video", action: nil, keyEquivalent: "")
            compress.image = NSImage(systemSymbolName: "film", accessibilityDescription: nil)
            let sizes = NSMenu()
            for preset in VideoPreset.allCases {
                sizes.addItem(ClosureMenuItem(preset.title) {
                    Task { @MainActor in
                        HUDCenter.shared.message("Compressing video…", symbol: "film", duration: 1.5)
                        var results: [URL] = []
                        for url in urls {
                            if let out = await MediaActions.compressVideo(url, preset: preset) { results.append(out) }
                        }
                        finish(results, store: store, message: "Video compressed")
                    }
                })
            }
            compress.submenu = sizes
            menu.addItem(compress)
            menu.addItem(ClosureMenuItem("Make GIF", symbol: "photo.stack") {
                Task { @MainActor in
                    HUDCenter.shared.message("Making GIF…", symbol: "photo.stack", duration: 1.5)
                    var results: [URL] = []
                    for url in urls {
                        if let out = await MediaActions.makeGIF(from: url) { results.append(out) }
                    }
                    finish(results, store: store, message: "GIF created")
                }
            })
            menu.addItem(ClosureMenuItem("Extract Audio", symbol: "waveform") {
                Task { @MainActor in
                    var results: [URL] = []
                    var silent = 0
                    for url in urls {
                        if !(await MediaActions.hasAudio(url)) {
                            silent += 1
                        } else if let out = await MediaActions.extractAudio(url) {
                            results.append(out)
                        }
                    }
                    if results.isEmpty && silent > 0 {
                        HUDCenter.shared.message(silent == 1 ? "This video has no sound" : "These videos have no sound",
                                                 symbol: "speaker.slash.fill")
                    } else {
                        finish(results, store: store, message: "Audio saved")
                    }
                }
            })
        }
        if allPDFOrImages {
            menu.addItem(ClosureMenuItem("Copy Text (OCR)", symbol: "text.viewfinder") {
                Task { @MainActor in await FileActions.copyText(from: urls) }
            })
            if count > 1 {
                menu.addItem(ClosureMenuItem("Combine into PDF", symbol: "doc.richtext") {
                    finish([FileActions.mergeIntoPDF(urls)].compactMap { $0 }, store: store, message: "PDF created")
                })
            }
        }
        menu.addItem(ClosureMenuItem("Compress to ZIP", symbol: "doc.zipper") {
            Task { @MainActor in
                HUDCenter.shared.message("Compressing…", symbol: "doc.zipper", duration: 10)
                let result = await FileActions.zip(urls)
                finish([result].compactMap { $0 }, store: store, message: "ZIP created")
            }
        })
        if count == 1, let url = urls.first, FileActions.isZip(url) {
            menu.addItem(ClosureMenuItem("Extract Archive", symbol: "archivebox") {
                Task { @MainActor in
                    let result = await FileActions.unzip(url)
                    finish([result].compactMap { $0 }, store: store, message: "Extracted")
                }
            })
        }
        menu.addItem(.separator())

        if count == 1, let target = targets.first {
            menu.addItem(ClosureMenuItem("Rename…", symbol: "pencil") {
                if let renamed = FileActions.rename(target.url) {
                    store.replace(target, with: renamed)
                    Thumbnails.shared.invalidate(target.url)
                }
            })
        }
        menu.addItem(ClosureMenuItem("Move to…", symbol: "folder.badge.plus") {
            let moved = FileActions.transfer(urls, move: true)
            if !moved.isEmpty {
                store.remove(urls: urls)
                store.add(moved)
            }
        })
        menu.addItem(ClosureMenuItem("Save to \(MediaActions.saveFolderName)", symbol: "arrow.down.circle") {
            let saved = MediaActions.save(urls, to: MediaActions.saveFolder)
            if !saved.isEmpty {
                HUDCenter.shared.message("Saved to \(MediaActions.saveFolderName)", symbol: "arrow.down.circle.fill")
            }
        })
        menu.addItem(ClosureMenuItem("Copy to…", symbol: "plus.square.on.square") {
            let copied = FileActions.transfer(urls, move: false)
            if !copied.isEmpty { HUDCenter.shared.message("Copied \(copied.count) item\(copied.count == 1 ? "" : "s")") }
        })
        menu.addItem(ClosureMenuItem("Move to Trash", symbol: "trash") { FileActions.trash(urls, store: store) })
        menu.addItem(.separator())

        if !isShelf {
            menu.addItem(ClosureMenuItem("Move to Shelf", symbol: "tray.and.arrow.up") {
                AppModel.shared.shelf.add(urls)
                store.remove(urls: urls)
            })
        }
        menu.addItem(ClosureMenuItem("Remove from \(store.label)", symbol: "xmark.circle") {
            store.remove(ids: Set(targets.map(\.id)))
        })
        menu.addItem(ClosureMenuItem("Clear \(store.label)", symbol: "xmark.bin") { store.clear() })
        return menu
    }

    private static func finish(_ results: [URL], store: ShelfStore, message: String) {
        if results.isEmpty {
            HUDCenter.shared.message("That didn't work", symbol: "exclamationmark.triangle.fill")
        } else {
            store.add(results)
            store.selection = Set(store.items.filter { results.contains($0.url) }.map(\.id))
            HUDCenter.shared.message(message)
        }
    }
}

/// Shows the system Quick Look panel for a list of files.
final class QuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLook()
    private var urls: [URL] = []

    func show(_ urls: [URL]) {
        self.urls = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls[index] as NSURL
    }
}
