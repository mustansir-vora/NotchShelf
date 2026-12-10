import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Floating panel that can take keyboard focus without activating the app (Spotlight-style).
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The clipboard history window opened with ⌘⇧Space.
@MainActor
final class ClipboardPanelController: NSObject, NSWindowDelegate {
    private var panel: KeyablePanel?
    private let state = ClipboardBrowserState()
    private var keyMonitor: Any?
    private let store: ClipboardStore

    init(store: ClipboardStore) {
        self.store = store
    }

    var isVisible: Bool { panel?.isVisible ?? false }
    var debugContentView: NSView? { panel?.contentView }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        state.query = ""
        state.favoritesOnly = false
        state.selectedID = state.filtered(store.items).first?.id

        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - frame.height * 0.18))
        }
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
        installKeyMonitor()
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        removeKeyMonitor()
        panel.orderOut(nil)
    }

    private func makePanel() -> KeyablePanel {
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 480),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let view = ClipboardPanelView(store: store, state: state) { [weak self] item in
            self?.pick(item)
        } onClose: { [weak self] in
            self?.hide()
        }
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        panel.contentView = hosting
        return panel
    }

    private func pick(_ item: ClipboardItem) {
        hide()
        AppModel.shared.pickClipboardItem(item)
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    // MARK: Keyboard navigation

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handleKey(event) ? nil : event }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard panel?.isKeyWindow == true else { return false }
        let items = state.filtered(store.items)
        let index = items.firstIndex { $0.id == state.selectedID }
        switch Int(event.keyCode) {
        case kVK_Escape:
            hide()
            return true
        case kVK_DownArrow:
            let next = min((index ?? -1) + 1, items.count - 1)
            if next >= 0 { state.selectedID = items[next].id }
            return true
        case kVK_UpArrow:
            let previous = max((index ?? 1) - 1, 0)
            if !items.isEmpty { state.selectedID = items[previous].id }
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let index { pick(items[index]) } else if let first = items.first { pick(first) }
            return true
        default:
            if event.modifierFlags.contains(.command), let characters = event.charactersIgnoringModifiers,
               let digit = Int(characters), (1...9).contains(digit), digit <= items.count {
                pick(items[digit - 1])
                return true
            }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "f",
               let index, items.indices.contains(index) {
                store.toggleFavorite(items[index])
                return true
            }
            return false
        }
    }
}

private struct ClipboardPanelView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var state: ClipboardBrowserState
    let onPick: (ClipboardItem) -> Void
    let onClose: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "doc.on.clipboard.fill")
                    .foregroundStyle(Color.accentColor)
                Text("Clipboard")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Text("↩ paste · ↑↓ move · ⌘F favorite · esc close")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 4)
            .background(WindowDragArea())
            ClipboardSearchBar(state: state, focused: $searchFocused)
            ClipboardList(store: store, state: state, onPick: onPick)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ZStack {
                VisualEffectBackground(material: .hudWindow)
                Color.black.opacity(0.35)
            })
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
        .preferredColorScheme(.dark)
        .onAppear { searchFocused = true }
        .onChange(of: state.query) { _, _ in
            state.selectedID = state.filtered(store.items).first?.id
        }
        .onChange(of: state.favoritesOnly) { _, _ in
            state.selectedID = state.filtered(store.items).first?.id
        }
    }
}

// MARK: - Global hotkey

/// System-wide keyboard shortcut via Carbon (no Accessibility permission needed).
final class HotKey {
    private var reference: EventHotKeyRef?
    private let identifier: UInt32
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var nextIdentifier: UInt32 = 1
    private static var handlerInstalled = false

    init?(keyCode: Int, modifiers: Int, handler: @escaping () -> Void) {
        Self.installHandler()
        identifier = Self.nextIdentifier
        Self.nextIdentifier += 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x4E_53_48_46), id: identifier)  // 'NSHF'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID,
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr else { return nil }
        Self.handlers[identifier] = handler
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        Self.handlers[identifier] = nil
    }

    deinit { unregister() }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let id = hotKeyID.id
            DispatchQueue.main.async { HotKey.handlers[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
