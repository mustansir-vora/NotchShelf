import AppKit
import SwiftUI

extension DebugSnapshots {
    /// The Messages tab with made-up chats (the real database is never opened), a banner,
    /// no access, and the Share links settings.
    static func phase3Snapshots(dir: URL) async {
        let settings = AppSettings.shared
        let saved = (settings.messagesContactNames, settings.bannerReplies)
        settings.messagesContactNames = false
        defer {
            settings.messagesContactNames = saved.0
            settings.bannerReplies = saved.1
        }
        let now = Date()
        func message(_ id: Int64, _ text: String, fromMe: Bool = false, chat: String, name: String = "", ident: String,
                     handle: String = "", ago: TimeInterval, read: Bool = true, service: String = "iMessage") -> ChatMessage {
            ChatMessage(id: id, text: text, date: now.addingTimeInterval(-ago), isFromMe: fromMe, handle: handle, chatID: chat,
                        chatName: name, chatIdentifier: ident, service: service, isRead: read)
        }
        let maya = "any;-;+15550101"
        let thread = [
            message(1, "Are we still on for 6?", chat: maya, ident: "Maya Chen", handle: "Maya Chen", ago: 900),
            message(2, "Yes! Table's booked", fromMe: true, chat: maya, ident: "Maya Chen", ago: 800),
            message(3, "Perfect. I'll bring the rope 🧗", chat: maya, ident: "Maya Chen", handle: "Maya Chen", ago: 120, read: false),
            message(4, "Running 5 minutes late, sorry!", chat: maya, ident: "Maya Chen", handle: "Maya Chen", ago: 30, read: false),
        ]
        let chats = [
            ChatSummary(latest: thread[3], isGroup: false),
            ChatSummary(latest: message(9, "Who's driving Saturday?", chat: "any;+;chat1", name: "Climbing crew", ident: "chat1",
                                        handle: "Sam", ago: 3_600), isGroup: true),
            ChatSummary(latest: message(10, "Your code is 482 913", chat: "any;-;12345", ident: "12345", ago: 7_200, service: "SMS"), isGroup: false),
            ChatSummary(latest: message(11, "Thanks for the photos!", fromMe: true, chat: "any;-;+15550199", ident: "Dad", ago: 90_000), isGroup: false),
        ]
        let tool = MessagesTool()
        func notch<V: View>(_ view: V) -> some View {
            view.padding(14).frame(width: 800, height: 203).background(Color.black).environment(\.colorScheme, .dark).notchAccent()
        }
        settings.bannerReplies = false
        tool.debugShow(chats: chats, thread: thread, banner: nil, unread: 2)
        render(notch(MessagesTabView(tool: tool)), size: NSSize(width: 800, height: 203), to: dir, name: "50-messages-tab")

        settings.bannerReplies = true
        tool.debugShow(chats: chats, thread: thread,
                       banner: NotificationBanner(app: "WhatsApp", title: "Priya", body: "Can you send me the slides before the call?", canReply: true))
        render(notch(MessagesTabView(tool: tool)), size: NSSize(width: 800, height: 203), to: dir, name: "51-messages-banner")

        settings.bannerReplies = false
        tool.debugShow(chats: [], thread: [], banner: nil, access: .noAccess)
        render(notch(MessagesTabView(tool: tool)), size: NSSize(width: 800, height: 203), to: dir, name: "52-messages-no-access")

        render(Form { ShareLinkSettings(settings: settings) }.formStyle(.grouped).frame(width: 640, height: 980),
               size: NSSize(width: 640, height: 980), to: dir, name: "53-share-settings")
    }
}
