import Foundation
import Network

/// A tiny HTTP server on 127.0.0.1 that other programs on this Mac (such as coding-agent
/// hooks) use to tell NotchShelf things. It accepts only loopback connections, only POST, and
/// only requests carrying the secret token saved next to the port in Application Support
/// (readable by this user alone). It runs only while some feature needs it.
@MainActor
final class LocalServer {
    static let shared = LocalServer()

    typealias Handler = (_ path: String, _ body: Data) -> Void

    static let ports: ClosedRange<UInt16> = 47815...47834
    static let tokenHeader = "x-notchshelf-token"
    static var portFile: URL { Paths.support.appendingPathComponent("server-port") }
    static var tokenFile: URL { Paths.support.appendingPathComponent("server-token") }

    private(set) var port: UInt16?
    private var listener: NWListener?
    private var users = Set<String>()
    private var routes: [String: Handler] = [:]
    private let queue = DispatchQueue(label: "NotchShelf.LocalServer")

    /// The secret every request must carry. Made once and kept, so hooks never need updating.
    lazy var token: String = {
        if let saved = try? String(contentsOf: Self.tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), saved.count >= 32 {
            return saved
        }
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let fresh = bytes.map { String(format: "%02x", $0) }.joined()
        Self.writePrivate(fresh, to: Self.tokenFile)
        return fresh
    }()

    /// Requests to paths starting with `prefix` go to `handler` (on the main thread).
    func route(_ prefix: String, handler: @escaping Handler) {
        routes[prefix] = handler
    }

    func removeRoute(_ prefix: String) {
        routes.removeValue(forKey: prefix)
    }

    /// Starts the server for `user` if it isn't running yet.
    func acquire(_ user: String) {
        users.insert(user)
        if listener == nil { listen(on: Self.ports.lowerBound) }
    }

    /// Stops the server once nothing needs it.
    func release(_ user: String) {
        users.remove(user)
        guard users.isEmpty else { return }
        listener?.cancel()
        listener = nil
        port = nil
        // With no port file, hooks skip the request instead of trying a closed port.
        try? FileManager.default.removeItem(at: Self.portFile)
    }

    var isRunning: Bool { port != nil }

    private func listen(on candidate: UInt16) {
        guard Self.ports.contains(candidate), let nwPort = NWEndpoint.Port(rawValue: candidate) else { return }
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else {
            listen(on: candidate + 1)
            return
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.listener === listener else { return }
                switch state {
                case .ready:
                    self.port = candidate
                    _ = self.token
                    Self.writePrivate(String(candidate), to: Self.portFile)
                case .failed:
                    // Port taken: try the next one.
                    listener.cancel()
                    self.listener = nil
                    self.listen(on: candidate + 1)
                default:
                    break
                }
            }
        }
        listener.start(queue: queue)
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private nonisolated func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = HTTPRequest(buffer) {
                Task { @MainActor in
                    let status = self?.handle(request) ?? 500
                    Self.respond(connection, status: status)
                }
            } else if complete || error != nil || buffer.count > 1_048_576 {
                Self.respond(connection, status: 400)
            } else {
                self?.receive(connection, buffer: buffer)
            }
        }
    }

    private func handle(_ request: HTTPRequest) -> Int {
        guard request.method == "POST" else { return 405 }
        guard request.headers[Self.tokenHeader] == token else { return 401 }
        guard let match = routes.keys.sorted(by: { $0.count > $1.count }).first(where: { request.path.hasPrefix($0) }),
              let handler = routes[match] else { return 404 }
        handler(String(request.path.dropFirst(match.count)), request.body)
        return 204
    }

    private nonisolated static func respond(_ connection: NWConnection, status: Int) {
        let reason = [204: "No Content", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found",
                      405: "Method Not Allowed", 500: "Internal Server Error"][status] ?? "Error"
        let text = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    /// Writes a small file only this user can read.
    static func writePrivate(_ text: String, to url: URL) {
        try? Data(text.utf8).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Just enough HTTP/1.1 parsing for small POSTs: request line, headers, Content-Length body.
struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    /// Nil until `data` holds the whole request.
    init?(_ data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return nil }
        method = String(requestLine[0])
        path = String(requestLine[1])
        self.headers = headers
        body = Data(data[bodyStart..<(bodyStart + length)])
    }
}
