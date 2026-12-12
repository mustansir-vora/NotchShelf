import Foundation
import Yams

// Data formats, all on-device: one ordered tree (JSON, YAML, TOML, XML, property lists) and
// one table (CSV, TSV, JSON, JSON Lines, Markdown and HTML tables, Excel, SQL).

// MARK: - Tree

/// A parsed data document. Objects keep their key order and numbers keep their exact text,
/// so a round trip gives back what went in.
indirect enum DataValue: Equatable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([DataValue])
    case object(DataObject)

    var isScalar: Bool {
        switch self {
        case .array, .object: return false
        default: return true
        }
    }

    var isList: Bool { if case .array = self { return true } else { return false } }

    /// The value as plain text, for table cells and XML text.
    var text: String {
        switch self {
        case .null: return ""
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return n
        case .string(let s): return s
        case .array, .object: return JSONWriter.write(self, indent: nil)
        }
    }

    /// Guesses a type for text from a table or XML: numbers and true/false become typed,
    /// text like "007" stays text.
    static func typed(_ text: String) -> DataValue {
        if text == "true" { return .bool(true) }
        if text == "false" { return .bool(false) }
        if text.range(of: #"^-?(0|[1-9]\d{0,15})(\.\d+)?([eE][+-]?\d+)?$"#, options: .regularExpression) != nil {
            return .number(text)
        }
        return .string(text)
    }
}

struct DataObject: Equatable {
    private(set) var keys: [String] = []
    private var values: [String: DataValue] = [:]

    init(_ pairs: [(String, DataValue)] = []) {
        for (key, value) in pairs { self[key] = value }
    }

    subscript(key: String) -> DataValue? {
        get { values[key] }
        set {
            if let newValue {
                if values[key] == nil { keys.append(key) }
                values[key] = newValue
            } else if values.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    var pairs: [(String, DataValue)] { keys.map { ($0, values[$0]!) } }
    var count: Int { keys.count }

    func sorted() -> DataObject { DataObject(pairs.sorted { $0.0 < $1.0 }) }
}

extension DataValue {
    /// The same tree with every object's keys sorted.
    func sortingKeys() -> DataValue {
        switch self {
        case .array(let items): return .array(items.map { $0.sortingKeys() })
        case .object(let object): return .object(DataObject(object.sorted().pairs.map { ($0.0, $0.1.sortingKeys()) }))
        default: return self
        }
    }
}

/// An error with where it happened.
struct DataError: LocalizedError {
    let message: String
    var line: Int? = nil
    var column: Int? = nil

    var errorDescription: String? {
        if let line, let column { return "Line \(line), column \(column): \(message)" }
        if let line { return "Line \(line): \(message)" }
        return message
    }
}

// MARK: - JSON

/// Reads JSON, and the friendlier JSON5-style input people paste: comments, trailing commas,
/// single-quoted strings and bare keys. Errors give their line and column.
struct JSONTolerant {
    private let chars: [UInt8]
    private var index = 0

    static func parse(_ text: String) throws -> DataValue {
        var parser = JSONTolerant(chars: Array(text.utf8))
        parser.skipSpace()
        if parser.index < parser.chars.count, parser.chars[parser.index] == 0xEF { parser.index += 3 } // BOM
        let value = try parser.value()
        parser.skipSpace()
        guard parser.index >= parser.chars.count else { throw parser.error("Unexpected text after the end") }
        return value
    }

    private init(chars: [UInt8]) { self.chars = chars }

    private func error(_ message: String) -> DataError {
        var line = 1, column = 1
        for c in chars[0..<min(index, chars.count)] {
            if c == 10 { line += 1; column = 1 } else if c & 0xC0 != 0x80 { column += 1 }
        }
        return DataError(message: message, line: line, column: column)
    }

    private var current: UInt8? { index < chars.count ? chars[index] : nil }

    private mutating func skipSpace() {
        while let c = current {
            if c == 32 || c == 9 || c == 10 || c == 13 { index += 1; continue }
            if c == 47, index + 1 < chars.count {          // comments
                if chars[index + 1] == 47 {
                    while let d = current, d != 10 { _ = d; index += 1 }
                    continue
                }
                if chars[index + 1] == 42 {
                    index += 2
                    while index + 1 < chars.count, !(chars[index] == 42 && chars[index + 1] == 47) { index += 1 }
                    index += 2
                    continue
                }
            }
            break
        }
    }

    private mutating func value() throws -> DataValue {
        skipSpace()
        guard let c = current else { throw error("The text ends where a value was expected") }
        switch c {
        case 123: return try object()
        case 91: return try array()
        case 34, 39: return .string(try string())
        case 116: try literal("true"); return .bool(true)
        case 102: try literal("false"); return .bool(false)
        case 110: try literal("null"); return .null
        case 45, 43, 46, 48...57, 73, 78: return try number()
        default: throw error("Unexpected character '\(Character(UnicodeScalar(c)))'")
        }
    }

    private mutating func literal(_ word: String) throws {
        let bytes = Array(word.utf8)
        guard index + bytes.count <= chars.count, Array(chars[index..<index + bytes.count]) == bytes else {
            throw error("Expected \(word)")
        }
        index += bytes.count
    }

    private mutating func object() throws -> DataValue {
        index += 1
        var object = DataObject()
        skipSpace()
        if current == 125 { index += 1; return .object(object) }
        while true {
            skipSpace()
            if current == 125 { index += 1; return .object(object) } // trailing comma
            let key: String
            if current == 34 || current == 39 {
                key = try string()
            } else {
                // A bare key, as JSON5 allows.
                let start = index
                while let c = current, c == 95 || c == 36 || (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c >= 0x80 {
                    index += 1
                }
                guard index > start else { throw error("Expected a key in quotes") }
                key = String(decoding: chars[start..<index], as: UTF8.self)
            }
            skipSpace()
            guard current == 58 else { throw error("Expected ':' after the key \"\(key)\"") }
            index += 1
            object[key] = try value()
            skipSpace()
            if current == 44 { index += 1; continue }
            if current == 125 { index += 1; return .object(object) }
            throw error("Expected ',' or '}'")
        }
    }

    private mutating func array() throws -> DataValue {
        index += 1
        var items: [DataValue] = []
        skipSpace()
        if current == 93 { index += 1; return .array(items) }
        while true {
            skipSpace()
            if current == 93 { index += 1; return .array(items) }
            items.append(try value())
            skipSpace()
            if current == 44 { index += 1; continue }
            if current == 93 { index += 1; return .array(items) }
            throw error("Expected ',' or ']'")
        }
    }

    private mutating func string() throws -> String {
        let quote = chars[index]
        index += 1
        var bytes: [UInt8] = []
        while let c = current {
            index += 1
            if c == quote { return String(decoding: bytes, as: UTF8.self) }
            if c == 92 {
                guard let e = current else { break }
                index += 1
                switch e {
                case 34: bytes.append(34)
                case 39: bytes.append(39)
                case 92: bytes.append(92)
                case 47: bytes.append(47)
                case 98: bytes.append(8)
                case 102: bytes.append(12)
                case 110: bytes.append(10)
                case 114: bytes.append(13)
                case 116: bytes.append(9)
                case 10: break // line continuation
                case 117:
                    var scalar = try hex4()
                    if (0xD800...0xDBFF).contains(scalar), current == 92, index + 1 < chars.count, chars[index + 1] == 117 {
                        index += 2
                        let low = try hex4()
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                    }
                    bytes += Array(String(UnicodeScalar(scalar).map(Character.init) ?? "\u{FFFD}").utf8)
                default: throw error("Unknown escape \\\(Character(UnicodeScalar(e)))")
                }
            } else {
                if c == 10 { throw error("A line break inside a string must be written \\n") }
                bytes.append(c)
            }
        }
        throw error("A string isn't closed")
    }

    private mutating func hex4() throws -> UInt32 {
        guard index + 4 <= chars.count, let value = UInt32(String(decoding: chars[index..<index + 4], as: UTF8.self), radix: 16) else {
            throw error("Expected four hex digits after \\u")
        }
        index += 4
        return value
    }

    private mutating func number() throws -> DataValue {
        let start = index
        while let c = current, c == 43 || c == 45 || c == 46 || c == 101 || c == 69 || (c >= 48 && c <= 57)
                || c == 120 || c == 88 || (c >= 97 && c <= 102) || (c >= 65 && c <= 70) || c == 73 || c == 78 || c == 110 || c == 105 || c == 116 || c == 121 {
            index += 1
        }
        var text = String(decoding: chars[start..<index], as: UTF8.self)
        if text.hasPrefix("+") { text.removeFirst() }
        if text.hasPrefix(".") { text = "0" + text }
        if text.hasSuffix(".") { text += "0" }
        if let hex = text.lowercased().hasPrefix("0x") ? Int(text.dropFirst(2), radix: 16) : nil { return .number(String(hex)) }
        if ["Infinity", "-Infinity", "NaN"].contains(text) { return .string(text) }
        guard Double(text) != nil else { index = start; throw error("\"\(text)\" isn't a number") }
        return .number(text)
    }
}

enum JSONWriter {
    /// Writes JSON; a nil indent writes it on one line with no spaces.
    static func write(_ value: DataValue, indent: String? = "  ") -> String {
        var out = ""
        write(value, indent: indent, level: 0, into: &out)
        return out
    }

    private static func write(_ value: DataValue, indent: String?, level: Int, into out: inout String) {
        switch value {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n): out += n
        case .string(let s): out += quote(s)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "["
            for (i, item) in items.enumerated() {
                if i > 0 { out += "," }
                newline(indent, level + 1, &out)
                write(item, indent: indent, level: level + 1, into: &out)
            }
            newline(indent, level, &out)
            out += "]"
        case .object(let object):
            if object.count == 0 { out += "{}"; return }
            out += "{"
            for (i, (key, item)) in object.pairs.enumerated() {
                if i > 0 { out += "," }
                newline(indent, level + 1, &out)
                out += quote(key) + (indent == nil ? ":" : ": ")
                write(item, indent: indent, level: level + 1, into: &out)
            }
            newline(indent, level, &out)
            out += "}"
        }
    }

    private static func newline(_ indent: String?, _ level: Int, _ out: inout String) {
        guard let indent else { return }
        out += "\n" + String(repeating: indent, count: level)
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 || scalar.value == 0x2028 || scalar.value == 0x2029 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

// MARK: - YAML

enum YAMLFormat {
    static func parse(_ text: String) throws -> DataValue {
        do {
            guard let node = try Yams.compose(yaml: text) else { return .null }
            return value(node)
        } catch let error as YamlError {
            // Yams says "2:5: error: parser: did not find expected ',' or ']'"; keep the place and the reason.
            let first = "\(error)".components(separatedBy: "\n").first ?? ""
            let parts = first.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 5, let line = Int(parts[0]), let column = Int(parts[1]) {
                throw DataError(message: "This isn't valid YAML (\(parts[4]))", line: line, column: column)
            }
            throw DataError(message: "This isn't valid YAML")
        }
    }

    private static func value(_ node: Node) -> DataValue {
        switch node {
        case .scalar(let scalar):
            switch Resolver.default.resolveTag(of: node) {
            case .null: return .null
            case .bool: return .bool(["true", "yes", "on", "y"].contains(scalar.string.lowercased()))
            case .int:
                if let int = Int(scalar.string.replacingOccurrences(of: "_", with: "")) { return .number(String(int)) }
                return .number(scalar.string)
            case .float:
                let cleaned = scalar.string.replacingOccurrences(of: "_", with: "")
                if let double = Double(cleaned), double.isFinite { return .number(cleaned.hasPrefix(".") ? "0" + cleaned : cleaned) }
                return .string(scalar.string)
            default: return .string(scalar.string)
            }
        case .mapping(let mapping):
            var object = DataObject()
            for pair in mapping { object[pair.key.string ?? "\(pair.key)"] = value(pair.value) }
            return .object(object)
        case .sequence(let sequence):
            return .array(sequence.map(value))
        case .alias:
            return .null
        }
    }

    static func write(_ value: DataValue) throws -> String {
        try Yams.serialize(node: node(value), indent: 2, width: -1, allowUnicode: true)
    }

    private static func node(_ value: DataValue) -> Node {
        switch value {
        case .null: return Node("null", Tag(.null), .plain)
        case .bool(let b): return Node(b ? "true" : "false", Tag(.bool), .plain)
        case .number(let n): return Node(n, Tag(.int), .plain)
        case .string(let s):
            if s.contains("\n") { return Node(s, Tag(.str), .literal) }
            // Quote text that YAML would otherwise read as something else ("true", "1.0", "").
            let plain = Node(s, Tag(.implicit), .plain)
            let style: Node.Scalar.Style = Resolver.default.resolveTag(of: plain) == .str && !needsQuotes(s) ? .plain : .doubleQuoted
            return Node(s, Tag(.str), style)
        case .array(let items): return Node(items.map(node))
        case .object(let object): return Node(object.pairs.map { (Node($0.0, Tag(.str), needsQuotes($0.0) ? .doubleQuoted : .plain), node($0.1)) })
        }
    }

    private static func needsQuotes(_ s: String) -> Bool {
        if s.isEmpty { return true }
        if let first = s.first, "-?:,[]{}#&*!|>'\"%@`~ ".contains(first) { return true }
        if s.hasSuffix(" ") || s.contains(": ") || s.contains(" #") { return true }
        return ["yes", "no", "on", "off", "y", "n", "~"].contains(s.lowercased())
    }
}

// MARK: - TOML

enum TOMLFormat {
    static func parse(_ text: String) throws -> DataValue {
        var parser = TOMLParser(text: text)
        return .object(try parser.parse())
    }

    /// Writes TOML. The top level must be a table (an object); a list at the top becomes a list
    /// of tables called "items".
    static func write(_ value: DataValue) throws -> String {
        if case .array = value { return try write(.object(DataObject([("items", value)]))) }
        guard case .object(let root) = value else {
            throw DataError(message: "TOML needs a table at the top, such as {\"key\": …}")
        }
        var out = ""
        writeTable(root, path: [], into: &out)
        return out.trimmingCharacters(in: .newlines) + "\n"
    }

    private static func isTable(_ v: DataValue) -> Bool { if case .object = v { return true } else { return false } }
    private static func isTableArray(_ v: DataValue) -> Bool {
        if case .array(let items) = v, !items.isEmpty, items.allSatisfy(isTable) { return true }
        return false
    }

    private static func writeTable(_ table: DataObject, path: [String], into out: inout String) {
        // Plain keys first, then sub-tables, then arrays of tables, as TOML requires.
        for (key, value) in table.pairs where !isTable(value) && !isTableArray(value) {
            if case .null = value { continue }
            out += "\(bareKey(key)) = \(inline(value))\n"
        }
        for (key, value) in table.pairs {
            if case .object(let sub) = value {
                let subPath = path + [key]
                let hasPlain = sub.pairs.contains { !isTable($0.1) && !isTableArray($0.1) }
                if hasPlain || sub.count == 0 { out += "\n[\(subPath.map(bareKey).joined(separator: "."))]\n" }
                writeTable(sub, path: subPath, into: &out)
            } else if case .array(let items) = value, isTableArray(value) {
                for item in items {
                    guard case .object(let sub) = item else { continue }
                    out += "\n[[\((path + [key]).map(bareKey).joined(separator: "."))]]\n"
                    writeTable(sub, path: path + [key], into: &out)
                }
            }
        }
    }

    private static func bareKey(_ key: String) -> String {
        key.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil ? key : JSONWriter.quote(key)
    }

    private static func inline(_ value: DataValue) -> String {
        switch value {
        case .null: return "\"\""
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return n
        case .string(let s):
            if s.range(of: #"^\d{4}-\d\d-\d\d([T ]\d\d:\d\d(:\d\d(\.\d+)?)?(Z|[+-]\d\d:\d\d)?)?$"#, options: .regularExpression) != nil { return s }
            return JSONWriter.quote(s)
        case .array(let items): return "[" + items.map(inline).joined(separator: ", ") + "]"
        case .object(let object): return "{ " + object.pairs.map { "\(bareKey($0.0)) = \(inline($0.1))" }.joined(separator: ", ") + " }"
        }
    }
}

private struct TOMLParser {
    let lines: [Substring]
    var lineIndex = 0
    var root = DataObject()
    var currentPath: [String] = []

    init(text: String) { lines = text.split(separator: "\n", omittingEmptySubsequences: false) }

    mutating func parse() throws -> DataObject {
        while lineIndex < lines.count {
            var line = String(lines[lineIndex]).trimmingCharacters(in: .whitespaces)
            lineIndex += 1
            line = stripComment(line)
            if line.isEmpty { continue }
            if line.hasPrefix("[[") {
                guard line.hasSuffix("]]") else { throw err("An array of tables needs ]] at the end") }
                let path = try keyPath(String(line.dropFirst(2).dropLast(2)))
                try appendTable(at: path)
                currentPath = path + ["#last"]
            } else if line.hasPrefix("[") {
                guard line.hasSuffix("]") else { throw err("A table needs ] at the end") }
                let path = try keyPath(String(line.dropFirst().dropLast()))
                try ensureTable(at: path)
                currentPath = path
            } else {
                guard let eq = findEquals(line) else { throw err("Expected key = value") }
                let keys = try keyPath(String(line[..<eq]))
                var rest = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                // Multi-line strings and arrays carry on to later lines.
                while needsMore(rest), lineIndex < lines.count {
                    rest += "\n" + String(lines[lineIndex])
                    lineIndex += 1
                }
                var scanner = TOMLValueScanner(text: rest)
                let value = try scanner.value()
                try set(value, at: currentPath + keys)
            }
        }
        return root
    }

    func err(_ message: String) -> DataError { DataError(message: message, line: lineIndex) }

    func stripComment(_ line: String) -> String {
        var inString: Character?
        var previous: Character = " "
        for (offset, c) in line.enumerated() {
            if let q = inString {
                if c == q && previous != "\\" { inString = nil }
            } else if c == "\"" || c == "'" {
                inString = c
            } else if c == "#" {
                return String(line.prefix(offset)).trimmingCharacters(in: .whitespaces)
            }
            previous = c
        }
        return line
    }

    func findEquals(_ line: String) -> String.Index? {
        var inString: Character?
        for i in line.indices {
            let c = line[i]
            if let q = inString { if c == q { inString = nil } } else if c == "\"" || c == "'" { inString = c } else if c == "=" { return i }
        }
        return nil
    }

    func needsMore(_ text: String) -> Bool {
        if text.hasPrefix("\"\"\"") { return text.components(separatedBy: "\"\"\"").count < 3 }
        if text.hasPrefix("'''") { return text.components(separatedBy: "'''").count < 3 }
        if text.hasPrefix("[") {
            var depth = 0
            var inString: Character?
            for c in text {
                if let q = inString { if c == q { inString = nil } ; continue }
                if c == "\"" || c == "'" { inString = c } else if c == "[" { depth += 1 } else if c == "]" { depth -= 1 } else if c == "#" { break }
            }
            return depth > 0
        }
        return false
    }

    func keyPath(_ text: String) throws -> [String] {
        var keys: [String] = []
        var current = ""
        var inString: Character?
        for c in text {
            if let q = inString {
                if c == q { inString = nil } else { current.append(c) }
            } else if c == "\"" || c == "'" {
                inString = c
            } else if c == "." {
                keys.append(current.trimmingCharacters(in: .whitespaces)); current = ""
            } else {
                current.append(c)
            }
        }
        keys.append(current.trimmingCharacters(in: .whitespaces))
        guard !keys.contains(where: \.isEmpty) else { throw err("A key is empty") }
        return keys
    }

    mutating func set(_ value: DataValue, at path: [String]) throws {
        root = try Self.setting(value, at: path[...], in: root)
    }

    mutating func ensureTable(at path: [String]) throws {
        root = try Self.ensuring(at: path[...], in: root)
    }

    mutating func appendTable(at path: [String]) throws {
        root = try Self.appending(at: path[...], in: root)
    }

    /// "#last" in a path means the newest table of an array of tables.
    static func setting(_ value: DataValue, at path: ArraySlice<String>, in table: DataObject) throws -> DataObject {
        var table = table
        guard let key = path.first else { return table }
        if path.count == 1 {
            table[key] = value
            return table
        }
        // A key under an array of tables belongs to its newest table, written "#last" or not.
        if case .array(var items)? = table[key], case .object(let last)? = items.last {
            let rest = path.dropFirst().first == "#last" ? path.dropFirst(2) : path.dropFirst()
            items[items.count - 1] = .object(try setting(value, at: rest, in: last))
            table[key] = .array(items)
            return table
        }
        let child: DataObject
        if case .object(let existing)? = table[key] { child = existing } else { child = DataObject() }
        table[key] = .object(try setting(value, at: path.dropFirst(), in: child))
        return table
    }

    static func ensuring(at path: ArraySlice<String>, in table: DataObject) throws -> DataObject {
        var table = table
        guard let key = path.first else { return table }
        if path.dropFirst().first == "#last", case .array(var items)? = table[key], case .object(let last)? = items.last {
            items[items.count - 1] = .object(try ensuring(at: path.dropFirst(2), in: last))
            table[key] = .array(items)
            return table
        }
        if case .array(var items)? = table[key], case .object(let last)? = items.last {
            items[items.count - 1] = .object(try ensuring(at: path.dropFirst(), in: last))
            table[key] = .array(items)
            return table
        }
        let child: DataObject
        if case .object(let existing)? = table[key] { child = existing } else { child = DataObject() }
        table[key] = .object(try ensuring(at: path.dropFirst(), in: child))
        return table
    }

    static func appending(at path: ArraySlice<String>, in table: DataObject) throws -> DataObject {
        var table = table
        guard let key = path.first else { return table }
        if path.count == 1 {
            var items: [DataValue] = []
            if case .array(let existing)? = table[key] { items = existing }
            items.append(.object(DataObject()))
            table[key] = .array(items)
            return table
        }
        if case .array(var items)? = table[key], case .object(let last)? = items.last {
            items[items.count - 1] = .object(try appending(at: path.dropFirst(), in: last))
            table[key] = .array(items)
            return table
        }
        let child: DataObject
        if case .object(let existing)? = table[key] { child = existing } else { child = DataObject() }
        table[key] = .object(try appending(at: path.dropFirst(), in: child))
        return table
    }
}

private struct TOMLValueScanner {
    let chars: [Character]
    var index = 0
    init(text: String) { chars = Array(text) }

    var current: Character? { index < chars.count ? chars[index] : nil }

    mutating func skip() {
        while let c = current {
            if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "," { index += 1 }
            else if c == "#" { while let d = current, d != "\n" { _ = d; index += 1 } }
            else { break }
        }
    }

    mutating func value() throws -> DataValue {
        while current == " " || current == "\t" { index += 1 }
        guard let c = current else { throw DataError(message: "A value is missing") }
        if c == "\"" || c == "'" { return .string(try string()) }
        if c == "[" {
            index += 1
            var items: [DataValue] = []
            while true {
                skip()
                if current == "]" { index += 1; return .array(items) }
                guard current != nil else { throw DataError(message: "An array isn't closed") }
                items.append(try value())
            }
        }
        if c == "{" {
            index += 1
            var object = DataObject()
            while true {
                skip()
                if current == "}" { index += 1; return .object(object) }
                var key = ""
                if current == "\"" || current == "'" { key = try string() } else {
                    while let k = current, k != "=" && k != " " { key.append(k); index += 1 }
                }
                while current == " " { index += 1 }
                guard current == "=" else { throw DataError(message: "Expected = in an inline table") }
                index += 1
                object[key] = try value()
            }
        }
        var word = ""
        while let w = current, !(",]}\n#".contains(w)) { word.append(w); index += 1 }
        word = word.trimmingCharacters(in: .whitespaces)
        if word == "true" { return .bool(true) }
        if word == "false" { return .bool(false) }
        let number = word.replacingOccurrences(of: "_", with: "")
        if number.hasPrefix("0x"), let v = Int(number.dropFirst(2), radix: 16) { return .number(String(v)) }
        if number.hasPrefix("0o"), let v = Int(number.dropFirst(2), radix: 8) { return .number(String(v)) }
        if number.hasPrefix("0b"), let v = Int(number.dropFirst(2), radix: 2) { return .number(String(v)) }
        if Double(number) != nil, number.range(of: #"^[+-]?[\d.eE+-]+$"#, options: .regularExpression) != nil {
            return .number(number.hasPrefix("+") ? String(number.dropFirst()) : number)
        }
        if ["inf", "+inf", "-inf", "nan", "+nan", "-nan"].contains(word) { return .string(word) }
        // Dates and times stay as their text.
        if word.range(of: #"^\d{4}-\d\d-\d\d|^\d\d:\d\d"#, options: .regularExpression) != nil { return .string(word) }
        throw DataError(message: "\"\(word)\" isn't a TOML value")
    }

    mutating func string() throws -> String {
        let quote = chars[index]
        let triple = index + 2 < chars.count && chars[index + 1] == quote && chars[index + 2] == quote
        index += triple ? 3 : 1
        if triple, current == "\n" { index += 1 }
        var out = ""
        while let c = current {
            if c == quote {
                if !triple { index += 1; return out }
                if index + 2 < chars.count, chars[index + 1] == quote, chars[index + 2] == quote { index += 3; return out }
            }
            if c == "\\" && quote == "\"" {
                index += 1
                guard let e = current else { break }
                switch e {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "u", "U":
                    let count = e == "u" ? 4 : 8
                    let hex = String(chars[(index + 1)..<min(chars.count, index + 1 + count)])
                    if let v = UInt32(hex, radix: 16), let s = UnicodeScalar(v) { out.unicodeScalars.append(s) }
                    index += count
                case "\n":
                    while let w = chars[safe: index + 1], w == " " || w == "\n" || w == "\t" { _ = w; index += 1 }
                default: out.append(e)
                }
                index += 1
                continue
            }
            out.append(c)
            index += 1
        }
        throw DataError(message: "A string isn't closed")
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - XML

/// XML as a tree: an element becomes an object whose attributes are "@name", whose text is
/// "#text", and whose repeated children become arrays.
enum XMLFormat {
    static func parse(_ text: String) throws -> DataValue {
        let document: XMLDocument
        do {
            document = try XMLDocument(xmlString: text, options: [.nodePreserveCDATA])
        } catch {
            let ns = error as NSError
            let line = ns.userInfo["NSXMLParserErrorLineNumber"] as? Int
            throw DataError(message: "This isn't valid XML", line: line)
        }
        guard let root = document.rootElement() else { return .null }
        return .object(DataObject([(root.name ?? "root", element(root))]))
    }

    private static func element(_ element: XMLElement) -> DataValue {
        var object = DataObject()
        for attribute in element.attributes ?? [] {
            object["@" + (attribute.name ?? "")] = .typedScalar(attribute.stringValue ?? "")
        }
        var text = ""
        for child in element.children ?? [] {
            switch child.kind {
            case .element:
                guard let child = child as? XMLElement, let name = child.name else { continue }
                let value = self.element(child)
                if case .array(var items)? = object[name] {
                    items.append(value)
                    object[name] = .array(items)
                } else if let existing = object[name] {
                    object[name] = .array([existing, value])
                } else {
                    object[name] = value
                }
            case .text:
                text += child.stringValue ?? ""
            default:
                break
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if object.count == 0 { return trimmed.isEmpty ? .null : .typedScalar(trimmed) }
        if !trimmed.isEmpty { object["#text"] = .typedScalar(trimmed) }
        return .object(object)
    }

    static func write(_ value: DataValue) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        // XML has exactly one root element. A list becomes <root> holding an <item> for each
        // entry; an object whose only key holds a list keeps that key inside <root>.
        if case .object(let root) = value, root.count == 1, let (name, inner) = root.pairs.first, !inner.isList {
            write(name: name, inner, level: 0, into: &out)
        } else if case .array(let items) = value {
            out += "<root>\n"
            for item in items { write(name: "item", item, level: 1, into: &out) }
            out += "</root>\n"
        } else {
            write(name: "root", value, level: 0, into: &out)
        }
        return out
    }

    private static func write(name: String, _ value: DataValue, level: Int, into out: inout String) {
        let pad = String(repeating: "  ", count: level)
        let tag = safeName(name)
        switch value {
        case .array(let items):
            for item in items { write(name: name, item, level: level, into: &out) }
        case .object(let object):
            let attributes = object.pairs.filter { $0.0.hasPrefix("@") && $0.1.isScalar }
                .map { " \(safeName(String($0.0.dropFirst())))=\"\(escape($0.1.text, attribute: true))\"" }.joined()
            let children = object.pairs.filter { !$0.0.hasPrefix("@") && $0.0 != "#text" }
            let text = object["#text"]?.text
            if children.isEmpty {
                if let text { out += "\(pad)<\(tag)\(attributes)>\(escape(text))</\(tag)>\n" } else { out += "\(pad)<\(tag)\(attributes)/>\n" }
            } else {
                out += "\(pad)<\(tag)\(attributes)>\n"
                if let text { out += "\(pad)  \(escape(text))\n" }
                for (key, child) in children { write(name: key, child, level: level + 1, into: &out) }
                out += "\(pad)</\(tag)>\n"
            }
        case .null:
            out += "\(pad)<\(tag)/>\n"
        default:
            out += "\(pad)<\(tag)>\(escape(value.text))</\(tag)>\n"
        }
    }

    private static func safeName(_ name: String) -> String {
        var cleaned = name.replacingOccurrences(of: #"[^A-Za-z0-9_.:-]"#, with: "_", options: .regularExpression)
        if cleaned.isEmpty || cleaned.first!.isNumber || cleaned.first == "-" || cleaned.first == "." { cleaned = "_" + cleaned }
        return cleaned
    }

    static func escape(_ s: String, attribute: Bool = false) -> String {
        var out = s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        if attribute { out = out.replacingOccurrences(of: "\"", with: "&quot;") }
        return out
    }
}

extension DataValue {
    /// Typed like a table cell, but empty text stays empty text.
    static func typedScalar(_ text: String) -> DataValue { text.isEmpty ? .string("") : typed(text) }
}

// MARK: - Property lists

enum PlistFormat {
    static func parse(_ data: Data) throws -> DataValue {
        // XML property lists are read in order; binary ones through Foundation, keys sorted.
        if let text = String(data: data, encoding: .utf8), text.contains("<plist"),
           let document = try? XMLDocument(xmlString: text, options: []),
           let root = document.rootElement()?.children?.first(where: { $0.kind == .element }) as? XMLElement {
            return value(root)
        }
        do {
            let object = try PropertyListSerialization.propertyList(from: data, format: nil)
            return value(any: object)
        } catch {
            throw DataError(message: "This isn't a property list")
        }
    }

    private static func value(_ element: XMLElement) -> DataValue {
        let elements = (element.children ?? []).compactMap { $0 as? XMLElement }
        switch element.name {
        case "dict":
            var object = DataObject()
            var key: String?
            for child in elements {
                if child.name == "key" { key = child.stringValue } else if let k = key { object[k] = value(child); key = nil }
            }
            return .object(object)
        case "array": return .array(elements.map(value))
        case "true": return .bool(true)
        case "false": return .bool(false)
        case "integer", "real": return .number(element.stringValue ?? "0")
        case "data": return .string((element.stringValue ?? "").components(separatedBy: .whitespacesAndNewlines).joined())
        default: return .string(element.stringValue ?? "")
        }
    }

    static func value(any: Any) -> DataValue {
        switch any {
        case let d as [String: Any]: return .object(DataObject(d.keys.sorted().map { ($0, value(any: d[$0]!)) }))
        case let a as [Any]: return .array(a.map { value(any: $0) })
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.stringValue)
        case let s as String: return .string(s)
        case let date as Date: return .string(ISO8601DateFormatter().string(from: date))
        case let data as Data: return .string(data.base64EncodedString())
        default: return .null
        }
    }

    static func toAny(_ value: DataValue) -> Any {
        switch value {
        case .null: return ""
        case .bool(let b): return b
        case .number(let n):
            if let i = Int(n) { return i }
            return Double(n) ?? 0
        case .string(let s): return s
        case .array(let items): return items.map(toAny)
        // Property lists have no null: such keys are left out.
        case .object(let object): return Dictionary(uniqueKeysWithValues: object.pairs.filter { $0.1 != .null }.map { ($0.0, toAny($0.1)) })
        }
    }

    /// An XML property list, keeping key order.
    static func writeXML(_ value: DataValue) -> String {
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">

        """
        write(value, level: 0, into: &out)
        return out + "</plist>\n"
    }

    private static func write(_ value: DataValue, level: Int, into out: inout String) {
        let pad = String(repeating: "\t", count: level)
        switch value {
        case .null: out += "\(pad)<string></string>\n"
        case .bool(let b): out += "\(pad)<\(b ? "true" : "false")/>\n"
        case .number(let n): out += Int(n) != nil ? "\(pad)<integer>\(n)</integer>\n" : "\(pad)<real>\(n)</real>\n"
        case .string(let s): out += "\(pad)<string>\(XMLFormat.escape(s))</string>\n"
        case .array(let items):
            out += "\(pad)<array>\n"
            items.forEach { write($0, level: level + 1, into: &out) }
            out += "\(pad)</array>\n"
        case .object(let object):
            out += "\(pad)<dict>\n"
            for (key, item) in object.pairs where item != .null {
                out += "\(pad)\t<key>\(XMLFormat.escape(key))</key>\n"
                write(item, level: level + 1, into: &out)
            }
            out += "\(pad)</dict>\n"
        }
    }

    static func writeBinary(_ value: DataValue) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: toAny(value), format: .binary, options: 0)
    }
}

// MARK: - Tables

struct DataTable: Equatable {
    var header: [String]
    var rows: [[String]]

    var width: Int { max(header.count, rows.map(\.count).max() ?? 0) }

    /// Rows padded to the same width.
    var paddedRows: [[String]] { rows.map { $0 + Array(repeating: "", count: max(0, width - $0.count)) } }
    var paddedHeader: [String] {
        header + (header.count < width ? (header.count..<width).map { "Column \($0 + 1)" } : [])
    }
}

enum CSV {
    static func parse(_ text: String, delimiter: Character? = nil) -> [[String]] {
        var text = text
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let delimiter = delimiter ?? detectDelimiter(text) ?? ","
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var pending: Character? = nil
        func nextChar() -> Character? {
            if let p = pending { pending = nil; return p }
            return iterator.next()
        }
        var atFieldStart = true
        while let c = nextChar() {
            if inQuotes {
                if c == "\"" {
                    if let n = nextChar() {
                        if n == "\"" { field.append("\"") } else { inQuotes = false; pending = n }
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(c)
                }
                continue
            }
            if c == "\"" && atFieldStart {
                inQuotes = true
                atFieldStart = false
            } else if c == delimiter {
                row.append(field); field = ""; atFieldStart = true
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); field = ""
                rows.append(row); row = []
                atFieldStart = true
            } else {
                field.append(c)
                atFieldStart = false
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    static func detectDelimiter(_ text: String) -> Character? {
        let lines = text.split(whereSeparator: \.isNewline).prefix(10).map(String.init)
        guard !lines.isEmpty else { return nil }
        var best: (Character, Int)?
        for candidate in [",", "\t", ";", "|"] as [Character] {
            let counts = lines.map { line -> Int in
                var count = 0, inQuotes = false
                for c in line { if c == "\"" { inQuotes.toggle() } else if c == candidate && !inQuotes { count += 1 } }
                return count
            }
            guard let first = counts.first, first > 0 else { continue }
            let consistent = counts.filter { $0 == first }.count
            if consistent * 10 >= counts.count * 8, best == nil || first * consistent > best!.1 { best = (candidate, first * consistent) }
        }
        return best?.0
    }

    static func looksTabular(_ text: String, delimiter: Character) -> Bool {
        let rows = parse(String(text.prefix(4000)), delimiter: delimiter)
        guard rows.count >= 2, let width = rows.first?.count, width >= 2 else { return false }
        return rows.dropLast().allSatisfy { $0.count == width }
    }

    static func write(_ table: DataTable, delimiter: Character = ",") -> String {
        ([table.paddedHeader] + table.paddedRows).map { row in
            row.map { field($0, delimiter: delimiter) }.joined(separator: String(delimiter))
        }.joined(separator: "\n") + "\n"
    }

    private static func field(_ value: String, delimiter: Character) -> String {
        if value.contains(delimiter) || value.contains("\"") || value.contains("\n") || value.contains("\r")
            || value.hasPrefix(" ") || value.hasSuffix(" ") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}

enum TableFormat {
    /// A table from CSV or TSV text, the first row taken as the header.
    static func fromDelimited(_ text: String, delimiter: Character? = nil) -> DataTable {
        var rows = CSV.parse(text, delimiter: delimiter)
        while let last = rows.last, last.allSatisfy(\.isEmpty) { rows.removeLast() }
        guard let header = rows.first else { return DataTable(header: [], rows: []) }
        return DataTable(header: header, rows: Array(rows.dropFirst()))
    }

    /// A table from a tree: an array of objects (columns are every key, in first-seen order), an
    /// array of arrays (first row is the header), or an object of objects.
    static func fromTree(_ value: DataValue) throws -> DataTable {
        var value = value
        // Unwrap {"items": [...]}-style wrappers.
        if case .object(let object) = value, object.count == 1, case .array = object.pairs[0].1 { value = object.pairs[0].1 }
        switch value {
        case .array(let items):
            if items.allSatisfy({ if case .object = $0 { return true } else { return false } }) {
                var header: [String] = []
                var seen = Set<String>()
                for case .object(let object) in items {
                    for key in object.keys where !seen.contains(key) { seen.insert(key); header.append(key) }
                }
                let rows = items.map { item -> [String] in
                    guard case .object(let object) = item else { return [] }
                    return header.map { object[$0]?.text ?? "" }
                }
                return DataTable(header: header, rows: rows)
            }
            if items.allSatisfy({ if case .array = $0 { return true } else { return false } }) {
                let rows = items.map { item -> [String] in
                    guard case .array(let cells) = item else { return [] }
                    return cells.map(\.text)
                }
                return DataTable(header: rows.first ?? [], rows: Array(rows.dropFirst()))
            }
            return DataTable(header: ["value"], rows: items.map { [$0.text] })
        case .object(let object):
            if object.pairs.allSatisfy({ if case .object = $0.1 { return true } else { return false } }) {
                var header = ["key"]
                var seen = Set(header)
                for case (_, .object(let inner)) in object.pairs {
                    for key in inner.keys where !seen.contains(key) { seen.insert(key); header.append(key) }
                }
                let rows = object.pairs.map { key, item -> [String] in
                    guard case .object(let inner) = item else { return [key] }
                    return [key] + header.dropFirst().map { inner[$0]?.text ?? "" }
                }
                return DataTable(header: header, rows: rows)
            }
            return DataTable(header: ["key", "value"], rows: object.pairs.map { [$0.0, $0.1.text] })
        default:
            throw DataError(message: "This data isn't a list of records, so it can't become a table")
        }
    }

    static func toTree(_ table: DataTable) -> DataValue {
        let header = table.paddedHeader
        return .array(table.paddedRows.map { row in
            .object(DataObject(zip(header, row).map { ($0, DataValue.typedScalar($1)) }))
        })
    }

    static func jsonLines(_ table: DataTable) -> String {
        guard case .array(let items) = toTree(table) else { return "" }
        return items.map { JSONWriter.write($0, indent: nil) }.joined(separator: "\n") + "\n"
    }

    static func fromJSONLines(_ text: String) throws -> DataValue {
        var items: [DataValue] = []
        for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            do { items.append(try JSONTolerant.parse(trimmed)) } catch let error as DataError {
                throw DataError(message: error.message, line: number + 1, column: error.column)
            }
        }
        return .array(items)
    }

    static func markdown(_ table: DataTable) -> String {
        func cell(_ s: String) -> String {
            s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>")
        }
        let header = table.paddedHeader
        let numeric = (0..<table.width).map { column in
            !table.rows.isEmpty && table.paddedRows.allSatisfy { row in
                row[column].isEmpty || Double(row[column].replacingOccurrences(of: ",", with: "")) != nil
            }
        }
        var out = "| " + header.map(cell).joined(separator: " | ") + " |\n"
        out += "|" + numeric.map { $0 ? " ---: " : " --- " }.joined(separator: "|") + "|\n"
        for row in table.paddedRows { out += "| " + row.map(cell).joined(separator: " | ") + " |\n" }
        return out
    }

    static func fromMarkdown(_ text: String) throws -> DataTable {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("|") }
        guard lines.count >= 2 else { throw DataError(message: "No Markdown table found") }
        func cells(_ line: String) -> [String] {
            var inner = line
            if inner.hasPrefix("|") { inner.removeFirst() }
            if inner.hasSuffix("|") { inner.removeLast() }
            var cells: [String] = [], current = "", escaped = false
            for c in inner {
                if escaped { current.append(c); escaped = false } else if c == "\\" { escaped = true } else if c == "|" { cells.append(current); current = "" } else { current.append(c) }
            }
            cells.append(current)
            return cells.map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "<br>", with: "\n") }
        }
        let rows = lines.filter { $0.range(of: #"^\|[\s:|-]+\|?$"#, options: .regularExpression) == nil }.map(cells)
        return DataTable(header: rows.first ?? [], rows: Array(rows.dropFirst()))
    }

    static func html(_ table: DataTable) -> String {
        var out = "<table>\n  <thead>\n    <tr>"
        out += table.paddedHeader.map { "<th>\(XMLFormat.escape($0))</th>" }.joined()
        out += "</tr>\n  </thead>\n  <tbody>\n"
        for row in table.paddedRows {
            out += "    <tr>" + row.map { "<td>\(XMLFormat.escape($0).replacingOccurrences(of: "\n", with: "<br>"))</td>" }.joined() + "</tr>\n"
        }
        return out + "  </tbody>\n</table>\n"
    }

    /// Tables found in HTML.
    static func fromHTML(_ html: String) throws -> [DataTable] {
        guard let document = try? XMLDocument(xmlString: html, options: [.documentTidyHTML]) else {
            throw DataError(message: "This HTML couldn't be read")
        }
        let tables = (try? document.nodes(forXPath: "//table")) ?? []
        return tables.compactMap { table -> DataTable? in
            let rows = ((try? table.nodes(forXPath: ".//tr")) ?? []).map { row in
                ((try? row.nodes(forXPath: "./th|./td")) ?? []).map {
                    ($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            guard let header = rows.first else { return nil }
            return DataTable(header: header, rows: Array(rows.dropFirst()))
        }
    }

    static func sql(_ table: DataTable, name: String) -> String {
        func ident(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let columns = table.paddedHeader.map(ident).joined(separator: ", ")
        let tableName = ident(name)
        let types = (0..<table.width).map { column -> String in
            let values = table.paddedRows.map { $0[column] }.filter { !$0.isEmpty }
            if !values.isEmpty, values.allSatisfy({ Int($0) != nil }) { return "INTEGER" }
            if !values.isEmpty, values.allSatisfy({ Double($0) != nil }) { return "REAL" }
            return "TEXT"
        }
        var out = "CREATE TABLE IF NOT EXISTS \(tableName) (\n"
        out += zip(table.paddedHeader, types).map { "  \(ident($0)) \($1)" }.joined(separator: ",\n") + "\n);\n\n"
        for row in table.paddedRows {
            let values = zip(row, types).map { value, type -> String in
                if value.isEmpty { return "NULL" }
                if type != "TEXT" { return value }
                return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
            }
            out += "INSERT INTO \(tableName) (\(columns)) VALUES (\(values.joined(separator: ", ")));\n"
        }
        return out
    }
}

// MARK: - Excel

/// Reads and writes .xlsx files directly (they're zipped XML): values, not formatting.
enum XLSX {
    struct Sheet { var name: String; var table: DataTable }

    static func read(_ url: URL) async throws -> [Sheet] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xlsx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try await ProcessRunner.check("/usr/bin/ditto", ["-x", "-k", url.path, folder.path], failure: "This workbook couldn't be opened")
        func xml(_ path: String) -> XMLDocument? {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(path)) else { return nil }
            return try? XMLDocument(data: data, options: [])
        }
        guard let workbook = xml("xl/workbook.xml") else { throw ConvertError.unreadable(url.lastPathComponent) }
        var targets: [String: String] = [:]
        if let rels = xml("xl/_rels/workbook.xml.rels") {
            for node in (try? rels.nodes(forXPath: "//*[local-name()='Relationship']")) ?? [] {
                guard let element = node as? XMLElement, let id = element.attribute(forName: "Id")?.stringValue,
                      let target = element.attribute(forName: "Target")?.stringValue else { continue }
                targets[id] = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            }
        }
        var shared: [String] = []
        if let strings = xml("xl/sharedStrings.xml") {
            for node in (try? strings.nodes(forXPath: "//*[local-name()='si']")) ?? [] {
                let texts = (try? node.nodes(forXPath: ".//*[local-name()='t']")) ?? []
                shared.append(texts.map { $0.stringValue ?? "" }.joined())
            }
        }
        var sheets: [Sheet] = []
        for node in (try? workbook.nodes(forXPath: "//*[local-name()='sheet']")) ?? [] {
            guard let element = node as? XMLElement else { continue }
            let name = element.attribute(forName: "name")?.stringValue ?? "Sheet\(sheets.count + 1)"
            let rid = element.attributes?.first { $0.localName == "id" }?.stringValue ?? ""
            let path = targets[rid] ?? "xl/worksheets/sheet\(sheets.count + 1).xml"
            guard let sheet = xml(path) else { continue }
            var grid: [[String]] = []
            for rowNode in (try? sheet.nodes(forXPath: "//*[local-name()='row']")) ?? [] {
                var row: [String] = []
                for cellNode in (try? rowNode.nodes(forXPath: "./*[local-name()='c']")) ?? [] {
                    guard let cell = cellNode as? XMLElement else { continue }
                    let reference = cell.attribute(forName: "r")?.stringValue ?? ""
                    let column = columnIndex(reference) ?? row.count
                    while row.count < column { row.append("") }
                    let type = cell.attribute(forName: "t")?.stringValue
                    let raw = (try? cell.nodes(forXPath: "./*[local-name()='v']"))?.first?.stringValue ?? ""
                    var value: String
                    switch type {
                    case "s": value = Int(raw).flatMap { shared[safe: $0] } ?? ""
                    case "inlineStr": value = ((try? cell.nodes(forXPath: ".//*[local-name()='t']")) ?? []).map { $0.stringValue ?? "" }.joined()
                    case "b": value = raw == "1" ? "true" : "false"
                    default: value = raw
                    }
                    if type == nil, let number = Double(value), value.contains("E") || value.contains("e") {
                        value = "\(number)"
                    }
                    row.append(value)
                }
                let rowNumber = (rowNode as? XMLElement)?.attribute(forName: "r")?.stringValue.flatMap(Int.init) ?? (grid.count + 1)
                while grid.count < rowNumber - 1 { grid.append([]) }
                grid.append(row)
            }
            while let last = grid.last, last.allSatisfy(\.isEmpty) { grid.removeLast() }
            sheets.append(Sheet(name: name, table: DataTable(header: grid.first ?? [], rows: Array(grid.dropFirst()))))
        }
        return sheets
    }

    static func columnIndex(_ reference: String) -> Int? {
        let letters = reference.prefix { $0.isLetter }
        guard !letters.isEmpty else { return nil }
        return letters.uppercased().unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
    }

    static func columnName(_ index: Int) -> String {
        var index = index + 1
        var name = ""
        while index > 0 {
            let r = (index - 1) % 26
            name = String(UnicodeScalar(65 + r)!) + name
            index = (index - 1) / 26
        }
        return name
    }

    /// Writes one sheet per table, numbers typed and the header row bold.
    static func write(_ sheets: [Sheet], to url: URL) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xlsx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let fm = FileManager.default
        for dir in ["_rels", "docProps", "xl/_rels", "xl/worksheets"] {
            try fm.createDirectory(at: folder.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        func put(_ path: String, _ text: String) throws { try text.write(to: folder.appendingPathComponent(path), atomically: true, encoding: .utf8) }
        let sheets = sheets.isEmpty ? [Sheet(name: "Sheet1", table: DataTable(header: [], rows: []))] : sheets
        try put("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\(sheets.indices.map { "<Override PartName=\"/xl/worksheets/sheet\($0 + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.joined())</Types>
        """)
        try put("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """)
        try put("xl/_rels/workbook.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(sheets.indices.map { "<Relationship Id=\"rId\($0 + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>" }.joined())<Relationship Id="rId\(sheets.count + 1)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
        """)
        var usedNames = Set<String>()
        let names = sheets.map { sheet -> String in
            var name = String(sheet.name.replacingOccurrences(of: #"[\[\]:*?/\\]"#, with: " ", options: .regularExpression).prefix(31))
            if name.isEmpty { name = "Sheet" }
            var candidate = name, n = 2
            while usedNames.contains(candidate.lowercased()) { candidate = String(name.prefix(28)) + " \(n)"; n += 1 }
            usedNames.insert(candidate.lowercased())
            return candidate
        }
        try put("xl/workbook.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\(names.enumerated().map { "<sheet name=\"\(XMLFormat.escape($1, attribute: true))\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined())</sheets></workbook>
        """)
        try put("xl/styles.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="12"/><name val="Calibri"/></font><font><b/><sz val="12"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf/></cellStyleXfs><cellXfs count="2"><xf fontId="0"/><xf fontId="1" applyFont="1"/></cellXfs></styleSheet>
        """)
        for (index, sheet) in sheets.enumerated() {
            var rowsXML = ""
            let all = sheet.table.header.isEmpty ? sheet.table.paddedRows : [sheet.table.paddedHeader] + sheet.table.paddedRows
            for (r, row) in all.enumerated() {
                rowsXML += "<row r=\"\(r + 1)\">"
                for (c, value) in row.enumerated() where !value.isEmpty {
                    let ref = "\(columnName(c))\(r + 1)"
                    let style = (r == 0 && !sheet.table.header.isEmpty) ? " s=\"1\"" : ""
                    if r > 0 || sheet.table.header.isEmpty, case .number(let n) = DataValue.typed(value) {
                        rowsXML += "<c r=\"\(ref)\"\(style)><v>\(n)</v></c>"
                    } else if r > 0, value == "true" || value == "false" {
                        rowsXML += "<c r=\"\(ref)\" t=\"b\"\(style)><v>\(value == "true" ? 1 : 0)</v></c>"
                    } else {
                        rowsXML += "<c r=\"\(ref)\" t=\"inlineStr\"\(style)><is><t xml:space=\"preserve\">\(XMLFormat.escape(value))</t></is></c>"
                    }
                }
                rowsXML += "</row>"
            }
            try put("xl/worksheets/sheet\(index + 1).xml", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>\(rowsXML)</sheetData></worksheet>
            """)
        }
        try? fm.removeItem(at: url)
        try await ProcessRunner.check("/usr/bin/zip", ["-X", "-r", "-q", url.path, "[Content_Types].xml", "_rels", "docProps", "xl"],
                                      cwd: folder, failure: "The workbook couldn't be written")
    }
}

// MARK: - Reading any data file

enum DataFile {
    /// Text from a file, in whatever encoding it uses.
    static func text(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return try text(data, name: url.lastPathComponent)
    }

    static func text(_ data: Data, name: String = "the file") throws -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        var converted: NSString?
        var lossy = ObjCBool(false)
        let encoding = NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &converted, usedLossyConversion: &lossy)
        if encoding != 0, let converted { return converted as String }
        if let latin = String(data: data, encoding: .isoLatin1) { return latin }
        throw ConvertError.unreadable(name)
    }

    /// Any tree-shaped file as a tree.
    static func tree(_ url: URL, kind: FileKind? = nil) async throws -> DataValue {
        let kind = kind ?? FileKind.of(url)
        switch kind {
        case .plist: return try PlistFormat.parse(Data(contentsOf: url))
        case .spreadsheet, .csv, .tsv: return TableFormat.toTree(try await table(url, kind: kind))
        default: return try tree(text: text(url), kind: kind)
        }
    }

    static func tree(text: String, kind: FileKind) throws -> DataValue {
        switch kind {
        case .json: return try JSONTolerant.parse(text)
        case .jsonLines: return try TableFormat.fromJSONLines(text)
        case .yaml: return try YAMLFormat.parse(text)
        case .toml: return try TOMLFormat.parse(text)
        case .xml: return try XMLFormat.parse(text)
        case .plist: return try PlistFormat.parse(Data(text.utf8))
        case .csv: return TableFormat.toTree(TableFormat.fromDelimited(text, delimiter: ","))
        case .tsv: return TableFormat.toTree(TableFormat.fromDelimited(text, delimiter: "\t"))
        default: throw DataError(message: "This isn't structured data")
        }
    }

    /// Any table-shaped file as a table (the first sheet of a workbook).
    static func table(_ url: URL, kind: FileKind? = nil) async throws -> DataTable {
        let kind = kind ?? FileKind.of(url)
        switch kind {
        case .spreadsheet:
            guard let first = try await XLSX.read(url).first else { throw DataError(message: "The workbook has no sheets") }
            return first.table
        case .csv, .tsv:
            let text = try text(url)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DataError(message: "The file is empty") }
            return TableFormat.fromDelimited(text, delimiter: kind == .tsv ? "\t" : nil)
        default: return try TableFormat.fromTree(try await tree(url, kind: kind))
        }
    }

    /// Every table in a file: each sheet of a workbook, or the one table of anything else.
    static func tables(_ url: URL) async throws -> [XLSX.Sheet] {
        let kind = FileKind.of(url)
        if kind == .spreadsheet { return try await XLSX.read(url) }
        return [XLSX.Sheet(name: url.deletingPathExtension().lastPathComponent, table: try await table(url, kind: kind))]
    }
}
