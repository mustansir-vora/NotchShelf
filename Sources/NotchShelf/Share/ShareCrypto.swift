import CryptoKit
import Foundation

/// The encrypted file format of share links ("NSL1"). The Mac encrypts the file before it's
/// uploaded; the recipient's browser decrypts it with the key in the link's #fragment, which
/// browsers never send to any server. The host only ever sees random bytes.
///
/// Layout: the four bytes "NSL1", then records. Each record is a 4-byte big-endian length and
/// that many bytes of AES-256-GCM ciphertext followed by its 16-byte tag.
/// - Record 0 is JSON describing the file: `{"name", "type", "size"}`.
/// - The other records hold the file in 1 MiB pieces.
/// - Record i is sealed with the nonce of 8 zero bytes then i as a 4-byte big-endian number,
///   and authenticates one byte: 1 for the last record, 0 for the others. So records can't be
///   swapped, dropped or cut off without decryption failing.
/// Every file gets a new random key, so the counter nonces are never reused with a key.
/// docs/share/index.html reads the same format.
enum ShareCrypto {
    static let magic = Data("NSL1".utf8)
    static let chunkSize = 1 << 20
    /// Bytes added per record: the length and the tag.
    static let recordOverhead = 4 + 16

    struct Header: Codable, Equatable {
        var name: String
        var type: String
        var size: Int64
    }

    enum Failure: LocalizedError {
        case notShareFile, damaged, cancelled
        var errorDescription: String? {
            switch self {
            case .notShareFile: return "This isn't a NotchShelf share file"
            case .damaged: return "The file couldn't be decrypted: the link is incomplete or the file was changed"
            case .cancelled: return "Cancelled"
            }
        }
    }

    static func newKey() -> SymmetricKey { SymmetricKey(size: .bits256) }

    /// The key as it appears in links: base64url without padding (43 characters).
    static func encode(_ key: SymmetricKey) -> String {
        key.withUnsafeBytes { Data($0) }.base64URL
    }

    static func decodeKey(_ text: String) -> SymmetricKey? {
        guard let data = Data(base64URL: text), data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    static func nonce(_ index: UInt32) -> AES.GCM.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        bytes[8] = UInt8(truncatingIfNeeded: index >> 24)
        bytes[9] = UInt8(truncatingIfNeeded: index >> 16)
        bytes[10] = UInt8(truncatingIfNeeded: index >> 8)
        bytes[11] = UInt8(truncatingIfNeeded: index)
        return try! AES.GCM.Nonce(data: bytes)
    }

    static func seal(_ plain: Data, key: SymmetricKey, index: UInt32, last: Bool) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, nonce: nonce(index), authenticating: Data([last ? 1 : 0]))
        var record = Data(bigEndian: UInt32(box.ciphertext.count + box.tag.count))
        record.append(box.ciphertext)
        record.append(box.tag)
        return record
    }

    /// The size of `fileSize` bytes once encrypted, with a header of `headerSize` bytes.
    static func encryptedSize(fileSize: Int64, headerSize: Int) -> Int64 {
        let chunks = (fileSize + Int64(chunkSize) - 1) / Int64(chunkSize)
        return Int64(magic.count) + Int64(headerSize + recordOverhead) + fileSize + chunks * Int64(recordOverhead)
    }

    /// Encrypts `file` into `output`, a piece at a time, so large files never sit in memory.
    static func encrypt(_ file: URL, as header: Header, key: SymmetricKey, into output: FileHandle,
                        progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let chunks = UInt32((header.size + Int64(chunkSize) - 1) / Int64(chunkSize))
        output.write(magic)
        output.write(try seal(JSONEncoder().encode(header), key: key, index: 0, last: chunks == 0))
        var index: UInt32 = 0
        while index < chunks {
            if isCancelled() { throw Failure.cancelled }
            let piece = try autoreleasepool { try input.read(upToCount: chunkSize) ?? Data() }
            guard !piece.isEmpty else { throw CocoaError(.fileReadUnknown) }
            index += 1
            output.write(try seal(piece, key: key, index: index, last: index == chunks))
            progress(Double(index) / Double(chunks))
        }
    }

    /// Decrypts a whole share file in memory (for tests and small files).
    static func decrypt(_ data: Data, key: SymmetricKey) throws -> (Header, Data) {
        guard data.count >= magic.count, data.prefix(magic.count) == magic else { throw Failure.notShareFile }
        var offset = data.startIndex + magic.count
        var records: [Data] = []
        while offset < data.endIndex {
            guard data.endIndex - offset >= 4 else { throw Failure.damaged }
            let length = Int(data[offset..<offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            offset += 4
            guard length >= 16, data.endIndex - offset >= length else { throw Failure.damaged }
            records.append(data[offset..<offset + length])
            offset += length
        }
        guard !records.isEmpty else { throw Failure.damaged }
        var plain: [Data] = []
        for (i, record) in records.enumerated() {
            let last = i == records.count - 1
            do {
                let box = try AES.GCM.SealedBox(nonce: nonce(UInt32(i)), ciphertext: record.dropLast(16), tag: record.suffix(16))
                plain.append(try AES.GCM.open(box, using: key, authenticating: Data([last ? 1 : 0])))
            } catch {
                throw Failure.damaged
            }
        }
        guard let header = try? JSONDecoder().decode(Header.self, from: plain[0]) else { throw Failure.damaged }
        let body = plain.dropFirst().reduce(into: Data()) { $0.append($1) }
        guard Int64(body.count) == header.size else { throw Failure.damaged }
        return (header, body)
    }
}

extension Data {
    init(bigEndian value: UInt32) {
        self.init([UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    init?(base64URL text: String) {
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        self.init(base64Encoded: base)
    }
}
