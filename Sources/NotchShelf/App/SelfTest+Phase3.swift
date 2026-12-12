import AppKit
import CryptoKit
import SQLite3
import WebKit

/// Phase 3: share links and messages. Nothing is uploaded and no message is sent: the network
/// is a fake that records requests, Messages' database is a made-up copy, and banners are a
/// made-up accessibility tree.
extension SelfTest {
    static func phase3Tests() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfPhase3-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        await shareCryptoTests(dir)
        await litterboxTests(dir)
        await r2Tests(dir)
        await decryptPageTests(dir)
        await messagesDatabaseTests(dir)
        messageSendingTests()
        await bannerTests()
        phase3WiringTests()
    }

    // MARK: Encryption

    private static func encryptToFile(_ file: URL, key: SymmetricKey, dir: URL, name: String? = nil) throws -> Data {
        let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let out = dir.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        try ShareCrypto.encrypt(file, as: .init(name: name ?? file.lastPathComponent, type: "application/octet-stream", size: size), key: key, into: handle)
        try handle.close()
        return try Data(contentsOf: out)
    }

    private static func shareCryptoTests(_ dir: URL) async {
        let key = ShareCrypto.newKey()
        var allRoundTrip = true
        var details: [String] = []
        for (name, data) in [("empty.txt", Data()), ("note.txt", Data("Hello from the notch ✓".utf8)),
                             ("big.bin", Data((0..<(ShareCrypto.chunkSize * 5 / 2)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }))] {
            let url = dir.appendingPathComponent(name)
            try? data.write(to: url)
            guard let sealed = try? encryptToFile(url, key: key, dir: dir),
                  let (header, plain) = try? ShareCrypto.decrypt(sealed, key: key) else { allRoundTrip = false; details.append("\(name) failed"); continue }
            let headerSize = (try? JSONEncoder().encode(header).count) ?? 0
            let sizeOK = Int64(sealed.count) == ShareCrypto.encryptedSize(fileSize: Int64(data.count), headerSize: headerSize)
            if plain != data || header.name != name || !sizeOK { allRoundTrip = false }
            details.append("\(name) \(sealed.count) B")
        }
        report("share files encrypt and decrypt: empty, small and 2.5 MB", allRoundTrip, details.joined(separator: ", "))

        let big = dir.appendingPathComponent("big.bin")
        guard let sealed = try? encryptToFile(big, key: key, dir: dir) else { return }
        func rejects(_ data: Data, key: SymmetricKey = key) -> Bool {
            do { _ = try ShareCrypto.decrypt(data, key: key); return false } catch { return true }
        }
        var flipped = sealed
        flipped[flipped.count - 40] ^= 0x01
        // Find where each record starts.
        var offsets: [Int] = []
        var at = 4
        while at < sealed.count {
            offsets.append(at)
            let length = Int(sealed[at..<at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            at += 4 + length
        }
        let truncated = sealed.prefix(offsets.last ?? sealed.count)
        // offsets: the header record, then three data records. Swap the first two data records.
        guard offsets.count == 4 else { report("a 2.5 MB file takes a header and three records", false, "\(offsets.count)"); return }
        var swapped = Data(sealed.prefix(offsets[1]))
        swapped.append(sealed[offsets[2]..<offsets[3]])
        swapped.append(sealed[offsets[1]..<offsets[2]])
        swapped.append(sealed[offsets[3]...])
        report("a changed, cut-short or reordered file, or the wrong key, is refused",
               rejects(flipped) && rejects(Data(truncated)) && rejects(swapped) && rejects(sealed, key: ShareCrypto.newKey()),
               "\(offsets.count) records")
        let encoded = ShareCrypto.encode(key)
        report("keys in links are 43 characters of base64url", encoded.count == 43 && !encoded.contains("+") && !encoded.contains("/")
               && ShareCrypto.decodeKey(encoded).map { ShareCrypto.encode($0) } == encoded, encoded)
    }

    // MARK: Litterbox

    /// Records requests instead of sending them.
    final class FakeTransport: ShareTransport, @unchecked Sendable {
        struct Sent { let request: URLRequest; let body: Data }
        private let lock = NSLock()
        private var log: [Sent] = []
        var respond: (URLRequest, Data) -> (Int, String)

        init(_ respond: @escaping (URLRequest, Data) -> (Int, String)) { self.respond = respond }

        var sent: [Sent] { lock.withLock { log } }

        func send(_ request: URLRequest, bodyFile: URL?, progress: @escaping @Sendable (Double) -> Void) async throws -> (Data, HTTPURLResponse) {
            let body = bodyFile.flatMap { try? Data(contentsOf: $0) } ?? request.httpBody ?? Data()
            progress(0.5)
            progress(1)
            lock.withLock { log.append(Sent(request: request, body: body)) }
            let (status, text) = respond(request, body)
            return (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
    }

    /// The bytes of one multipart field.
    private static func part(_ name: String, in body: Data, boundary: String) -> Data? {
        guard let start = body.range(of: Data("name=\"\(name)\"".utf8)),
              let headerEnd = body.range(of: Data("\r\n\r\n".utf8), in: start.upperBound..<body.endIndex),
              let end = body.range(of: Data("\r\n--\(boundary)".utf8), in: headerEnd.upperBound..<body.endIndex) else { return nil }
        return body[headerEnd.upperBound..<end.lowerBound]
    }

    private static func litterboxTests(_ dir: URL) async {
        let file = dir.appendingPathComponent("Holiday plan.txt")
        let secret = "PLAINTEXT-MARKER the plan is Lisbon"
        try? Data(secret.utf8).write(to: file)
        let fake = FakeTransport { _, _ in (200, "https://litter.catbox.moe/k3j5x9q2w8e4r7t1.bin\n") }
        let links = ShareLinks(storeURL: nil, transport: fake)
        do {
            let link = try await links.makeLink(for: file, host: .litterbox, hours: 72)
            ToolCenter.shared.setJobProgress(nil)
            let sent = fake.sent.first
            let request = sent?.request
            let boundary = request?.value(forHTTPHeaderField: "Content-Type")?.components(separatedBy: "boundary=").last ?? ""
            let body = sent?.body ?? Data()
            let field: (String) -> String = { part($0, in: body, boundary: boundary).map { String(decoding: $0, as: UTF8.self) } ?? "" }
            report("Litterbox gets a multipart upload with a 72-hour expiry",
                   request?.url == Litterbox.endpoint && request?.httpMethod == "POST" && field("reqtype") == "fileupload"
                       && field("time") == "72h" && field("fileNameLength") == "16",
                   "time \(field("time")), \(body.count) bytes")
            report("the upload never contains the file's text or name",
                   body.range(of: Data(secret.utf8)) == nil && body.range(of: Data("Holiday plan".utf8)) == nil)
            let fragment = link.link.components(separatedBy: "#").last ?? ""
            let pieces = fragment.split(separator: "/").map(String.init)
            let keyOK = pieces.count == 3 ? ShareCrypto.decodeKey(pieces[2]) : nil
            let uploaded = part("fileToUpload", in: body, boundary: boundary) ?? Data()
            let opened = keyOK.flatMap { try? ShareCrypto.decrypt(uploaded, key: $0) }
            report("the link points at the decrypt page with the file and its key",
                   link.link.hasPrefix(links.pageURL) && pieces.first == "l" && pieces.dropFirst().first == "k3j5x9q2w8e4r7t1.bin"
                       && opened?.0.name == "Holiday plan.txt" && opened.map { String(decoding: $0.1, as: UTF8.self) } == secret,
                   String(link.link.prefix(70)) + "…")
            report("the link is listed with when it expires",
                   links.links.first == link && abs(link.expires.timeIntervalSinceNow - 72 * 3600) < 60 && link.size == Int64(secret.utf8.count))
        } catch {
            report("make a Litterbox link", false, error.localizedDescription)
        }

        // Answers that aren't links become clear errors, and nothing is listed.
        let cases: [(Int, String, String)] = [(200, "Something went wrong", "isn't a link"), (412, "", "1 GB"), (500, "busy", "500")]
        var messages: [String] = []
        var allClear = true
        for (status, text, expected) in cases {
            let failing = ShareLinks(storeURL: nil, transport: FakeTransport { _, _ in (status, text) })
            do {
                _ = try await failing.makeLink(for: file, host: .litterbox, hours: 24)
                allClear = false
            } catch {
                messages.append(error.localizedDescription)
                if !error.localizedDescription.contains(expected) || !failing.links.isEmpty { allClear = false }
            }
        }
        ToolCenter.shared.setJobProgress(nil)
        report("Litterbox errors are explained and nothing is listed", allClear, messages.joined(separator: " | "))
    }

    // MARK: R2

    private static func r2Tests(_ dir: URL) async {
        // AWS's published examples for Signature Version 4.
        let aws = S3Signer(accessKey: "AKIAIOSFODNN7EXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1")
        let day = Date(timeIntervalSince1970: 1_369_353_600) // 24 May 2013, 00:00 UTC
        let presigned = aws.presignedURL(URL(string: "https://examplebucket.s3.amazonaws.com/test.txt")!, expires: 86_400, date: day)
        report("signed links match AWS's example",
               presigned.absoluteString.hasSuffix("X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"),
               presigned.query?.components(separatedBy: "X-Amz-Signature=").last ?? "")
        var get = URLRequest(url: URL(string: "https://examplebucket.s3.amazonaws.com/test.txt")!)
        get.setValue("bytes=0-9", forHTTPHeaderField: "Range")
        aws.sign(&get, payloadHash: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", date: day)
        let authorization = get.value(forHTTPHeaderField: "Authorization") ?? ""
        report("signed requests match AWS's example",
               authorization.hasSuffix("Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
                   && authorization.contains("SignedHeaders=host;range;x-amz-content-sha256;x-amz-date"),
               authorization.components(separatedBy: "Signature=").last ?? "")

        let file = dir.appendingPathComponent("Q4 report.pdf")
        let contents = Data("%PDF-1.4 made-up report".utf8)
        try? contents.write(to: file)
        let fake = FakeTransport { _, _ in (200, "") }
        let links = ShareLinks(storeURL: nil, transport: fake)
        links.r2Override = R2Bucket(accountID: "0123abcd", bucket: "shelf", accessKey: "TESTKEY", secretKey: "TESTSECRET")
        do {
            let link = try await links.makeLink(for: file, host: .r2, hours: 72)
            ToolCenter.shared.setJobProgress(nil)
            let put = fake.sent.first?.request
            let path = put?.url?.absoluteString ?? ""
            report("R2 gets the file as it is, signed, in notchshelf/",
                   put?.httpMethod == "PUT" && path.hasPrefix("https://0123abcd.r2.cloudflarestorage.com/shelf/notchshelf/")
                       && path.hasSuffix("/Q4%20report.pdf") && fake.sent.first?.body == contents
                       && (put?.value(forHTTPHeaderField: "Authorization") ?? "").hasPrefix("AWS4-HMAC-SHA256 Credential=TESTKEY/")
                       && put?.value(forHTTPHeaderField: "Content-Type") == "application/pdf",
                   path)
            report("the R2 link is signed and expires in 3 days",
                   link.link.contains("X-Amz-Expires=259200") && link.link.contains("X-Amz-Signature=") && link.objectKey?.hasPrefix("notchshelf/") == true,
                   String(link.link.prefix(90)) + "…")
            let long = try await links.makeLink(for: file, host: .r2, hours: 240)
            ToolCenter.shared.setJobProgress(nil)
            report("R2 links last 7 days at most", long.link.contains("X-Amz-Expires=604800"))
            try await links.remove(link)
            let delete = fake.sent.last?.request
            report("removing an R2 link deletes the file from the bucket",
                   delete?.httpMethod == "DELETE" && delete?.url == put?.url && !links.links.contains(link))
        } catch {
            report("upload to R2", false, error.localizedDescription)
        }

        // The 3-day rule: added only when the bucket has no rules of its own.
        let bucket = R2Bucket(accountID: "0123abcd", bucket: "shelf", accessKey: "TESTKEY", secretKey: "TESTSECRET")
        let empty = FakeTransport { request, _ in
            request.httpMethod == "GET" ? (404, "<Error><Code>NoSuchLifecycleConfiguration</Code></Error>") : (200, "")
        }
        let added = try? await bucket.addExpiryRule(days: 3, transport: empty)
        let rule = empty.sent.last
        report("an empty bucket gets the rule that deletes uploads after 3 days",
               added == .added && rule?.request.httpMethod == "PUT" && rule?.request.value(forHTTPHeaderField: "Content-MD5") != nil
                   && String(decoding: rule?.body ?? Data(), as: UTF8.self).contains("<Prefix>notchshelf/</Prefix></Filter><Expiration><Days>3</Days>"))
        let busy = FakeTransport { _, _ in (200, "<LifecycleConfiguration><Rule><ID>logs</ID></Rule></LifecycleConfiguration>") }
        let other = try? await bucket.addExpiryRule(days: 3, transport: busy)
        report("a bucket with its own rules is left alone", other == .otherRules && busy.sent.count == 1)
        let denied = FakeTransport { _, _ in (403, "<Error><Code>AccessDenied</Code></Error>") }
        var deniedMessage = ""
        do { _ = try await bucket.addExpiryRule(days: 3, transport: denied) } catch { deniedMessage = error.localizedDescription }
        report("wrong R2 keys are explained", deniedMessage.contains("keys"), deniedMessage)
    }

    // MARK: The decrypt page

    private static var sharePage: URL? {
        // This source file is NotchShelf/Sources/NotchShelf/App/…; the page is NotchShelf/docs/share.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let page = root.appendingPathComponent("docs/share/index.html")
        return FileManager.default.fileExists(atPath: page.path) ? page : nil
    }

    private static func decryptPageTests(_ dir: URL) async {
        guard let page = sharePage, let html = try? String(contentsOf: page, encoding: .utf8) else {
            skip("the decrypt page opens files from NotchShelf", "docs/share/index.html isn't next to this build's source")
            return
        }
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 600))
        web.loadHTMLString(html, baseURL: URL(string: "https://notchshelf.test/share/"))
        for _ in 0..<50 where web.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
        let ready = (try? await web.evaluateJavaScript("typeof NSL === 'object' && !!(window.crypto && crypto.subtle)")) as? Bool ?? false
        guard ready else {
            report("the decrypt page loads in a browser", false, "NSL or WebCrypto missing")
            return
        }
        let key = ShareCrypto.newKey()
        let text = String(repeating: "Notch ✓ ", count: 300_000) // about 2.7 MB, three records
        let file = dir.appendingPathComponent("page-test.txt")
        try? Data(text.utf8).write(to: file)
        guard let sealed = try? encryptToFile(file, key: key, dir: dir, name: "../../etc/evil:name.txt") else { return }
        let script = """
        const bytes = Uint8Array.from(atob(b64), c => c.charCodeAt(0));
        try {
          const f = await NSL.decrypt(bytes, key);
          const all = new Uint8Array(f.size); let at = 0;
          for (const p of f.parts) { all.set(p, at); at += p.length; }
          return { ok: true, name: f.name, text: new TextDecoder().decode(all) };
        } catch (e) { return { ok: false, error: e.message }; }
        """
        func run(_ data: Data, key keyText: String) async -> [String: Any] {
            (try? await web.callAsyncJavaScript(script, arguments: ["b64": data.base64EncodedString(), "key": keyText], contentWorld: .page)) as? [String: Any] ?? [:]
        }
        let good = await run(sealed, key: ShareCrypto.encode(key))
        report("the decrypt page opens a file encrypted on the Mac",
               good["ok"] as? Bool == true && good["text"] as? String == text,
               "\(good["name"] ?? good["error"] ?? "nothing")")
        report("file names from a link can't hold a path", (good["name"] as? String).map { !$0.contains("/") && !$0.contains(":") } ?? false,
               "\(good["name"] ?? "")")
        var tampered = sealed
        tampered[200] ^= 0x10
        let bad = await run(tampered, key: ShareCrypto.encode(key))
        let wrong = await run(sealed, key: ShareCrypto.encode(ShareCrypto.newKey()))
        let cut = await run(sealed.prefix(sealed.count - 100), key: ShareCrypto.encode(key))
        report("the decrypt page refuses changed files, wrong keys and cut-short files",
               bad["ok"] as? Bool == false && wrong["ok"] as? Bool == false && cut["ok"] as? Bool == false,
               "\(bad["error"] ?? "")")
        let parsed = (try? await web.evaluateJavaScript("""
            JSON.stringify([NSL.parseLink('#l/k3j5x9q2w8e4r7t1.bin/\(ShareCrypto.encode(key))'), NSL.parseLink('#l/../x/abc'), NSL.parseLink('')])
            """)) as? String ?? ""
        report("the decrypt page reads only well-formed links",
               parsed.hasPrefix("[{\"url\":\"https://litter.catbox.moe/k3j5x9q2w8e4r7t1.bin\"") && parsed.hasSuffix(",null,null]"),
               String(parsed.prefix(80)))
        let message = (try? await web.evaluateJavaScript("document.getElementById('title').textContent")) as? String ?? ""
        report("opening the page without a link says so", message == "This link is incomplete", message)
    }

    // MARK: Messages

    private static func makeMessagesDatabase(at url: URL) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { return false }
        defer { sqlite3_close(db) }
        let schema = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT, service TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, display_name TEXT, chat_identifier TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, date INTEGER,
            is_from_me INTEGER, handle_id INTEGER, service TEXT, is_read INTEGER, cache_has_attachments INTEGER,
            item_type INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO handle VALUES (1, '+15551234567', 'iMessage'), (2, 'friend@example.com', 'iMessage');
        INSERT INTO chat VALUES (1, 'any;-;+15551234567', '', '+15551234567'), (2, 'any;+;chat123456', 'Climbing crew', 'chat123456');
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { return false }
        return true
    }

    /// Adds a message; `body` goes in attributedBody and leaves `text` empty.
    @discardableResult
    static func addMessage(_ url: URL, id: Int64, chat: Int64, handle: Int64, text: String?, body: Data? = nil, fromMe: Bool = false,
                           read: Bool = false, attachment: Bool = false, reaction: Bool = false, date: Date = Date()) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { return false }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = "INSERT INTO message (ROWID, guid, text, attributedBody, date, is_from_me, handle_id, service, is_read, cache_has_attachments, associated_message_type) VALUES (?, ?, ?, ?, ?, ?, ?, 'iMessage', ?, ?, ?)"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_int64(statement, 1, id)
        sqlite3_bind_text(statement, 2, "guid-\(id)", -1, transient)
        if let text { sqlite3_bind_text(statement, 3, text, -1, transient) } else { sqlite3_bind_null(statement, 3) }
        if let body { _ = body.withUnsafeBytes { sqlite3_bind_blob(statement, 4, $0.baseAddress, Int32(body.count), transient) } } else { sqlite3_bind_null(statement, 4) }
        sqlite3_bind_int64(statement, 5, Int64(date.timeIntervalSinceReferenceDate * 1_000_000_000))
        sqlite3_bind_int(statement, 6, fromMe ? 1 : 0)
        sqlite3_bind_int64(statement, 7, fromMe && chat == 2 ? 0 : handle)
        sqlite3_bind_int(statement, 8, read || fromMe ? 1 : 0)
        sqlite3_bind_int(statement, 9, attachment ? 1 : 0)
        sqlite3_bind_int(statement, 10, reaction ? 2000 : 0)
        guard sqlite3_step(statement) == SQLITE_DONE else { return false }
        return sqlite3_exec(db, "INSERT INTO chat_message_join VALUES (\(chat), \(id))", nil, nil, nil) == SQLITE_OK
    }

    /// An attributedBody as Messages writes it: a typedstream holding an NSAttributedString.
    static func typedStream(_ text: String) -> Data {
        // NSArchiver writes the same format Messages uses; it's deprecated but still works.
        if let data = (NSArchiver.archivedData(withRootObject: NSAttributedString(string: text)) as Data?), !data.isEmpty { return data }
        var bytes = [UInt8]([0x04, 0x0B]) + Array("streamtyped".utf8) + [0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84]
        bytes += [0x12] + Array("NSAttributedString".utf8) + [0x00, 0x84, 0x84, 0x08] + Array("NSObject".utf8) + [0x00, 0x85, 0x92, 0x84, 0x84, 0x84]
        bytes += [0x08] + Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B]
        let utf8 = Array(text.utf8)
        if utf8.count < 0x80 { bytes.append(UInt8(utf8.count)) } else { bytes += [0x81, UInt8(utf8.count & 0xFF), UInt8(utf8.count >> 8)] }
        return Data(bytes + utf8 + [0x86])
    }

    private static func messagesDatabaseTests(_ dir: URL) async {
        let url = dir.appendingPathComponent("chat.db")
        guard makeMessagesDatabase(at: url) else { report("make a test Messages database", false); return }
        let now = Date()
        let longText = String(repeating: "A long message to check two-byte lengths. ", count: 8)
        addMessage(url, id: 1, chat: 1, handle: 1, text: "Are we still on for 6?", date: now.addingTimeInterval(-600))
        addMessage(url, id: 2, chat: 1, handle: 1, text: "Yes! See you there", fromMe: true, date: now.addingTimeInterval(-500))
        addMessage(url, id: 3, chat: 2, handle: 2, text: nil, body: typedStream("Bring the rope 🧗"), date: now.addingTimeInterval(-400))
        addMessage(url, id: 4, chat: 1, handle: 1, text: "Loved “Yes! See you there”", reaction: true, date: now.addingTimeInterval(-300))
        addMessage(url, id: 5, chat: 1, handle: 1, text: "\u{FFFC}", attachment: true, date: now.addingTimeInterval(-200))
        addMessage(url, id: 6, chat: 2, handle: 2, text: nil, body: typedStream(longText), read: true, date: now.addingTimeInterval(-100))

        report("Messages' text is read out of attributedBody",
               MessageText.fromAttributedBody(typedStream("Bring the rope 🧗")) == "Bring the rope 🧗"
                   && MessageText.fromAttributedBody(typedStream(longText)) == longText
                   && MessageText.fromAttributedBody(Data("garbage".utf8)) == nil)
        let stamp = Date(timeIntervalSinceReferenceDate: 787_000_000)
        report("Messages' dates are read in nanoseconds or seconds",
               abs(MessageText.date(787_000_000_000_000_000).timeIntervalSince(stamp)) < 0.001 && MessageText.date(787_000_000) == stamp)

        do {
            let db = try MessagesDatabase(url: url)
            let chats = try db.recentChats()
            report("recent conversations come newest first, with groups named",
                   chats.map(\.id) == ["any;+;chat123456", "any;-;+15551234567"] && chats.first?.isGroup == true
                       && chats.first?.latest.chatName == "Climbing crew" && chats.first?.latest.text == longText.trimmingCharacters(in: .whitespaces)
                       && chats.last?.isGroup == false,
                   chats.map { "\($0.latest.chatName.isEmpty ? $0.latest.chatIdentifier : $0.latest.chatName): \($0.latest.text.prefix(20))" }.joined(separator: " | "))
            let thread = try db.messages(inChat: "any;-;+15551234567")
            report("a conversation lists its messages, without reactions, and names attachments",
                   thread.map(\.text) == ["Are we still on for 6?", "Yes! See you there", "Attachment"] && thread[1].isFromMe,
                   thread.map(\.text).joined(separator: " | "))
            let newer = try db.messages(after: 2)
            let latest = try db.latestRowID()
            report("new messages are found by row", newer.map(\.id) == [3, 5, 6] && latest == 6, "\(newer.map(\.id))")
            let unreadAll = try db.unreadCount(after: 0), unreadLater = try db.unreadCount(after: 5)
            report("unread messages from others are counted", unreadAll == 3 && unreadLater == 0, "\(unreadAll), \(unreadLater)")
        } catch {
            report("read a Messages database", false, "\(error)")
        }
        do {
            _ = try MessagesDatabase(url: dir.appendingPathComponent("none.db"))
            report("a missing database is reported", false)
        } catch {
            report("a missing database is reported", (error as? MessagesDatabase.Failure) == .missing)
        }

        // The tool: a new message shows in the notch until it's read.
        let settings = AppSettings.shared
        let saved = (settings.messagesContactNames, settings.messagesShowInNotch, settings.bannerReplies)
        settings.messagesContactNames = false
        settings.messagesShowInNotch = true
        settings.bannerReplies = false
        let tool = MessagesTool()
        tool.databaseURL = url
        tool.start()
        let quiet = tool.liveActivity == nil && tool.access == .ok && tool.chats.count == 2
        addMessage(url, id: 7, chat: 1, handle: 1, text: "Running 5 minutes late")
        tool.poll()
        let shown = tool.liveActivity
        report("a new message shows beside the notch with the unread count",
               quiet && shown?.priority == ActivityPriority.message && shown?.trailing == .text("1", .green)
                   && tool.selectedChatID == "any;-;+15551234567" && tool.thread.last?.text == "Running 5 minutes late",
               "quiet \(quiet), \(String(describing: shown?.trailing))")
        var db: OpaquePointer?
        if sqlite3_open(url.path, &db) == SQLITE_OK {
            sqlite3_exec(db, "UPDATE message SET is_read = 1 WHERE ROWID = 7", nil, nil, nil)
            sqlite3_close(db)
        }
        tool.poll()
        report("reading it, here or on another device, clears it", tool.liveActivity == nil && tool.unread == 0)
        tool.stop()
        HUDCenter.shared.dismiss()
        settings.messagesContactNames = saved.0
        settings.messagesShowInNotch = saved.1
        settings.bannerReplies = saved.2
    }

    private static func messageSendingTests() {
        let tricky = "-Quote \" and \\ backslash\nnew line; end tell"
        let args = MessageSender.arguments(text: tricky, chatID: "any;-;+15551234567")
        report("replies go to Messages as arguments, never inside the script",
               args.suffix(3) == ["--", tricky, "any;-;+15551234567"] && !args.dropLast(2).joined().contains("Quote"))

        let text = "Running late! 10 min & #sorry 🙏"
        let wa = MessageDrafts.url(.whatsApp, to: "+1 (555) 123-4567", text: text, installed: true)?.absoluteString
        let waWeb = MessageDrafts.url(.whatsApp, to: "+1 555 123 4567", text: text, installed: false)?.absoluteString
        let tgUser = MessageDrafts.url(.telegram, to: "@alice_b", text: text, installed: true)?.absoluteString
        let tgPhone = MessageDrafts.url(.telegram, to: "+44 20 7946 0000", text: "Hi", installed: true)?.absoluteString
        let tgAny = MessageDrafts.url(.telegram, to: "", text: "Hi", installed: true)?.absoluteString
        let tgWeb = MessageDrafts.url(.telegram, to: "alice_b", text: "Hi", installed: false)?.absoluteString
        let encoded = "Running%20late%21%2010%20min%20%26%20%23sorry%20%F0%9F%99%8F"
        report("WhatsApp drafts open the chat with the text typed in",
               wa == "whatsapp://send?phone=15551234567&text=\(encoded)" && waWeb == "https://wa.me/15551234567?text=\(encoded)", wa ?? "nil")
        report("Telegram drafts open a username, a phone number or the chat picker",
               tgUser == "tg://resolve?domain=alice_b&text=\(encoded)" && tgPhone == "tg://resolve?phone=442079460000&text=Hi"
                   && tgAny == "tg://msg?text=Hi" && tgWeb == "https://t.me/alice_b?text=Hi",
               [tgUser, tgPhone, tgAny, tgWeb].map { $0 ?? "nil" }.joined(separator: " | "))
    }

    // MARK: Banners

    final class FakeNode: BannerElement {
        var role: String, subrole: String, label: String, value: String, title: String, identifier = ""
        var children: [FakeNode]
        var actions: [String]
        var performed: [String] = []
        var onPerform: ((String) -> Void)?

        init(_ role: String, subrole: String = "", label: String = "", value: String = "", title: String = "",
             actions: [String] = [], children: [FakeNode] = []) {
            self.role = role; self.subrole = subrole; self.label = label; self.value = value; self.title = title
            self.actions = actions; self.children = children
        }

        func perform(_ action: String) -> Bool {
            performed.append(action)
            onPerform?(action)
            return true
        }

        func setValue(_ text: String) -> Bool {
            guard ["AXTextField", "AXTextArea"].contains(role) else { return false }
            value = text
            return true
        }
    }

    private static func bannerTests() async {
        let reply = "Name:Reply\nTarget:0x0\nSelector:(null)"
        let banner = FakeNode("AXGroup", subrole: "AXNotificationCenterBanner", label: "WhatsApp, Alice, See you at 6",
                              actions: ["AXPress", reply, "Name:Close\nTarget:0x0\nSelector:(null)"],
                              children: [FakeNode("AXStaticText", value: "Alice"), FakeNode("AXStaticText", value: "See you at 6")])
        let field = FakeNode("AXTextField")
        let send = FakeNode("AXButton", title: "Send")
        banner.onPerform = { action in
            if action == reply { banner.children += [field, send] }
        }
        let plain = FakeNode("AXGroup", subrole: "AXNotificationCenterBanner", label: "Calendar, Standup, In 5 minutes",
                             actions: ["AXPress"], children: [FakeNode("AXStaticText", value: "Standup"), FakeNode("AXStaticText", value: "In 5 minutes")])
        let root = FakeNode("AXApplication", children: [
            FakeNode("AXWindow", children: [FakeNode("AXGroup", children: [banner])]),
            FakeNode("AXWindow", children: [plain]),
            FakeNode("AXWindow", children: [FakeNode("AXGroup", label: "Not a banner")]),
        ])
        let found = BannerReader.find(in: root)
        report("notification banners are found and read",
               found.map(\.0) == [NotificationBanner(app: "WhatsApp", title: "Alice", body: "See you at 6", canReply: true),
                                  NotificationBanner(app: "Calendar", title: "Standup", body: "In 5 minutes", canReply: false)],
               found.map { "\($0.0.app): \($0.0.title) / \($0.0.body) reply \($0.0.canReply)" }.joined(separator: " | "))
        let sent = await BannerReader.reply(banner, text: "On my way", refreshed: { banner }, pause: {})
        report("replying opens the banner's field, types and sends",
               sent && banner.performed.first == reply && field.value == "On my way" && send.performed == [kAXPressAction as String])
        let refused = await BannerReader.reply(plain, text: "Hi", refreshed: { plain }, pause: {})
        report("a banner without Reply isn't touched", !refused && plain.performed.isEmpty)
    }

    // MARK: Wiring

    private static func phase3WiringTests() {
        let center = ToolCenter.shared
        report("Messages is a tool with its own tab",
               center.tools.contains { $0 === center.messages } && NotchTab.tab(forTool: "messages") == .messages
                   && NotchTab.toolTabs.contains(.messages) && center.messages.permissions.first == .fullDiskAccess)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("menu-test.txt")
        let item = ShelfMenu.shareLinkItem([file])
        let titles = item.submenu?.items.map(\.title) ?? []
        let r2Ready = ShareLinks.shared.r2 != nil
        report("the shelf menu offers Share Link: Litterbox times, and R2 once it's set up",
               item.title == "Share Link" && titles.contains("3 Days") && titles.contains("1 Hour")
                   && (r2Ready ? titles.filter { $0 == "3 Days" }.count == 2 : titles.contains("Set Up R2…")),
               titles.joined(separator: ", "))
    }
}
