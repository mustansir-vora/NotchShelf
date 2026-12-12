import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// Central object that owns every feature and wires them together.
@MainActor
final class AppModel {
    static let shared = AppModel()

    let settings = AppSettings.shared
    let shelf = ShelfStore(label: "Shelf", persistenceURL: Paths.isTestRun ? nil : Paths.shelfFile)
    let basketStore = ShelfStore(label: "Basket", persistenceURL: nil)
    let media = MediaController()
    let calendar = CalendarModel()
    let clipboard = ClipboardStore(folder: Paths.isTestRun ? Paths.testRunFolder : nil)
    let dragMonitor = DragMonitor()
    let notch = NotchController()
    private(set) lazy var basket = BasketController(store: basketStore)
    private(set) lazy var clipboardPanel = ClipboardPanelController(store: clipboard)

    private let volume = VolumeMonitor()
    private let battery = BatteryMonitor()
    private let capsLock = CapsLockMonitor()
    private let keyTap = MediaKeyTap()
    private var statusItem: StatusItemController?
    private var settingsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var launchedAt = Date()
    private var accessTimer: Timer?

    func start() {
        launchedAt = Date()
        notch.start()
        dragMonitor.onJiggle = { [weak self] point in
            guard let self, self.settings.basketEnabled else { return }
            self.basket.show(at: point)
        }
        // The notch installs its own drag callbacks; chain the basket's on top.
        let notchEnded = dragMonitor.onDragEnded
        dragMonitor.onDragEnded = { [weak self] in
            notchEnded?()
            self?.basket.dragEnded()
        }
        dragMonitor.start()

        if settings.mediaEnabled { media.start() }
        media.refreshPlayers()
        clipboard.start()
        startSystemMonitors()
        ShortcutCenter.shared.register(.init(
            id: "clipboard.panel", title: "Open clipboard history", defaultShortcut: .clipboardDefault,
            isActive: { [weak self] in
                guard let self else { return false }
                return self.settings.clipboardEnabled && self.settings.clipboardHotkey
            },
            handler: { [weak self] in self?.clipboardPanel.toggle() }))
        ToolCenter.shared.start()
        applySettings()

        statusItem = StatusItemController(model: self)
        // Accessibility can be granted at any time in System Settings; pick it up by itself.
        accessTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncKeyTap() }
        }
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.applySettings() }
            .store(in: &cancellables)
        DebugSnapshots.runIfRequested(model: self)
        SelfTest.runIfRequested()
    }

    func stop() {
        media.stop()
        for tool in ToolCenter.shared.tools where tool.isRunning { tool.stop() }
        accessTimer?.invalidate()
        keyTap.stop()
    }

    // MARK: Settings

    private func applySettings() {
        // Media helper process
        if settings.mediaEnabled { media.start() } else { media.stop() }

        // Global shortcuts follow their features' switches; tools start and stop with theirs.
        // (Deferred: this runs in objectWillChange, before the new values are stored.)
        DispatchQueue.main.async {
            ShortcutCenter.shared.refresh()
            ToolCenter.shared.sync()
        }

        syncKeyTap()
        statusItem?.setVisible(settings.showMenuBarIcon)
    }

    /// Replacing the system HUD needs an event tap, which needs Accessibility access.
    /// Runs on every settings change and every 1.5 s.
    private func syncKeyTap() {
        let trusted = Permissions.accessibilityGranted
        let wanted = settings.replaceSystemHUD && (settings.volumeHUD || settings.brightnessHUD)
        if wanted && trusted && !keyTap.isRunning {
            if keyTap.start(), Date().timeIntervalSince(launchedAt) > 3 {
                Haptics.play(.levelChange)
                HUDCenter.shared.message("Volume & brightness keys now use NotchShelf", symbol: "checkmark.circle.fill")
            }
        } else if keyTap.isRunning && (!wanted || !trusted) {
            keyTap.stop()
        }
        let status = SystemHUDStatus.shared
        if status.trusted != trusted { status.trusted = trusted }
        if status.interceptorRunning != keyTap.isRunning { status.interceptorRunning = keyTap.isRunning }
    }

    var keyTapRunning: Bool { keyTap.isRunning }

    // MARK: HUD sources

    private func startSystemMonitors() {
        volume.onChange = { [weak self] level, muted in
            guard let self, self.settings.volumeHUD, Date().timeIntervalSince(self.launchedAt) > 1 else { return }
            HUDCenter.shared.show(.volume(level: level, muted: muted))
        }
        volume.start()

        battery.onChange = { [weak self] state, previous in
            guard let self, self.settings.batteryHUD else { return }
            if let previous, previous.pluggedIn != state.pluggedIn {
                HUDCenter.shared.show(.battery(percent: state.percent, charging: state.charging, pluggedIn: state.pluggedIn),
                                      duration: 2.5)
            } else if !state.pluggedIn, [20, 10, 5].contains(state.percent), previous?.percent != state.percent {
                HUDCenter.shared.show(.battery(percent: state.percent, charging: false, pluggedIn: false), duration: 3)
            }
        }
        battery.start()

        capsLock.onChange = { [weak self] on in
            guard let self, self.settings.capsLockHUD else { return }
            HUDCenter.shared.show(.capsLock(on: on), duration: 1.4)
        }
        capsLock.start()

        keyTap.handler = { [weak self] key, isDown, flags in
            guard let self, self.settings.replaceSystemHUD else { return false }
            let fine = flags.contains(.shift) && flags.contains(.option)
            let step: Float = fine ? 1.0 / 64.0 : 1.0 / 16.0
            switch key {
            case .soundUp, .soundDown, .mute:
                guard self.settings.volumeHUD else { return false }
                if isDown {
                    if key == .mute {
                        AudioOutput.setMuted(!AudioOutput.isMuted())
                    } else {
                        let current = AudioOutput.volume() ?? 0
                        let target = key == .soundUp ? current + step : current - step
                        AudioOutput.setVolume((target * 64).rounded() / 64)
                    }
                    // Always show the HUD on key press, even when already at 0% / 100%.
                    HUDCenter.shared.show(.volume(level: AudioOutput.volume() ?? 0, muted: AudioOutput.isMuted()))
                }
                return true
            case .brightnessUp, .brightnessDown:
                guard self.settings.brightnessHUD, let current = Brightness.get() else { return false }
                if isDown {
                    let target = key == .brightnessUp ? current + step : current - step
                    Brightness.set(target)
                    HUDCenter.shared.show(.brightness(level: Brightness.get() ?? target))
                }
                return true
            }
        }
    }

    // MARK: Clipboard

    /// Copies a clipboard item, and pastes it too when the cursor is in a field or document
    /// that takes a paste.
    func pickClipboardItem(_ item: ClipboardItem, plain: Bool = false) {
        clipboard.copy(item, plain: plain)
        guard settings.pasteOnSelect else {
            HUDCenter.shared.message("Copied", symbol: "doc.on.clipboard.fill", duration: 1.2)
            return
        }
        guard Permissions.accessibilityGranted else {
            // Say once per launch why it only copied.
            let hint = !accessibilityHintShown
            accessibilityHintShown = true
            HUDCenter.shared.message(hint ? "Copied. Allow Accessibility to paste it too" : "Copied",
                                     symbol: "doc.on.clipboard.fill", duration: hint ? 2.5 : 1.2)
            return
        }
        // The notch and the history window never take focus from the app in front, so it's the
        // one to ask, and the one that gets the paste once they close.
        let target = NSWorkspace.shared.frontmostApplication
        guard PasteTarget.canPaste(in: target) else {
            HUDCenter.shared.message("Copied", symbol: "doc.on.clipboard.fill", duration: 1.2)
            return
        }
        notch.collapse()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard NSWorkspace.shared.frontmostApplication == target else { return }
            Permissions.paste()
        }
    }
    private var accessibilityHintShown = false

    // MARK: Windows

    func showSettings() {
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView(model: self))
            let window = NSWindow(contentViewController: hosting)
            window.title = "NotchShelf Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 640, height: 600))
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
