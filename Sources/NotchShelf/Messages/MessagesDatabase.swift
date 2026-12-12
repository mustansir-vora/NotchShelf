import Contacts
import Foundation
import SQLite3

/// One message from the Messages app's database.
struct ChatMessage: Identifiable, Equatable, Sendable {
    let id: Int64
    let text: String
    let date: Date
    let isFromMe: Bool
    /// The other person's phone number or email (empty for your own messages in a group).
    let handle: String
    /// The chat's ID, which Messages' scripting takes to send a reply.
    let chatID: String
    /// A group's name, if it has one.
    let chatName: String
    /// The phone number or email of a one-to-one chat, or the group's ID.
    let chatIdentifier: String
    let service: String
    let isRead: Bool
}

/// A conversation, with its newest message.
struct ChatSummary: Identifiable, Equatable {
    var id: String { latest.chatID }
    let latest: ChatMessage
    let isGroup: Bool
}

/// Reads ~/Library/Messages/chat.db, read-only. Needs Full Disk Access. Nothing is written,
/// and nothing leaves the Mac.
final class MessagesDatabase {
    enum Failure: Error, Equatable { case missing, noAccess, failed(String) }

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    }

    private var db: OpaquePointer?

    init(url: URL = MessagesDatabase.defaultURL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.missing }
        // Without Full Disk Access, opening the file is refused outright.
        let probe = open(url.path, O_RDONLY)
        guard probe >= 0 else { throw Failure.noAccess }
        close(probe)
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(db)
            db = nil
            throw Failure.failed(message)
        }
        sqlite3_busy_timeout(db, 500)
    }

    deinit { sqlite3_close(db) }

    // MARK: Queries

    private static let columns = """
        SELECT m.ROWID, m.text, m.attributedBody, m.date, m.is_from_me, IFNULL(h.id, ''), IFNULL(c.guid, ''),
               IFNULL(c.display_name, ''), IFNULL(c.chat_identifier, ''), IFNULL(m.service, ''), m.is_read,
               m.cache_has_attachments
        FROM message m
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        LEFT JOIN chat_message_join j ON j.message_id = m.ROWID
        LEFT JOIN chat c ON c.ROWID = j.chat_id
        """
    /// Ordinary messages: not reactions, edits or group changes.
    private static let ordinary = "m.item_type = 0 AND IFNULL(m.associated_message_type, 0) = 0"

    /// The newest message's row, to tell later ones apart.
    func latestRowID() throws -> Int64 {
        try query("SELECT IFNULL(MAX(ROWID), 0) FROM message") { sqlite3_column_int64($0, 0) }.first ?? 0
    }

    /// Messages after `rowID`, oldest first.
    func messages(after rowID: Int64, limit: Int = 50) throws -> [ChatMessage] {
        try query("\(Self.columns) WHERE m.ROWID > ?1 AND \(Self.ordinary) ORDER BY m.ROWID DESC LIMIT ?2",
                  bind: [.int(rowID), .int(Int64(limit))], row: Self.message).reversed()
    }

    /// The newest messages of one chat, oldest first.
    func messages(inChat chatID: String, limit: Int = 8) throws -> [ChatMessage] {
        try query("\(Self.columns) WHERE c.guid = ?1 AND \(Self.ordinary) ORDER BY m.ROWID DESC LIMIT ?2",
                  bind: [.text(chatID), .int(Int64(limit))], row: Self.message).reversed()
    }

    /// The most recent conversations, newest first.
    func recentChats(limit: Int = 6) throws -> [ChatSummary] {
        let latest = try query("\(Self.columns) WHERE \(Self.ordinary) AND c.guid IS NOT NULL ORDER BY m.ROWID DESC LIMIT 400",
                               row: Self.message)
        var seen = Set<String>()
        var chats: [ChatSummary] = []
        for message in latest where !message.chatID.isEmpty && seen.insert(message.chatID).inserted {
            let group = message.chatIdentifier.hasPrefix("chat") || !message.chatName.isEmpty
            chats.append(ChatSummary(latest: message, isGroup: group))
            if chats.count == limit { break }
        }
        return chats
    }

    /// Unread messages from others that arrived after `rowID`.
    func unreadCount(after rowID: Int64) throws -> Int {
        try query("SELECT COUNT(*) FROM message m WHERE m.ROWID > ?1 AND m.is_from_me = 0 AND m.is_read = 0 AND \(Self.ordinary)",
                  bind: [.int(rowID)]) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }

    private enum Value { case int(Int64), text(String) }

    private func query<T>(_ sql: String, bind: [Value] = [], row: (OpaquePointer) -> T) throws -> [T] {
        guard let db else { throw Failure.failed("closed") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            let message = String(cString: sqlite3_errmsg(db))
            throw message.contains("authorization") || message.contains("unable to open") ? Failure.noAccess : Failure.failed(message)
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in bind.enumerated() {
            switch value {
            case .int(let number): sqlite3_bind_int64(statement, Int32(index + 1), number)
            case .text(let text): sqlite3_bind_text(statement, Int32(index + 1), text, -1, transient)
            }
        }
        var rows: [T] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW { rows.append(row(statement)); continue }
            if step == SQLITE_DONE { break }
            throw Failure.failed(String(cString: sqlite3_errmsg(db)))
        }
        return rows
    }

    private static func string(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    private static func message(_ statement: OpaquePointer) -> ChatMessage {
        var text = string(statement, 1)
        if text.isEmpty, let bytes = sqlite3_column_blob(statement, 2) {
            let blob = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2)))
            text = MessageText.fromAttributedBody(blob) ?? ""
        }
        text = MessageText.clean(text, hasAttachment: sqlite3_column_int(statement, 11) != 0)
        return ChatMessage(id: sqlite3_column_int64(statement, 0), text: text,
                           date: MessageText.date(sqlite3_column_int64(statement, 3)),
                           isFromMe: sqlite3_column_int(statement, 4) != 0, handle: string(statement, 5),
                           chatID: string(statement, 6), chatName: string(statement, 7), chatIdentifier: string(statement, 8),
                           service: string(statement, 9), isRead: sqlite3_column_int(statement, 10) != 0)
    }
}

enum MessageText {
    /// Messages' dates count from 1 January 2001, in nanoseconds (seconds before macOS 10.13).
    static func date(_ raw: Int64) -> Date {
        let seconds = abs(raw) > 100_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// Newer messages keep their text only in `attributedBody`, an NSAttributedString in the old
    /// "typedstream" archive format. The text follows the NSString class name: a '+' byte, its
    /// length (one byte, or 0x81 then two bytes, or 0x82 then four, little-endian), then UTF-8.
    /// Parsed by hand: unarchiving untrusted data with NSUnarchiver can throw an exception.
    static func fromAttributedBody(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard let start = bytes.firstRange(of: marker)?.upperBound else { return nil }
        var index = start
        // Skip the class version bytes up to the '+' that starts the string.
        let limit = min(bytes.count, start + 12)
        while index < limit && bytes[index] != 0x2B { index += 1 }
        guard index < limit else { return nil }
        index += 1
        guard index < bytes.count else { return nil }
        var length = 0
        switch bytes[index] {
        case 0x81:
            guard index + 2 < bytes.count else { return nil }
            length = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8
            index += 3
        case 0x82:
            guard index + 4 < bytes.count else { return nil }
            length = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]) << 16 | Int(bytes[index + 4]) << 24
            index += 5
        default:
            length = Int(bytes[index])
            index += 1
        }
        guard length > 0, index + length <= bytes.count else { return nil }
        return String(bytes: bytes[index..<index + length], encoding: .utf8)
    }

    /// Drops attachment placeholders; a message that was only an attachment says so.
    static func clean(_ text: String, hasAttachment: Bool) -> String {
        let stripped = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.isEmpty { return hasAttachment ? "Attachment" : "" }
        return stripped
    }
}

/// Names for phone numbers and email addresses, from Contacts (when allowed).
@MainActor
final class ContactNames {
    static let shared = ContactNames()
    private var cache: [String: String] = [:]
    private let store = CNContactStore()

    var isAllowed: Bool { PermissionKind.contacts.status == .granted }

    func name(for handle: String) -> String? {
        guard !handle.isEmpty, AppSettings.shared.messagesContactNames, isAllowed else { return nil }
        if let cached = cache[handle] { return cached.isEmpty ? nil : cached }
        let predicate = handle.contains("@")
            ? CNContact.predicateForContacts(matchingEmailAddress: handle)
            : CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: handle))
        let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactOrganizationNameKey as CNKeyDescriptor]
        let contact = (try? store.unifiedContacts(matching: predicate, keysToFetch: keys))?.first
        let name = contact.flatMap { CNContactFormatter.string(from: $0, style: .fullName) }
            ?? contact.map(\.organizationName).flatMap { $0.isEmpty ? nil : $0 }
        cache[handle] = name ?? ""
        return name
    }

    /// A chat's title: the group's name, the person's name, or their number.
    func title(for chat: ChatSummary) -> String {
        if !chat.latest.chatName.isEmpty { return chat.latest.chatName }
        let handle = chat.isGroup ? chat.latest.handle : chat.latest.chatIdentifier
        if chat.isGroup { return "Group" }
        return name(for: handle) ?? handle
    }

    func sender(of message: ChatMessage) -> String {
        if message.isFromMe { return "You" }
        return name(for: message.handle) ?? message.handle
    }
}
