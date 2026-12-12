import CryptoKit
import Foundation
import Security

/// Sends one HTTP request. The real one uses URLSession; self-tests swap in a fake so nothing
/// is uploaded while testing.
protocol ShareTransport: Sendable {
    /// `bodyFile`, when given, is streamed as the request body.
    func send(_ request: URLRequest, bodyFile: URL?, progress: @escaping @Sendable (Double) -> Void) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: ShareTransport {
    func send(_ request: URLRequest, bodyFile: URL?, progress: @escaping @Sendable (Double) -> Void) async throws -> (Data, HTTPURLResponse) {
        let delegate = UploadProgress(progress)
        let (data, response): (Data, URLResponse)
        if let bodyFile {
            (data, response) = try await URLSession.shared.upload(for: request, fromFile: bodyFile, delegate: delegate)
        } else {
            (data, response) = try await URLSession.shared.data(for: request, delegate: delegate)
        }
        guard let http = response as? HTTPURLResponse else { throw ShareError.message("The server sent an unexpected answer") }
        return (data, http)
    }

    private final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let report: @Sendable (Double) -> Void
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            report(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
        }
    }
}

enum ShareError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

// MARK: - Litterbox

/// Litterbox (litterbox.catbox.moe): free, no account, files deleted after 1 to 72 hours.
enum Litterbox {
    static let endpoint = URL(string: "https://litterbox.catbox.moe/resources/internals/api.php")!
    static let fileHost = "https://litter.catbox.moe/"
    /// Litterbox takes files up to 1 GB.
    static let maxBytes: Int64 = 1_000_000_000
    static let durations = [1, 12, 24, 72]

    /// Writes the multipart upload body: the form fields, then the encrypted file.
    static func writeBody(to url: URL, boundary: String, hours: Int, writeFile: (FileHandle) throws -> Void) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var head = ""
        for (name, value) in [("reqtype", "fileupload"), ("time", "\(hours)h"), ("fileNameLength", "16")] {
            head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
        }
        head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"fileToUpload\"; filename=\"shared.bin\"\r\n"
        head += "Content-Type: application/octet-stream\r\n\r\n"
        handle.write(Data(head.utf8))
        try writeFile(handle)
        handle.write(Data("\r\n--\(boundary)--\r\n".utf8))
    }

    static func request(boundary: String) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("NotchShelf", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 600
        return request
    }

    /// The uploaded file's name (such as `k3j5…x.bin`) from Litterbox's answer.
    static func fileName(from data: Data, status: Int) throws -> String {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard (200..<300).contains(status) else {
            if status == 412 || status == 413 { throw ShareError.message("Litterbox turned the file down; it takes files up to 1 GB") }
            throw ShareError.message("Litterbox couldn't take the file (\(status)\(text.isEmpty ? "" : ": \(text.prefix(80))"))")
        }
        guard text.hasPrefix(fileHost), let name = text.split(separator: "/").last.map(String.init),
              name.range(of: #"^[A-Za-z0-9]+\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil else {
            throw ShareError.message("Litterbox answered with something that isn't a link: \(text.prefix(80))")
        }
        return name
    }
}

// MARK: - S3 signing (Cloudflare R2)

/// AWS Signature Version 4, which Cloudflare R2 uses for its S3-compatible API.
struct S3Signer {
    let accessKey: String
    let secretKey: String
    var region = "auto"
    var service = "s3"

    static let unsignedPayload = "UNSIGNED-PAYLOAD"

    static func stamp(_ date: Date) -> (date: String, time: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let time = formatter.string(from: date)
        return (String(time.prefix(8)), time)
    }

    /// RFC 3986 encoding, as SigV4 wants: only A–Z, a–z, 0–9, -, ., _ and ~ stay as they are.
    static func encode(_ text: String, keepSlash: Bool = false) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if keepSlash { allowed.insert("/") }
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    static func sha256Hex(_ data: Data) -> String { Hashing.hex(SHA256.hash(data: data)) }

    private func signingKey(_ day: String) -> SymmetricKey {
        func hmac(_ key: SymmetricKey, _ text: String) -> SymmetricKey {
            SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)))
        }
        var key = SymmetricKey(data: Data("AWS4\(secretKey)".utf8))
        for part in [day, region, service, "aws4_request"] { key = hmac(key, part) }
        return key
    }

    /// The signature over a canonical request.
    func signature(method: String, url: URL, query: [(String, String)], headers: [(String, String)],
                   payloadHash: String, date: Date) -> (signature: String, signedHeaders: String, scope: String) {
        let (day, time) = Self.stamp(date)
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let path = url.path(percentEncoded: false)
        let canonicalPath = Self.encode(path.isEmpty ? "/" : path, keepSlash: true)
        let encodedQuery: [(String, String)] = query.map { (Self.encode($0.0), Self.encode($0.1)) }
        let sortedQuery = encodedQuery.sorted { (a: (String, String), b: (String, String)) -> Bool in
            a.0 == b.0 ? a.1 < b.1 : a.0 < b.0
        }
        let canonicalQuery = sortedQuery.map { (pair: (String, String)) -> String in pair.0 + "=" + pair.1 }.joined(separator: "&")
        let trimmed: [(String, String)] = headers.map { ($0.0.lowercased(), $0.1.trimmingCharacters(in: .whitespaces)) }
        let sortedHeaders = trimmed.sorted { (a: (String, String), b: (String, String)) -> Bool in a.0 < b.0 }
        let canonicalHeaders = sortedHeaders.map { (pair: (String, String)) -> String in pair.0 + ":" + pair.1 + "\n" }.joined()
        let signedHeaders = sortedHeaders.map { (pair: (String, String)) -> String in pair.0 }.joined(separator: ";")
        let canonical = [method, canonicalPath, canonicalQuery, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let toSign = ["AWS4-HMAC-SHA256", time, scope, Self.sha256Hex(Data(canonical.utf8))].joined(separator: "\n")
        let signature = Hashing.hex(HMAC<SHA256>.authenticationCode(for: Data(toSign.utf8), using: signingKey(day)))
        return (signature, signedHeaders, scope)
    }

    /// Signs `request` in its Authorization header. Adds x-amz-date and x-amz-content-sha256.
    func sign(_ request: inout URLRequest, payloadHash: String = unsignedPayload, date: Date = Date()) {
        guard let url = request.url, let host = url.host else { return }
        request.setValue(Self.stamp(date).time, forHTTPHeaderField: "x-amz-date")
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        var headers: [(String, String)] = [("host", url.port.map { "\(host):\($0)" } ?? host)]
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            let lower = name.lowercased()
            if lower.hasPrefix("x-amz-") || lower == "content-md5" || lower == "range" { headers.append((lower, value)) }
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { ($0.name, $0.value ?? "") } ?? []
        let result = signature(method: request.httpMethod ?? "GET", url: url, query: query, headers: headers,
                               payloadHash: payloadHash, date: date)
        request.setValue("AWS4-HMAC-SHA256 Credential=\(accessKey)/\(result.scope), SignedHeaders=\(result.signedHeaders), Signature=\(result.signature)",
                         forHTTPHeaderField: "Authorization")
    }

    /// A link anyone can open until it expires (at most 7 days for SigV4).
    func presignedURL(_ url: URL, method: String = "GET", expires: Int, date: Date = Date()) -> URL {
        let (day, time) = Self.stamp(date)
        let host = url.port.map { "\(url.host ?? ""):\($0)" } ?? (url.host ?? "")
        var query: [(String, String)] = [
            ("X-Amz-Algorithm", "AWS4-HMAC-SHA256"),
            ("X-Amz-Credential", "\(accessKey)/\(day)/\(region)/\(service)/aws4_request"),
            ("X-Amz-Date", time),
            ("X-Amz-Expires", String(min(expires, 604_800))),
            ("X-Amz-SignedHeaders", "host"),
        ]
        let result = signature(method: method, url: url, query: query, headers: [("host", host)],
                               payloadHash: Self.unsignedPayload, date: date)
        query.append(("X-Amz-Signature", result.signature))
        let path = Self.encode(url.path(percentEncoded: false), keepSlash: true)
        let encodedQuery = query.map { "\(Self.encode($0.0))=\(Self.encode($0.1))" }.joined(separator: "&")
        return URL(string: "\(url.scheme ?? "https")://\(host)\(path)?\(encodedQuery)")!
    }
}

/// Your own Cloudflare R2 bucket. Files go up as they are (the bucket is private) and the link
/// is a signed one that stops working when it expires.
struct R2Bucket {
    var accountID: String
    var bucket: String
    var accessKey: String
    var secretKey: String

    static let prefix = "notchshelf/"

    var isComplete: Bool { ![accountID, bucket, accessKey, secretKey].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    var signer: S3Signer { S3Signer(accessKey: accessKey, secretKey: secretKey) }

    func objectURL(_ key: String) -> URL {
        URL(string: "https://\(accountID).r2.cloudflarestorage.com/\(bucket)/\(S3Signer.encode(key, keepSlash: true))")!
    }

    var lifecycleURL: URL { URL(string: "https://\(accountID).r2.cloudflarestorage.com/\(bucket)?lifecycle")! }

    /// A key no one can guess, keeping the file's name for the download.
    static func newKey(for name: String) -> String {
        let random = Data((0..<12).map { _ in UInt8.random(in: 0...255) }).base64URL
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return prefix + random + "/" + safe
    }

    func uploadRequest(key: String, contentType: String, length: Int64, date: Date = Date()) -> URLRequest {
        var request = URLRequest(url: objectURL(key))
        request.httpMethod = "PUT"
        request.timeoutInterval = 600
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(String(length), forHTTPHeaderField: "Content-Length")
        signer.sign(&request, date: date)
        return request
    }

    func deleteRequest(key: String, date: Date = Date()) -> URLRequest {
        var request = URLRequest(url: objectURL(key))
        request.httpMethod = "DELETE"
        signer.sign(&request, date: date)
        return request
    }

    /// The rule that deletes NotchShelf's uploads after `days`.
    static func lifecycleXML(days: Int) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <LifecycleConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Rule><ID>notchshelf-expire</ID><Status>Enabled</Status><Filter><Prefix>\(prefix)</Prefix></Filter><Expiration><Days>\(days)</Days></Expiration></Rule></LifecycleConfiguration>
        """.utf8)
    }

    enum LifecycleResult: Equatable { case added, alreadySet, otherRules }

    /// Adds the delete-after rule, but only to a bucket that has no lifecycle rules yet:
    /// setting rules replaces all of them, and the bucket's other rules aren't ours to drop.
    func addExpiryRule(days: Int, transport: ShareTransport) async throws -> LifecycleResult {
        var get = URLRequest(url: lifecycleURL)
        get.httpMethod = "GET"
        signer.sign(&get)
        let (data, response) = try await transport.send(get, bodyFile: nil, progress: { _ in })
        let text = String(decoding: data, as: UTF8.self)
        if response.statusCode == 200 {
            return text.contains("<ID>notchshelf-expire</ID>") ? .alreadySet : .otherRules
        }
        guard response.statusCode == 404, text.contains("NoSuchLifecycleConfiguration") else {
            throw R2Bucket.failure(status: response.statusCode, body: data)
        }
        let body = Self.lifecycleXML(days: days)
        var put = URLRequest(url: lifecycleURL)
        put.httpMethod = "PUT"
        put.httpBody = body
        put.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        put.setValue(Data(Insecure.MD5.hash(data: body)).base64EncodedString(), forHTTPHeaderField: "Content-MD5")
        signer.sign(&put, payloadHash: S3Signer.sha256Hex(body))
        let (putData, putResponse) = try await transport.send(put, bodyFile: nil, progress: { _ in })
        guard (200..<300).contains(putResponse.statusCode) else { throw R2Bucket.failure(status: putResponse.statusCode, body: putData) }
        return .added
    }

    /// R2's error, in a sentence.
    static func failure(status: Int, body: Data) -> ShareError {
        let text = String(decoding: body, as: UTF8.self)
        let code = text.range(of: #"(?<=<Code>)[^<]+"#, options: .regularExpression).map { String(text[$0]) }
        let message = text.range(of: #"(?<=<Message>)[^<]+"#, options: .regularExpression).map { String(text[$0]) }
        switch (status, code) {
        case (403, _), (_, "SignatureDoesNotMatch"), (_, "InvalidAccessKeyId"):
            return .message("R2 turned the keys down. Check the access key and secret in Settings › Shelf")
        case (404, "NoSuchBucket"):
            return .message("R2 has no bucket with that name in this account")
        default:
            return .message("R2 answered \(status)\(message.map { ": \($0)" } ?? code.map { ": \($0)" } ?? "")")
        }
    }
}

// MARK: - Keychain

/// The R2 secret key lives in the login keychain, not in preferences.
enum ShareKeychain {
    static let service = "NotchShelf Cloudflare R2"

    static func secret(account: String) -> String? {
        guard !account.isEmpty else { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func setSecret(_ secret: String?, account: String) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let secret, !secret.isEmpty, !account.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(secret.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
