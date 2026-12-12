import AppKit
import SwiftUI

/// New iMessages and texts in the notch, with replies sent through Messages; WhatsApp and
/// Telegram drafts; and, as an experiment, replies to any app's notification banner.
@MainActor
final class MessagesTool: NotchTool {
    enum Access: Equatable { case unknown, ok, noAccess, missing, failed(String) }

    @Published private(set) var access: Access = .unknown
    @Published private(set) var chats: [ChatSummary] = []
    @Published private(set) var thread: [ChatMessage] = []
    @Published var selectedChatID: String? { didSet { if selectedChatID != oldValue { loadThread() } } }
    /// Unread messages that arrived since the tool started.
    @Published private(set) var unread = 0
    @Published private(set) var banner: NotificationBanner?
    @Published private(set) var sending = false
    @Published var status: String?

    /// Self-tests and snapshots point this at a made-up database.
    var databaseURL = MessagesDatabase.defaultURL
    private var database: MessagesDatabase?
    private var startRow: Int64 = 0
    private var lastRow: Int64 = 0
    private var timer: Timer?
    private var lastConnectAttempt = Date.distantPast
    let banners = BannerWatcher()
    private let settings = AppSettings.shared

    init() {
        super.init(id: "messages", title: "Messages", symbol: "message.fill",
                   summary: "Shows new iMessages and texts in the notch, and sends your replies through Messages. Drafts WhatsApp and Telegram messages for you to send.")
        banners.onBanner = { [weak self] banner in self?.bannerArrived(banner) }
    }

    override var permissions: [PermissionKind] {
        var list: [PermissionKind] = [.fullDiskAccess]
        if settings.messagesContactNames { list.append(.contacts) }
        if settings.bannerReplies { list.append(.accessibility) }
        return list
    }

    override func start() {
        super.start()
        connect()
        if settings.messagesContactNames && PermissionKind.contacts.status == .notAsked { PermissionKind.contacts.request() }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        if settings.bannerReplies { banners.start() }
    }

    override func stop() {
        timer?.invalidate()
        timer = nil
        database = nil
        banners.stop()
        banner = nil
        unread = 0
        super.stop()
    }

    override func settingsChanged() {
        if settings.bannerReplies && !banners.isWatching { banners.start() }
        if !settings.bannerReplies && banners.isWatching { banners.stop(); banner = nil }
        updateActivity()
    }

    override func visibilityChanged() {
        if isVisible { refresh() }
    }

    // MARK: Reading

    /// Opens the database. Without Full Disk Access it tries again now and then, so granting
    /// it takes effect without a restart.
    func connect() {
        lastConnectAttempt = Date()
        do {
            let opened = try MessagesDatabase(url: databaseURL)
            database = opened
            startRow = try opened.latestRowID()
            lastRow = startRow
            access = .ok
            refresh()
        } catch MessagesDatabase.Failure.noAccess {
            access = .noAccess
        } catch MessagesDatabase.Failure.missing {
            access = .missing
        } catch {
            access = .failed("\(error)")
        }
    }

    func poll() {
        guard isRunning else { return }
        guard let database else {
            if Date().timeIntervalSince(lastConnectAttempt) > 10 { connect() }
            return
        }
        do {
            let latest = try database.latestRowID()
            if latest > lastRow {
                let arrived = try database.messages(after: lastRow, limit: 20)
                lastRow = latest
                if let newest = arrived.last(where: { !$0.isFromMe }) { announce(newest) }
                refresh()
            }
            let count = try database.unreadCount(after: startRow)
            if count != unread { unread = count; updateActivity() }
        } catch {
            self.database = nil
            access = .failed("\(error)")
        }
    }

    func refresh() {
        guard let database else { return }
        chats = (try? database.recentChats(limit: 5)) ?? []
        if selectedChatID == nil || !chats.contains(where: { $0.id == selectedChatID }) { selectedChatID = chats.first?.id }
        loadThread()
    }

    private func loadThread() {
        guard let database, let chat = selectedChatID else { thread = []; return }
        thread = (try? database.messages(inChat: chat, limit: 6)) ?? []
    }

    private func announce(_ message: ChatMessage) {
        selectedChatID = message.chatID
        guard settings.messagesShowInNotch else { return }
        let sender = ContactNames.shared.sender(of: message)
        let text = settings.messagesShowText ? "\(sender): \(message.text)" : "Message from \(sender)"
        HUDCenter.shared.message(text, symbol: "message.fill", duration: 4)
    }

    func updateActivity() {
        if let banner, settings.bannerReplies {
            liveActivity = LiveActivity(toolID: id, priority: ActivityPriority.message, leading: .symbol("bell.badge.fill", .orange),
                                        trailing: .symbol(banner.canReply ? "arrowshape.turn.up.left.fill" : "bell.fill", .orange.opacity(0.8)))
        } else if unread > 0 && settings.messagesShowInNotch {
            liveActivity = LiveActivity(toolID: id, priority: ActivityPriority.message, leading: .symbol("message.fill", .green),
                                        trailing: .text(unread > 9 ? "9+" : "\(unread)", .green))
        } else {
            liveActivity = nil
        }
    }

    // MARK: Replying

    var selectedChat: ChatSummary? { chats.first { $0.id == selectedChatID } }

    func send(_ text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let chat = selectedChatID else { return false }
        sending = true
        defer { sending = false }
        do {
            try await MessageSender.send(trimmed, to: chat)
            status = nil
            try? await Task.sleep(for: .milliseconds(800))
            poll()
            refresh()
            return true
        } catch {
            status = error.localizedDescription
            return false
        }
    }

    func draft(_ app: MessageDrafts.App, to recipient: String, text: String) {
        if MessageDrafts.open(app, to: recipient, text: text) {
            AppModel.shared.notch.collapse()
            status = nil
        } else {
            status = "\(app.rawValue) couldn't be opened"
        }
    }

    // MARK: Banners

    private func bannerArrived(_ banner: NotificationBanner) {
        // Messages' own banners are covered by the database.
        guard banner.app != "Messages" else { return }
        self.banner = banner
        updateActivity()
        let shown = banner
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, self.banner == shown else { return }
            self.dismissBanner()
        }
    }

    func dismissBanner() {
        banner = nil
        banners.dismiss()
        updateActivity()
    }

    /// Replies through the banner. If that doesn't work, the reply is copied and the app opened.
    func replyToBanner(_ text: String) async {
        guard let banner, !text.isEmpty else { return }
        if await banners.reply(text) {
            HUDCenter.shared.message("Replied to \(banner.title)", symbol: "arrowshape.turn.up.left.fill")
            dismissBanner()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == banner.app }) {
            app.activate()
        }
        HUDCenter.shared.message("Couldn't reply from the banner. Your reply is copied: paste it in \(banner.app)", symbol: "doc.on.clipboard", duration: 4)
        dismissBanner()
    }

    /// For snapshots: made-up chats and a banner.
    func debugShow(chats: [ChatSummary], thread: [ChatMessage], banner: NotificationBanner?, access: Access = .ok, unread: Int = 0) {
        self.access = access
        self.unread = unread
        self.chats = chats
        self.thread = thread
        selectedChatID = chats.first?.id
        self.thread = thread
        self.banner = banner
    }

    override func makeSettings() -> AnyView? { AnyView(MessagesSettings(settings: settings)) }
}

// MARK: - The Messages tab

struct MessagesTabView: View {
    @ObservedObject var tool: MessagesTool
    @ObservedObject private var settings = AppSettings.shared
    @LocalState private var reply = ""
    @LocalState private var bannerReply = ""
    @LocalState private var draftApp = MessageDrafts.App.whatsApp
    @LocalState private var draftTo = ""
    @LocalState private var draftText = ""

    var body: some View {
        HStack(spacing: 12) {
            WidgetCard { chatList }.frame(width: 230)
            WidgetCard {
                if tool.banner != nil && settings.bannerReplies { bannerCard } else { threadCard }
            }
            WidgetCard { draftCard }.frame(width: 210)
        }
        .onAppear { tool.isVisible = true }
        .onDisappear { tool.isVisible = false }
    }

    // MARK: Chats

    @ViewBuilder private var chatList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ToolTileHeader(symbol: "message.fill", title: "Messages") {
                if tool.unread > 0 {
                    Text("\(tool.unread) new").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.green)
                }
            }
            switch tool.access {
            case .ok:
                if tool.chats.isEmpty {
                    note("No conversations yet.")
                } else {
                    Spacer().frame(height: 2)
                    ForEach(tool.chats.prefix(4)) { chat in chatRow(chat) }
                }
            case .noAccess:
                note("NotchShelf needs Full Disk Access to read your messages. They stay on this Mac.")
                Button("Allow Full Disk Access") { PermissionKind.fullDiskAccess.openSettings() }
                    .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.accentColor)
            case .missing:
                note("Messages isn't set up on this Mac.")
            case .failed(let reason):
                note("Messages couldn't be read: \(reason)")
            case .unknown:
                note(tool.isRunning ? "Opening…" : "Switch on Messages in Settings › Tools.")
            }
            Spacer(minLength: 0)
        }
    }

    private func chatRow(_ chat: ChatSummary) -> some View {
        let title = ContactNames.shared.title(for: chat)
        let selected = chat.id == tool.selectedChatID
        let unread = !chat.latest.isFromMe && !chat.latest.isRead
        return Button { tool.selectedChatID = chat.id } label: {
            HStack(spacing: 7) {
                Avatar(text: title, group: chat.isGroup)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(title).font(.system(size: 10.5, weight: unread ? .bold : .semibold)).lineLimit(1)
                        Spacer(minLength: 2)
                        Text(Self.time(chat.latest.date)).font(.system(size: 8.5, weight: .medium)).opacity(0.5)
                    }
                    Text((chat.latest.isFromMe ? "You: " : "") + chat.latest.text)
                        .font(.system(size: 9.5, weight: .medium)).opacity(unread ? 0.85 : 0.5).lineLimit(1)
                }
                if unread { Circle().fill(Color.green).frame(width: 6, height: 6) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(selected ? Color.white.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Thread and reply

    @ViewBuilder private var threadCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let chat = tool.selectedChat {
                ToolTileHeader(symbol: chat.isGroup ? "person.2.fill" : "person.fill", title: ContactNames.shared.title(for: chat)) {
                    Text(chat.latest.service == "SMS" ? "Text message" : "iMessage")
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.4))
                }
                VStack(spacing: 3) {
                    ForEach(tool.thread.suffix(4)) { message in bubble(message, group: chat.isGroup) }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                replyField(text: $reply, placeholder: chat.latest.service == "SMS" ? "Text message" : "iMessage", busy: tool.sending) {
                    let text = reply
                    Task { if await tool.send(text) { reply = "" } }
                }
            } else {
                ToolTileHeader(symbol: "bubble.left.and.bubble.right.fill", title: "Reply from the notch")
                note("New messages appear here and beside the notch. Pick a conversation to reply; Messages sends it.")
                Spacer(minLength: 0)
            }
            if let status = tool.status { Text(status).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.orange).lineLimit(2) }
        }
    }

    private func bubble(_ message: ChatMessage, group: Bool) -> some View {
        HStack(spacing: 0) {
            if message.isFromMe { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 1) {
                if group && !message.isFromMe {
                    Text(ContactNames.shared.sender(of: message)).font(.system(size: 8, weight: .semibold)).opacity(0.6)
                }
                Text(message.text).font(.system(size: 10.5, weight: .medium)).lineLimit(2)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .foregroundStyle(.white)
            .background(message.isFromMe ? (message.service == "SMS" ? Color.green : Color.blue).opacity(0.85) : Color.white.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if !message.isFromMe { Spacer(minLength: 40) }
        }
    }

    // MARK: Banner

    @ViewBuilder private var bannerCard: some View {
        if let banner = tool.banner {
            VStack(alignment: .leading, spacing: 6) {
                ToolTileHeader(symbol: "bell.badge.fill", title: banner.app) {
                    Button { tool.dismissBanner() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5))
                }
                Text(banner.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(banner.body).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                Spacer(minLength: 0)
                replyField(text: $bannerReply, placeholder: banner.canReply ? "Reply" : "Reply (copied, then opens \(banner.app))", busy: false) {
                    let text = bannerReply
                    Task { await tool.replyToBanner(text); bannerReply = "" }
                }
                Text("Experimental: replies through the notification banner.")
                    .font(.system(size: 8.5, weight: .medium)).foregroundStyle(.white.opacity(0.35))
            }
        }
    }

    // MARK: Drafts

    @ViewBuilder private var draftCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            ToolTileHeader(symbol: "square.and.pencil", title: "Draft")
            HStack(spacing: 4) {
                ForEach(MessageDrafts.App.allCases) { app in
                    Button { draftApp = app } label: {
                        Text(app.rawValue).font(.system(size: 10, weight: .semibold))
                            .frame(maxWidth: .infinity).frame(height: 20)
                            .background(draftApp == app ? Color.accentColor.opacity(0.5) : Color.white.opacity(0.08), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            NotchTextField(text: $draftTo, placeholder: draftApp == .telegram ? "Phone or @username" : "Phone number")
            NotchTextField(text: $draftText, placeholder: "Message")
            Spacer(minLength: 0)
            Button {
                tool.draft(draftApp, to: draftTo, text: draftText)
                draftText = ""
            } label: {
                Text("Open in \(draftApp.rawValue)").font(.system(size: 10.5, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 24)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(draftText.trimmingCharacters(in: .whitespaces).isEmpty)
            Text("You press Send in the app.").font(.system(size: 8.5, weight: .medium)).foregroundStyle(.white.opacity(0.4))
        }
    }

    // MARK: Pieces

    private func replyField(text: Binding<String>, placeholder: String, busy: Bool, send: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            NotchTextField(text: text, placeholder: placeholder, onSubmit: send)
            Button(action: send) {
                Image(systemName: busy ? "hourglass" : "arrow.up.circle.fill").font(.system(size: 18))
                    .foregroundStyle(text.wrappedValue.isEmpty ? Color.white.opacity(0.3) : Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty || busy)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.55))
            .fixedSize(horizontal: false, vertical: true)
    }

    static func time(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// A text field sized for the notch.
struct NotchTextField: View {
    @Binding var text: String
    let placeholder: String
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(.white.opacity(0.35)))
            .textFieldStyle(.plain)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).frame(height: 22)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onSubmit(onSubmit)
    }
}

private struct Avatar: View {
    let text: String
    let group: Bool

    var body: some View {
        let letters = text.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined()
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.38)], startPoint: .top, endPoint: .bottom))
            if group || letters.isEmpty || letters.first?.isNumber == true || letters.first == "+" {
                Image(systemName: group ? "person.2.fill" : "person.fill").font(.system(size: 9)).foregroundStyle(.white)
            } else {
                Text(letters.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: 22, height: 22)
    }
}

// MARK: - Settings

private struct MessagesSettings: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Toggle("Show new messages in the notch", isOn: $settings.messagesShowInNotch)
        Toggle("Show what they say, not only who sent them", isOn: $settings.messagesShowText)
            .disabled(!settings.messagesShowInNotch)
        Toggle("Show names from Contacts", isOn: $settings.messagesContactNames)
        Text("Messages are read from this Mac's Messages database and never leave it. Replies are sent by the Messages app, which macOS asks you to allow once. WhatsApp and Telegram can't be sent to by other apps, so NotchShelf opens the chat with your text typed in.")
            .font(.caption).foregroundStyle(.secondary)
        Toggle("Reply to any app's notification banner (experimental)", isOn: $settings.bannerReplies)
        Text("Reads banners through Accessibility and types into their reply field. It depends on how macOS draws banners, which Apple changes between versions. When it can't reply, it copies your reply and opens the app.")
            .font(.caption).foregroundStyle(.secondary)
    }
}
