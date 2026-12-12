import AppKit
import UniformTypeIdentifiers

/// A link made by Share Link, kept so it can be copied again until it expires.
struct SharedLink: Codable, Identifiable, Equatable {
    enum Host: String, Codable { case litterbox, r2 }
    var id = UUID()
    var name: String
    var link: String
    var host: Host
    var created: Date
    var expires: Date
    var size: Int64
    /// The R2 object, so it can be deleted early.
    var objectKey: String?

    var isExpired: Bool { expires <= Date() }
}

/// Uploads shelf files and copies a link that expires. Nothing is uploaded until you choose
/// Share Link on a file.
@MainActor
final class ShareLinks: ObservableObject {
    static let shared = ShareLinks()

    @Published private(set) var links: [SharedLink] = []
    /// The file being shared and its progress, 0…1.
    @Published private(set) var current: (name: String, progress: Double)?

    var transport: ShareTransport = URLSessionTransport()
    /// Where the list of links is kept; nil keeps it in memory (self-tests).
    var storeURL: URL? = Paths.support.appendingPathComponent("shared-links.json")
    private var task: Task<Void, Never>?
    private let settings = AppSettings.shared

    static let defaultPage = "https://mustansir-vora.github.io/NotchShelf/share/"

    init(storeURL: URL? = Paths.support.appendingPathComponent("shared-links.json"), transport: ShareTransport = URLSessionTransport()) {
        self.storeURL = storeURL
        self.transport = transport
        load()
    }

    var isBusy: Bool { task != nil }

    // MARK: Settings

    var pageURL: String {
        let page = settings.sharePageURL.trimmingCharacters(in: .whitespaces)
        return page.isEmpty ? Self.defaultPage : page
    }

    /// Self-tests use a made-up bucket instead of the one in Settings.
    var r2Override: R2Bucket?

    var r2: R2Bucket? {
        if let r2Override { return r2Override }
        let bucket = R2Bucket(accountID: settings.r2AccountID.trimmingCharacters(in: .whitespaces),
                              bucket: settings.r2Bucket.trimmingCharacters(in: .whitespaces),
                              accessKey: settings.r2AccessKey.trimmingCharacters(in: .whitespaces),
                              secretKey: ShareKeychain.secret(account: settings.r2AccessKey.trimmingCharacters(in: .whitespaces)) ?? "")
        return bucket.isComplete ? bucket : nil
    }

    // MARK: Sharing from the shelf

    /// The Share Link menu's action: zips several files into one, uploads, copies the link.
    func share(_ urls: [URL], host: SharedLink.Host, hours: Int) {
        guard !urls.isEmpty, task == nil else {
            if task != nil { HUDCenter.shared.message("A link is already being made", symbol: "hourglass") }
            return
        }
        if host == .litterbox && !confirmLitterbox() { return }
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.task = nil
                self.current = nil
                ToolCenter.shared.setJobProgress(nil)
            }
            do {
                let (file, cleanup) = try await self.singleFile(urls)
                defer { cleanup() }
                let link = try await self.makeLink(for: file, host: host, hours: hours)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.link, forType: .string)
                HUDCenter.shared.message("Link copied · \(Self.describe(hours: hours))", symbol: "link", duration: 2.5)
            } catch is CancellationError {
                HUDCenter.shared.message("Share link cancelled", symbol: "xmark.circle.fill")
            } catch ShareCrypto.Failure.cancelled {
                HUDCenter.shared.message("Share link cancelled", symbol: "xmark.circle.fill")
            } catch {
                let alert = NSAlert()
                alert.messageText = "The link couldn't be made"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    func cancel() { task?.cancel() }

    static func describe(hours: Int) -> String {
        hours % 24 == 0 ? "expires in \(hours / 24) day\(hours == 24 ? "" : "s")" : "expires in \(hours) hour\(hours == 1 ? "" : "s")"
    }

    /// Litterbox is someone else's free service: say so once, before the first upload.
    private func confirmLitterbox() -> Bool {
        if UserDefaults.standard.bool(forKey: "shareLitterboxExplained") { return true }
        let alert = NSAlert()
        alert.messageText = "Make an encrypted link?"
        alert.informativeText = """
        The file is encrypted on this Mac, then uploaded to Litterbox, a free file host that deletes it when the link expires. \
        The key is only in the link, so Litterbox can't open the file; anyone with the link can.

        Litterbox is a small free service: it may be blocked on some networks, and it's not for commercial use. \
        For your own storage, set up Cloudflare R2 in Settings › Shelf.
        """
        alert.addButton(withTitle: "Upload")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(true, forKey: "shareLitterboxExplained")
        return true
    }

    /// One file to upload: the file itself, or several files or a folder zipped together.
    private func singleFile(_ urls: [URL]) async throws -> (URL, () -> Void) {
        var isFolder: ObjCBool = false
        if urls.count == 1, FileManager.default.fileExists(atPath: urls[0].path, isDirectory: &isFolder), !isFolder.boolValue {
            return (urls[0], {})
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfShare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "\(urls.count) files"
        let zip = folder.appendingPathComponent(name + ".zip")
        current = (zip.lastPathComponent, 0)
        let staging = folder.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for url in urls { try FileManager.default.copyItem(at: url, to: staging.appendingPathComponent(url.lastPathComponent)) }
        let source = urls.count == 1 ? staging.appendingPathComponent(urls[0].lastPathComponent) : staging
        try await ProcessRunner.check("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc"] + (urls.count == 1 ? ["--keepParent"] : []) + [source.path, zip.path],
                                      failure: "The files couldn't be zipped")
        return (zip, { try? FileManager.default.removeItem(at: folder) })
    }

    // MARK: Making links

    /// Encrypts and uploads to Litterbox, or uploads to R2, and records the link.
    func makeLink(for file: URL, host: SharedLink.Host, hours: Int) async throws -> SharedLink {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let name = file.lastPathComponent
        current = (name, 0)
        let report: @Sendable (Double) -> Void = { value in
            Task { @MainActor in
                self.current = (name, value)
                ToolCenter.shared.setJobProgress(value, symbol: "link", cancellable: true)
            }
        }
        report(0)
        var link: SharedLink
        switch host {
        case .litterbox: link = try await uploadToLitterbox(file, name: name, size: size, hours: hours, progress: report)
        case .r2: link = try await uploadToR2(file, name: name, size: size, hours: hours, progress: report)
        }
        link.size = size
        links.insert(link, at: 0)
        prune()
        save()
        return link
    }

    private func uploadToLitterbox(_ file: URL, name: String, size: Int64, hours: Int,
                                   progress: @escaping @Sendable (Double) -> Void) async throws -> SharedLink {
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let header = ShareCrypto.Header(name: name, type: type, size: size)
        let headerSize = try JSONEncoder().encode(header).count
        guard ShareCrypto.encryptedSize(fileSize: size, headerSize: headerSize) < Litterbox.maxBytes else {
            throw ShareError.message("Litterbox takes files up to 1 GB. Set up Cloudflare R2 in Settings › Shelf for larger files.")
        }
        let key = ShareCrypto.newKey()
        let boundary = "NotchShelf-" + UUID().uuidString
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfUpload-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: body) }
        let hoursValue = Litterbox.durations.contains(hours) ? hours : 72
        // Encrypting takes the first fifth of the ring, uploading the rest.
        try await Task.detached(priority: .userInitiated) {
            try Litterbox.writeBody(to: body, boundary: boundary, hours: hoursValue) { handle in
                try ShareCrypto.encrypt(file, as: header, key: key, into: handle,
                                        progress: { progress($0 * 0.2) }, isCancelled: { Task.isCancelled })
            }
        }.value
        try Task.checkCancellation()
        let (data, response) = try await transport.send(Litterbox.request(boundary: boundary), bodyFile: body,
                                                        progress: { progress(0.2 + $0 * 0.8) })
        let fileName = try Litterbox.fileName(from: data, status: response.statusCode)
        let page = pageURL.hasSuffix("/") || pageURL.hasSuffix(".html") ? pageURL : pageURL + "/"
        return SharedLink(name: name, link: "\(page)#l/\(fileName)/\(ShareCrypto.encode(key))", host: .litterbox,
                          created: Date(), expires: Date().addingTimeInterval(TimeInterval(hoursValue * 3600)), size: size)
    }

    private func uploadToR2(_ file: URL, name: String, size: Int64, hours: Int,
                            progress: @escaping @Sendable (Double) -> Void) async throws -> SharedLink {
        guard let bucket = r2 else { throw ShareError.message("Set up your Cloudflare R2 bucket in Settings › Shelf first") }
        let key = R2Bucket.newKey(for: name)
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let request = bucket.uploadRequest(key: key, contentType: type, length: size)
        let (data, response) = try await transport.send(request, bodyFile: file, progress: progress)
        guard (200..<300).contains(response.statusCode) else { throw R2Bucket.failure(status: response.statusCode, body: data) }
        let seconds = min(hours * 3600, 604_800)
        let url = bucket.signer.presignedURL(bucket.objectURL(key), expires: seconds)
        return SharedLink(name: name, link: url.absoluteString, host: .r2, created: Date(),
                          expires: Date().addingTimeInterval(TimeInterval(seconds)), size: size, objectKey: key)
    }

    // MARK: The list of links

    func copy(_ link: SharedLink) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.link, forType: .string)
        HUDCenter.shared.message("Link copied", symbol: "link")
    }

    /// Forgets a link. An R2 file is deleted from the bucket too, so the link stops working.
    func remove(_ link: SharedLink) async throws {
        if link.host == .r2, let key = link.objectKey, !link.isExpired, let bucket = r2 {
            let (data, response) = try await transport.send(bucket.deleteRequest(key: key), bodyFile: nil, progress: { _ in })
            guard (200..<300).contains(response.statusCode) || response.statusCode == 404 else {
                throw R2Bucket.failure(status: response.statusCode, body: data)
            }
        }
        links.removeAll { $0.id == link.id }
        save()
    }

    /// Expired links are kept for a day so you can see they've gone, then dropped.
    private func prune() {
        links.removeAll { $0.expires < Date().addingTimeInterval(-86_400) }
    }

    private func load() {
        guard let storeURL, let data = try? Data(contentsOf: storeURL),
              let saved = try? JSONDecoder().decode([SharedLink].self, from: data) else { return }
        links = saved
        prune()
    }

    private func save() {
        guard let storeURL, let data = try? JSONEncoder().encode(links) else { return }
        try? data.write(to: storeURL, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storeURL.path)
    }
}
