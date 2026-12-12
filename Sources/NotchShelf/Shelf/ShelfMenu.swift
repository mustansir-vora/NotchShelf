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
        if !urls.isEmpty { menu.addItem(shareLinkItem(urls)) }
        menu.addItem(.separator())

        // Conversions and tools, from the conversion registry.
        let available = ConvertRegistry.available(for: urls)
        let formats = available.filter { $0.kind == .format }
        let tools = available.filter { $0.kind == .tool && !["archive.zip", "archive.extract"].contains($0.id) }
        if !formats.isEmpty {
            menu.addItem(submenuItem("Convert to", symbol: "arrow.triangle.2.circlepath", conversions: formats, urls: urls, store: store))
        }
        if !tools.isEmpty {
            menu.addItem(submenuItem("Tools", symbol: "wrench.and.screwdriver", conversions: tools, urls: urls, store: store))
        }
        if allImages {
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
        if allPDFOrImages {
            menu.addItem(ClosureMenuItem("Copy Text (OCR)", symbol: "text.viewfinder") {
                Task { @MainActor in await FileActions.copyText(from: urls) }
            })
        }
        if let zip = ConvertRegistry.conversion(id: "archive.zip") {
            menu.addItem(ClosureMenuItem("Compress to ZIP", symbol: "doc.zipper") {
                ConvertQueue.shared.start(zip, files: urls, store: store)
            })
        }
        if let extract = available.first(where: { $0.id == "archive.extract" }) {
            menu.addItem(ClosureMenuItem("Extract", symbol: "archivebox") {
                ConvertQueue.shared.start(extract, files: urls, store: store)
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

    /// A submenu of conversions, grouped under headings when they span several groups. Ones
    /// whose engine isn't installed stay listed with what they need.
    static func submenuItem(_ title: String, symbol: String, conversions: [Conversion], urls: [URL], store: ShelfStore?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.submenu = conversionMenu(conversions) { ConvertQueue.shared.start($0, files: urls, store: store) }
        return item
    }

    /// Share Link ▸: an encrypted Litterbox link, or a link to your own R2 bucket.
    static func shareLinkItem(_ urls: [URL]) -> NSMenuItem {
        let item = NSMenuItem(title: "Share Link", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "link.badge.plus", accessibilityDescription: nil)
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let links = ShareLinks.shared
        submenu.addItem(.sectionHeader(title: "Encrypted, on Litterbox"))
        for hours in [72, 24, 12, 1] {
            let title = hours == 72 ? "3 Days" : hours == 24 ? "1 Day" : hours == 12 ? "12 Hours" : "1 Hour"
            submenu.addItem(ClosureMenuItem(title, symbol: hours == 72 ? "lock.fill" : nil) { links.share(urls, host: .litterbox, hours: hours) })
        }
        submenu.addItem(.sectionHeader(title: "Your Cloudflare R2 bucket"))
        if links.r2 != nil {
            for days in [3, 7, 1] {
                submenu.addItem(ClosureMenuItem("\(days) Day\(days == 1 ? "" : "s")", symbol: days == 3 ? "externaldrive.fill.badge.icloud" : nil) {
                    links.share(urls, host: .r2, hours: days * 24)
                })
            }
        } else {
            submenu.addItem(ClosureMenuItem("Set Up R2…", symbol: "gearshape") {
                AppModel.shared.notch.collapse()
                AppModel.shared.showSettings()
            })
        }
        if links.isBusy {
            submenu.addItem(.separator())
            submenu.addItem(ClosureMenuItem("Cancel Upload", symbol: "xmark.circle") { links.cancel() })
        }
        if urls.count > 1 { item.toolTip = "Several files are zipped into one link." }
        item.submenu = submenu
        return item
    }

    /// Conversions as a menu, grouped, with what each needs installed.
    static func conversionMenu(_ conversions: [Conversion], checked: String? = nil, action: @escaping (Conversion) -> Void) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let groups = ConvertGroup.allCases.filter { group in conversions.contains { $0.group == group } }
        for group in groups {
            if groups.count > 1 {
                if submenu.numberOfItems > 0 { submenu.addItem(.separator()) }
                submenu.addItem(NSMenuItem.sectionHeader(title: group.rawValue))
            }
            let inGroup = conversions.filter { $0.group == group }
            // Ready ones first, then the ones that need something installed.
            for conversion in inGroup.filter({ $0.engine != nil }) + inGroup.filter({ $0.engine == nil }) {
                let entry = ClosureMenuItem(conversion.title, symbol: conversion.symbol) { action(conversion) }
                if conversion.id == checked { entry.state = .on }
                if let missing = conversion.missingEngine {
                    entry.badge = NSMenuItemBadge(string: "needs \(missing.name)")
                } else if conversion.engine != .builtIn, let engine = conversion.engine {
                    entry.toolTip = "Uses \(engine.name)"
                }
                if let note = conversion.note { entry.toolTip = [entry.toolTip, note].compactMap { $0 }.joined(separator: ". ") }
                submenu.addItem(entry)
            }
        }
        return submenu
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
