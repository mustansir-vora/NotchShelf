import AppKit
import ApplicationServices

/// Sends a reply through the Messages app. The text and chat go to AppleScript as arguments,
/// never pasted into the script, so nothing in a message can change what the script does.
/// macOS asks once for permission to control Messages.
enum MessageSender {
    static func arguments(text: String, chatID: String) -> [String] {
        ["-e", "on run argv",
         "-e", "tell application \"Messages\" to send (item 1 of argv) to chat id (item 2 of argv)",
         "-e", "end run",
         "--", text, chatID]
    }

    static func send(_ text: String, to chatID: String) async throws {
        let result = try await ProcessRunner.run("/usr/bin/osascript", arguments(text: text, chatID: chatID), timeout: 30)
        guard result.status == 0 else {
            let reason = result.stderr
            if reason.contains("-1743") || reason.contains("Not authorized") {
                throw ShareError.message("NotchShelf isn't allowed to control Messages. Allow it in System Settings › Privacy & Security › Automation.")
            }
            throw ShareError.message("Messages couldn't send it: \(reason.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? reason)")
        }
    }
}

/// WhatsApp and Telegram can't be sent to by other apps. NotchShelf opens the chat with your
/// text typed in, and you press Send.
enum MessageDrafts {
    enum App: String, CaseIterable, Identifiable {
        case whatsApp = "WhatsApp"
        case telegram = "Telegram"
        var id: String { rawValue }

        var bundleIDs: [String] {
            switch self {
            case .whatsApp: return ["net.whatsapp.WhatsApp"]
            case .telegram: return ["ru.keepcoder.Telegram", "org.telegram.desktop"]
            }
        }

        var isInstalled: Bool { bundleIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil } }
    }

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
    }

    /// The link that opens a draft. `to` is a phone number (any format) or, for Telegram, a
    /// @username; empty lets you pick the chat in the app.
    static func url(_ app: App, to recipient: String, text: String, installed: Bool) -> URL? {
        let to = recipient.trimmingCharacters(in: .whitespaces)
        let digits = to.filter(\.isNumber)
        let message = encode(text)
        switch app {
        case .whatsApp:
            if installed {
                return URL(string: "whatsapp://send?" + (digits.isEmpty ? "" : "phone=\(digits)&") + "text=\(message)")
            }
            return URL(string: "https://wa.me/\(digits)?text=\(message)")
        case .telegram:
            let username = to.hasPrefix("@") ? String(to.dropFirst()) : to
            let isUsername = !username.isEmpty && username.range(of: #"^[A-Za-z][A-Za-z0-9_]{3,31}$"#, options: .regularExpression) != nil
            if installed {
                if isUsername { return URL(string: "tg://resolve?domain=\(username)&text=\(message)") }
                if !digits.isEmpty { return URL(string: "tg://resolve?phone=\(digits)&text=\(message)") }
                return URL(string: "tg://msg?text=\(message)")
            }
            if isUsername { return URL(string: "https://t.me/\(username)?text=\(message)") }
            if !digits.isEmpty { return URL(string: "https://t.me/+\(digits)?text=\(message)") }
            return URL(string: "https://t.me/share/url?url=&text=\(message)")
        }
    }

    @MainActor
    static func open(_ app: App, to recipient: String, text: String) -> Bool {
        guard let url = url(app, to: recipient, text: text, installed: app.isInstalled) else { return false }
        return NSWorkspace.shared.open(url)
    }
}

// MARK: - Notification banners (experimental)

/// Something shaped like an accessibility element, so the banner logic can be tested on a
/// made-up tree.
protocol BannerElement {
    var role: String { get }
    var subrole: String { get }
    var label: String { get }
    var value: String { get }
    var title: String { get }
    var identifier: String { get }
    var children: [Self] { get }
    var actions: [String] { get }
    @discardableResult func perform(_ action: String) -> Bool
    @discardableResult func setValue(_ text: String) -> Bool
}

/// A notification banner on screen.
struct NotificationBanner: Equatable {
    var app: String
    var title: String
    var body: String
    var canReply: Bool
    var key: String { "\(app)|\(title)|\(body)" }
}

/// Reads banners out of Notification Center's accessibility tree and replies through them.
/// Apple doesn't document this tree and changes it between versions, so it's experimental.
enum BannerReader {
    static let subroles: Set<String> = ["AXNotificationCenterBanner", "AXNotificationCenterAlert"]

    static func find<E: BannerElement>(in root: E, depth: Int = 0) -> [(NotificationBanner, E)] {
        guard depth < 14 else { return [] }
        if subroles.contains(root.subrole) { return [(parse(root), root)] }
        return root.children.prefix(60).flatMap { find(in: $0, depth: depth + 1) }
    }

    static func parse<E: BannerElement>(_ element: E) -> NotificationBanner {
        var texts: [String] = []
        collectTexts(element, into: &texts, depth: 0)
        let parts = element.label.components(separatedBy: ", ")
        var app = parts.count >= 3 ? parts[0] : element.identifier
        var title = texts.first ?? (parts.count >= 2 ? parts[parts.count >= 3 ? 1 : 0] : element.label)
        var body = texts.count > 1 ? texts.dropFirst().joined(separator: " ") : (parts.count >= 3 ? parts.dropFirst(2).joined(separator: ", ") : "")
        if texts.isEmpty, parts.count == 2 { title = parts[0]; body = parts[1] }
        if app.isEmpty { app = "Notification" }
        title = title.trimmingCharacters(in: .whitespaces)
        body = body.trimmingCharacters(in: .whitespaces)
        return NotificationBanner(app: app, title: title, body: body, canReply: replyAction(element) != nil)
    }

    private static func collectTexts<E: BannerElement>(_ element: E, into texts: inout [String], depth: Int) {
        guard depth < 8 else { return }
        if element.role == "AXStaticText" {
            let text = element.value.isEmpty ? element.title : element.value
            if !text.isEmpty { texts.append(text) }
        }
        for child in element.children { collectTexts(child, into: &texts, depth: depth + 1) }
    }

    /// The banner's Reply action. Custom actions read "Name:Reply\nTarget:…".
    static func replyAction<E: BannerElement>(_ element: E) -> String? {
        element.actions.first { action in
            let name = action.hasPrefix("Name:") ? String(action.dropFirst(5).prefix { $0 != "\n" }) : action
            return name.localizedCaseInsensitiveCompare("Reply") == .orderedSame
        }
    }

    static func firstElement<E: BannerElement>(in element: E, depth: Int = 0, where match: (E) -> Bool) -> E? {
        if match(element) { return element }
        guard depth < 10 else { return nil }
        for child in element.children {
            if let found = firstElement(in: child, depth: depth + 1, where: match) { return found }
        }
        return nil
    }

    /// Opens the banner's reply field, types `text` and sends it. `refreshed` gives the banner
    /// again after the field has appeared.
    static func reply<E: BannerElement>(_ banner: E, text: String, refreshed: () -> E?, pause: () async -> Void) async -> Bool {
        guard let action = replyAction(banner), banner.perform(action) else { return false }
        await pause()
        let current = refreshed() ?? banner
        guard let field = firstElement(in: current, where: { ["AXTextField", "AXTextArea"].contains($0.role) }),
              field.setValue(text) else { return false }
        await pause()
        if let send = firstElement(in: current, where: { $0.role == "AXButton" && ($0.title == "Send" || $0.label == "Send") }) {
            return send.perform(kAXPressAction as String)
        }
        return field.perform("AXConfirm")
    }
}

/// The real accessibility tree.
struct AXElement: BannerElement {
    let ref: AXUIElement

    private func string(_ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, attribute as CFString, &value) == .success else { return "" }
        return value as? String ?? ""
    }

    var role: String { string(kAXRoleAttribute as String) }
    var subrole: String { string(kAXSubroleAttribute as String) }
    var label: String { string(kAXDescriptionAttribute as String) }
    var value: String { string(kAXValueAttribute as String) }
    var title: String { string(kAXTitleAttribute as String) }
    var identifier: String { string(kAXIdentifierAttribute as String) }

    var children: [AXElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, kAXChildrenAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list.map(AXElement.init)
    }

    var actions: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(ref, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    func perform(_ action: String) -> Bool { AXUIElementPerformAction(ref, action as CFString) == .success }
    func setValue(_ text: String) -> Bool { AXUIElementSetAttributeValue(ref, kAXValueAttribute as CFString, text as CFString) == .success }
}

/// Watches Notification Center for new banners while banner replies are on.
@MainActor
final class BannerWatcher {
    static let bundleID = "com.apple.notificationcenterui"

    var onBanner: ((NotificationBanner) -> Void)?
    private(set) var current: NotificationBanner?
    private var observer: AXObserver?
    private var pid: pid_t = 0
    private var seen: [String] = []
    private var checkTimer: Timer?
    private var scanTask: Task<Void, Never>?

    var isWatching: Bool { observer != nil }

    func start() {
        attach()
        checkTimer?.invalidate()
        // Notification Center can restart; follow it.
        checkTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first?.processIdentifier
                if running != self.pid || self.observer == nil { self.attach() }
            }
        }
    }

    func stop() {
        checkTimer?.invalidate()
        checkTimer = nil
        scanTask?.cancel()
        detach()
        current = nil
    }

    func dismiss() { current = nil }

    private func attach() {
        detach()
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first else { return }
        pid = app.processIdentifier
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let watcher = Unmanaged<BannerWatcher>.fromOpaque(refcon).takeUnretainedValue()
            Task { @MainActor in watcher.scheduleScan() }
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return }
        let element = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowCreatedNotification, kAXCreatedNotification, kAXLayoutChangedNotification] {
            AXObserverAddNotification(created, element, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
    }

    private func detach() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
    }

    private func scheduleScan() {
        scanTask?.cancel()
        scanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.scan()
        }
    }

    private func banners() -> [(NotificationBanner, AXElement)] {
        guard pid != 0 else { return [] }
        return BannerReader.find(in: AXElement(ref: AXUIElementCreateApplication(pid)))
    }

    private func scan() {
        for (banner, _) in banners() where !seen.contains(banner.key) {
            seen.append(banner.key)
            if seen.count > 60 { seen.removeFirst(seen.count - 60) }
            current = banner
            onBanner?(banner)
        }
    }

    /// Replies through the current banner while it's still on screen.
    func reply(_ text: String) async -> Bool {
        guard let current, let element = banners().first(where: { $0.0.key == current.key })?.1 else { return false }
        let ok = await BannerReader.reply(element, text: text, refreshed: { [weak self] in
            self?.banners().first(where: { $0.0.key == current.key })?.1
        }, pause: { try? await Task.sleep(for: .milliseconds(350)) })
        if ok { self.current = nil }
        return ok
    }
}
