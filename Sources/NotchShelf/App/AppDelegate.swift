import AppKit

@main
@MainActor
enum NotchShelfApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["NOTCHSHELF_TESTWINDOW"] != nil {
            TestWindowHost.show()
            return
        }
        AppModel.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.stop()
        if Paths.isTestRun { try? FileManager.default.removeItem(at: Paths.testRunFolder) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppModel.shared.showSettings()
        return true
    }
}

/// Menu bar icon with quick access to every feature.
@MainActor
final class StatusItemController: NSObject {
    private let model: AppModel
    private var item: NSStatusItem?

    init(model: AppModel) {
        self.model = model
        super.init()
        setVisible(model.settings.showMenuBarIcon)
    }

    func setVisible(_ visible: Bool) {
        if visible, item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: "NotchShelf")
            item.menu = buildMenu()
            self.item = item
        } else if !visible, let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Home", symbol: "house") { [weak self] in
            self?.model.notch.expand(tab: .home, pin: true)
        })
        menu.addItem(ClosureMenuItem("Open Shelf", symbol: "tray.full") { [weak self] in
            self?.model.notch.expand(tab: .shelf, pin: true)
        })
        menu.addItem(ClosureMenuItem("Show Basket", symbol: "basket") { [weak self] in
            self?.model.basket.showCentered()
        })
        let clipboard = ClosureMenuItem("Clipboard History", symbol: "doc.on.clipboard") { [weak self] in
            self?.model.clipboardPanel.show()
        }
        clipboard.keyEquivalent = " "
        clipboard.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(clipboard)
        menu.addItem(.separator())
        let settings = ClosureMenuItem("Settings…", symbol: "gearshape") { [weak self] in
            self?.model.showSettings()
        }
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit NotchShelf", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        return menu
    }
}
