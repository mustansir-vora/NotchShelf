import AppKit
import CryptoKit
import Markdown

// Text in, text out: the clipboard's Transform menu and the Data workspace run these. Each one
// is instant and on-device.

struct TextTransform: Identifiable {
    enum Group: String, CaseIterable {
        case data = "Data", format = "Format", tables = "Tables", documents = "Markdown & HTML", textCase = "Case",
             lines = "Lines", encode = "Encode", hash = "Hashes", decode = "Decode", more = "Contacts, calendars, subtitles"
    }

    let id: String
    let title: String
    let group: Group
    /// The input kinds it suits; empty means any text.
    var suits: Set<FileKind> = []
    let apply: (String) throws -> String

    static func find(_ id: String) -> TextTransform? { all.first { $0.id == id } }

    /// Transforms that suit text, those matching its detected kind first.
    static func suggested(for text: String) -> [TextTransform] {
        let kind = TextSniffer.kind(of: text)
        let matching = all.filter { kind != nil && $0.suits.contains(kind!) }
        return matching + all.filter { $0.suits.isEmpty }
    }

    static let all: [TextTransform] = {
        var list: [TextTransform] = []
        func add(_ id: String, _ title: String, _ group: Group, _ suits: Set<FileKind> = [], _ apply: @escaping (String) throws -> String) {
            list.append(TextTransform(id: id, title: title, group: group, suits: suits, apply: apply))
        }
        let trees: Set<FileKind> = [.json, .yaml, .toml, .xml, .plist, .jsonLines]
        func tree(_ text: String) throws -> DataValue {
            guard let kind = TextSniffer.kind(of: text), trees.contains(kind) || kind == .csv || kind == .tsv else {
                return try JSONTolerant.parse(text)
            }
            return try DataFile.tree(text: text, kind: kind)
        }
        func table(_ text: String) throws -> DataTable {
            switch TextSniffer.kind(of: text) {
            case .csv?: return TableFormat.fromDelimited(text, delimiter: nil)
            case .tsv?: return TableFormat.fromDelimited(text, delimiter: "\t")
            case .markdown? where text.contains("|"): return try TableFormat.fromMarkdown(text)
            case .html?: guard let first = try TableFormat.fromHTML(text).first else { throw DataError(message: "No table found") }; return first
            default:
                if text.contains("|"), let table = try? TableFormat.fromMarkdown(text) { return table }
                if let value = try? tree(text) { return try TableFormat.fromTree(value) }
                return TableFormat.fromDelimited(text, delimiter: nil)
            }
        }

        // Data
        add("json.pretty", "Beautify JSON", .format, [.json, .jsonLines]) { JSONWriter.write(try JSONTolerant.parse($0), indent: "  ") }
        add("json.pretty4", "Beautify JSON (4 spaces)", .format, [.json]) { JSONWriter.write(try JSONTolerant.parse($0), indent: "    ") }
        add("json.prettyTab", "Beautify JSON (tabs)", .format, [.json]) { JSONWriter.write(try JSONTolerant.parse($0), indent: "\t") }
        add("json.minify", "Minify JSON", .format, [.json]) { JSONWriter.write(try JSONTolerant.parse($0), indent: nil) }
        add("json.sort", "Sort JSON keys", .format, [.json]) { JSONWriter.write(try JSONTolerant.parse($0).sortingKeys()) }
        add("json.validate", "Check JSON", .format, [.json]) { text in
            let value = try JSONTolerant.parse(text)
            let strict = (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) != nil
            var count = 0
            func walk(_ v: DataValue) { count += 1; if case .array(let a) = v { a.forEach(walk) }; if case .object(let o) = v { o.pairs.forEach { walk($0.1) } } }
            walk(value)
            return strict ? "Valid JSON (\(count) values)." : "Readable, but not strict JSON: it has comments, trailing commas, single quotes or bare keys. Beautify JSON gives a strict copy."
        }
        add("to.json", "To JSON", .data, trees.union([.csv, .tsv])) { JSONWriter.write(try tree($0)) }
        add("to.yaml", "To YAML", .data, trees.union([.csv, .tsv])) { try YAMLFormat.write(try tree($0)) }
        add("to.toml", "To TOML", .data, trees) { try TOMLFormat.write(try tree($0)) }
        add("to.xml", "To XML", .data, trees) { XMLFormat.write(try tree($0)) }
        add("to.plist", "To property list", .data, trees) { PlistFormat.writeXML(try tree($0)) }
        // Tables
        add("to.csv", "To CSV", .tables, [.json, .jsonLines, .tsv, .markdown, .html, .yaml, .xml]) { CSV.write(try table($0)) }
        add("to.tsv", "To TSV", .tables, [.json, .jsonLines, .csv, .markdown, .yaml]) { CSV.write(try table($0), delimiter: "\t") }
        add("to.jsonl", "To JSON Lines", .tables, [.json, .csv, .tsv]) { TableFormat.jsonLines(try table($0)) }
        add("to.mdtable", "To Markdown table", .tables, [.csv, .tsv, .json, .jsonLines, .html, .yaml]) { TableFormat.markdown(try table($0)) }
        add("to.htmltable", "To HTML table", .tables, [.csv, .tsv, .json, .jsonLines, .markdown, .yaml]) { TableFormat.html(try table($0)) }
        add("to.sql", "To SQL inserts", .tables, [.csv, .tsv, .json, .jsonLines]) { TableFormat.sql(try table($0), name: "data") }
        // Markdown and HTML
        add("md.html", "Markdown to HTML", .documents, [.markdown, .plainText]) { MarkdownHTML.html(fromMarkdown: $0) }
        add("html.md", "HTML to Markdown", .documents, [.html]) { HTMLMarkdown.markdown(fromHTML: $0) }
        add("md.text", "Markdown to plain text", .documents, [.markdown]) { MarkdownHTML.plainText(fromMarkdown: $0) }
        add("html.text", "HTML to plain text", .documents, [.html]) { HTMLMarkdown.plainText(fromHTML: $0) }
        // Case
        add("case.upper", "UPPERCASE", .textCase) { $0.uppercased() }
        add("case.lower", "lowercase", .textCase) { $0.lowercased() }
        add("case.title", "Title Case", .textCase) { TextCase.title($0) }
        add("case.sentence", "Sentence case", .textCase) { TextCase.sentence($0) }
        add("case.camel", "camelCase", .textCase) { TextCase.join($0, style: .camel) }
        add("case.pascal", "PascalCase", .textCase) { TextCase.join($0, style: .pascal) }
        add("case.snake", "snake_case", .textCase) { TextCase.join($0, style: .snake) }
        add("case.kebab", "kebab-case", .textCase) { TextCase.join($0, style: .kebab) }
        add("case.constant", "CONSTANT_CASE", .textCase) { TextCase.join($0, style: .constant) }
        // Lines
        func lines(_ s: String) -> [String] { s.components(separatedBy: .newlines) }
        add("lines.trim", "Trim spaces", .lines) { lines($0).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n").trimmingCharacters(in: .newlines) }
        add("lines.sort", "Sort lines A–Z", .lines) { lines($0).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "\n") }
        add("lines.sortDesc", "Sort lines Z–A", .lines) { lines($0).sorted { $0.localizedStandardCompare($1) == .orderedDescending }.joined(separator: "\n") }
        add("lines.reverse", "Reverse lines", .lines) { lines($0).reversed().joined(separator: "\n") }
        add("lines.unique", "Remove duplicate lines", .lines) { text in
            var seen = Set<String>()
            return lines(text).filter { seen.insert($0).inserted }.joined(separator: "\n")
        }
        add("lines.noEmpty", "Remove empty lines", .lines) { lines($0).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n") }
        add("lines.join", "Join lines", .lines) { lines($0).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ") }
        add("lines.number", "Number lines", .lines) { lines($0).enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n") }
        add("lines.lf", "Line endings: Mac and Linux (LF)", .lines) { $0.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
        add("lines.crlf", "Line endings: Windows (CRLF)", .lines) { $0.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n") }
        add("lines.count", "Count words, characters and lines", .lines) { text in
            let words = text.split { $0.isWhitespace || $0.isNewline }.count
            let lineCount = text.isEmpty ? 0 : lines(text).count
            return "\(words) words\n\(text.count) characters (\(text.filter { !$0.isWhitespace }.count) without spaces)\n\(lineCount) lines\n\(text.utf8.count) bytes as UTF-8"
        }
        // Encode
        add("b64.encode", "Base64 encode", .encode) { Data($0.utf8).base64EncodedString() }
        add("b64.decode", "Base64 decode", .encode) { text in
            var clean = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            clean = clean.components(separatedBy: .whitespacesAndNewlines).joined()
            while clean.count % 4 != 0 { clean += "=" }
            guard let data = Data(base64Encoded: clean) else { throw DataError(message: "This isn't Base64") }
            guard let decoded = String(data: data, encoding: .utf8) else { throw DataError(message: "It decodes to \(data.count) bytes of binary data, not text") }
            return decoded
        }
        add("url.encode", "URL encode", .encode) { $0.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? $0 }
        add("url.decode", "URL decode", .encode) { ($0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding) ?? $0 }
        add("html.encode", "HTML entities encode", .encode) { HTMLEntities.encode($0) }
        add("html.decode", "HTML entities decode", .encode) { HTMLEntities.decode($0) }
        add("json.escape", "Escape as a JSON string", .encode) { JSONWriter.quote($0) }
        add("json.unescape", "Unescape a JSON string", .encode) { text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let quoted = trimmed.hasPrefix("\"") ? trimmed : "\"" + trimmed + "\""
            guard case .string(let s) = try JSONTolerant.parse(quoted) else { throw DataError(message: "This isn't a JSON string") }
            return s
        }
        // Hashes
        add("hash.md5", "MD5", .hash) { Hashing.hex(Insecure.MD5.hash(data: Data($0.utf8))) }
        add("hash.sha1", "SHA-1", .hash) { Hashing.hex(Insecure.SHA1.hash(data: Data($0.utf8))) }
        add("hash.sha256", "SHA-256", .hash) { Hashing.hex(SHA256.hash(data: Data($0.utf8))) }
        add("hash.sha512", "SHA-512", .hash) { Hashing.hex(SHA512.hash(data: Data($0.utf8))) }
        // Decode
        add("jwt", "Decode a JWT", .decode) { try JWT.decode($0) }
        add("time.fromUnix", "Unix time to date", .decode) { try TimeTools.fromUnix($0) }
        add("time.toUnix", "Date to Unix time", .decode) { try TimeTools.toUnix($0) }
        add("number.bases", "Number in hex, decimal, binary and octal", .decode) { try NumberBases.describe($0) }
        add("uuid", "New UUIDs (one per line given)", .decode) { text in
            let count = max(1, min(1000, Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1))
            return (0..<count).map { _ in UUID().uuidString.lowercased() }.joined(separator: "\n")
        }
        // Contacts, calendars, subtitles
        add("vcard.csv", "Contacts (vCard) to CSV", .more, [.vcard]) { CSV.write(VCard.table(VCard.parse($0))) }
        add("csv.vcard", "CSV to contacts (vCard)", .more, [.csv, .tsv]) { try VCard.write(TableFormat.fromDelimited($0)) }
        add("ics.csv", "Calendar (.ics) to CSV", .more, [.icalendar]) { CSV.write(ICalendar.table($0)) }
        add("csv.ics", "CSV to calendar (.ics)", .more, [.csv, .tsv]) { try ICalendar.write(TableFormat.fromDelimited($0)) }
        add("srt.vtt", "SRT to WebVTT", .more, [.srt]) { Subtitles.vtt(Subtitles.parse($0)) }
        add("vtt.srt", "WebVTT to SRT", .more, [.vtt]) { Subtitles.srt(Subtitles.parse($0)) }
        return list
    }()
}

extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()
}

// MARK: - Case

enum TextCase {
    enum Style { case camel, pascal, snake, kebab, constant }

    static func words(_ text: String) -> [String] {
        // Splits on spaces and punctuation, and between a lower and an upper letter.
        var words: [String] = []
        var current = ""
        var previous: Character?
        for c in text {
            if c.isLetter || c.isNumber {
                if let p = previous, p.isLowercase, c.isUppercase, !current.isEmpty { words.append(current); current = "" }
                current.append(c)
            } else if !current.isEmpty {
                words.append(current); current = ""
            }
            previous = c
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    static func join(_ text: String, style: Style) -> String {
        text.components(separatedBy: .newlines).map { line in
            let parts = words(line).map { $0.lowercased() }
            switch style {
            case .camel: return parts.enumerated().map { $0 == 0 ? $1 : $1.capitalized }.joined()
            case .pascal: return parts.map(\.capitalized).joined()
            case .snake: return parts.joined(separator: "_")
            case .kebab: return parts.joined(separator: "-")
            case .constant: return parts.joined(separator: "_").uppercased()
            }
        }.joined(separator: "\n")
    }

    static func title(_ text: String) -> String {
        let small: Set<String> = ["a", "an", "and", "as", "at", "but", "by", "for", "in", "of", "on", "or", "the", "to", "via", "vs"]
        return text.components(separatedBy: .newlines).map { line in
            line.split(separator: " ", omittingEmptySubsequences: false).enumerated().map { index, word -> String in
                let w = String(word)
                if index > 0, small.contains(w.lowercased()) { return w.lowercased() }
                guard let first = w.first else { return w }
                return first.uppercased() + w.dropFirst().lowercased()
            }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    static func sentence(_ text: String) -> String {
        var out = ""
        var capitalizeNext = true
        for c in text.lowercased() {
            if capitalizeNext, c.isLetter { out += c.uppercased(); capitalizeNext = false } else { out.append(c) }
            if ".!?\n".contains(c) { capitalizeNext = true }
        }
        return out
    }
}

// MARK: - Small decoders

enum HTMLEntities {
    static func encode(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func decode(_ s: String) -> String {
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "copy": "©",
                     "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’",
                     "ldquo": "“", "rdquo": "”", "euro": "€", "pound": "£", "yen": "¥", "deg": "°", "times": "×"]
        var out = ""
        var index = s.startIndex
        while index < s.endIndex {
            if s[index] == "&", let semi = s[index...].prefix(12).firstIndex(of: ";") {
                let entity = String(s[s.index(after: index)..<semi])
                var replacement: String?
                if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                    replacement = UInt32(entity.dropFirst(2), radix: 16).flatMap(UnicodeScalar.init).map { String($0) }
                } else if entity.hasPrefix("#") {
                    replacement = UInt32(entity.dropFirst()).flatMap(UnicodeScalar.init).map { String($0) }
                } else {
                    replacement = named[entity]
                }
                if let replacement {
                    out += replacement
                    index = s.index(after: semi)
                    continue
                }
            }
            out.append(s[index])
            index = s.index(after: index)
        }
        return out
    }
}

enum Hashing {
    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// A file's hash, read in pieces so large files don't fill memory.
    static func file(_ url: URL, algorithm: String) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        func run<H: HashFunction>(_ hasher: inout H) throws -> String {
            while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            return hex(hasher.finalize())
        }
        switch algorithm {
        case "md5": var h = Insecure.MD5(); return try run(&h)
        case "sha1": var h = Insecure.SHA1(); return try run(&h)
        case "sha512": var h = SHA512(); return try run(&h)
        default: var h = SHA256(); return try run(&h)
        }
    }
}

enum JWT {
    static func decode(_ token: String) throws -> String {
        let parts = token.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count >= 2 else { throw DataError(message: "A JWT has three parts separated by dots") }
        func json(_ part: Substring) throws -> DataValue {
            var s = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while s.count % 4 != 0 { s += "=" }
            guard let data = Data(base64Encoded: s), let text = String(data: data, encoding: .utf8) else {
                throw DataError(message: "A part of this JWT isn't Base64")
            }
            return try JSONTolerant.parse(text)
        }
        let header = try json(parts[0])
        let payload = try json(parts[1])
        var out = "Header\n\(JSONWriter.write(header))\n\nPayload\n\(JSONWriter.write(payload))"
        if case .object(let claims) = payload {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .medium
            var notes: [String] = []
            for key in ["iat", "nbf", "exp"] {
                if let value = claims[key], let seconds = Double(value.text) {
                    let date = Date(timeIntervalSince1970: seconds)
                    let label = ["iat": "Issued", "nbf": "Valid from", "exp": "Expires"][key]!
                    notes.append("\(label): \(formatter.string(from: date))\(key == "exp" && date < Date() ? " (expired)" : "")")
                }
            }
            if !notes.isEmpty { out += "\n\n" + notes.joined(separator: "\n") }
        }
        return out + "\n\nThe signature isn't checked. Nothing was sent anywhere."
    }
}

enum TimeTools {
    static func fromUnix(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var seconds = Double(trimmed) else { throw DataError(message: "Expected a number of seconds since 1970") }
        if seconds > 100_000_000_000 { seconds /= 1000 } // milliseconds
        let date = Date(timeIntervalSince1970: seconds)
        let local = DateFormatter()
        local.dateStyle = .full
        local.timeStyle = .long
        let iso = ISO8601DateFormatter()
        return "\(local.string(from: date))\n\(iso.string(from: date)) (UTC)"
    }

    static func toUnix(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let date: Date?
        if trimmed.lowercased() == "now" || trimmed.isEmpty { date = Date() } else { date = parseDate(trimmed) }
        guard let date else { throw DataError(message: "Couldn't read that date. Try 2026-12-11 14:30 or an ISO 8601 date.") }
        return "\(Int(date.timeIntervalSince1970))\n\(Int64(date.timeIntervalSince1970 * 1000)) (milliseconds)"
    }

    static func parseDate(_ text: String) -> Date? {
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime], [.withFullDate]] {
            iso.formatOptions = options
            if let d = iso.date(from: text) { return d }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd", "yyyyMMdd'T'HHmmss'Z'", "yyyyMMdd'T'HHmmss",
                       "yyyyMMdd", "dd/MM/yyyy HH:mm", "dd/MM/yyyy", "MM/dd/yyyy HH:mm", "MM/dd/yyyy", "d MMM yyyy HH:mm", "d MMM yyyy", "MMM d, yyyy h:mm a", "MMM d, yyyy"] {
            formatter.dateFormat = format
            formatter.timeZone = format.hasSuffix("'Z'") ? TimeZone(identifier: "UTC") : .current
            if let d = formatter.date(from: text) { return d }
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let match = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
            return match.date
        }
        return nil
    }
}

enum NumberBases {
    static func describe(_ text: String) throws -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: "")
        let value: Int?
        if t.hasPrefix("0x") { value = Int(t.dropFirst(2), radix: 16) }
        else if t.hasPrefix("0b") { value = Int(t.dropFirst(2), radix: 2) }
        else if t.hasPrefix("0o") { value = Int(t.dropFirst(2), radix: 8) }
        else if t.hasPrefix("#") { value = Int(t.dropFirst(), radix: 16) }
        else { value = Int(t) ?? Int(t, radix: 16) }
        guard let value else { throw DataError(message: "Expected a number such as 255, 0xff or 0b1010") }
        return """
        Decimal  \(value)
        Hex      0x\(String(value, radix: 16, uppercase: true))
        Binary   0b\(String(value, radix: 2))
        Octal    0o\(String(value, radix: 8))
        """
    }
}

// MARK: - Markdown and HTML

enum MarkdownHTML {
    /// The HTML body for Markdown: tables, task lists, code blocks and images.
    static func html(fromMarkdown text: String) -> String {
        let document = Document(parsing: text, options: [.parseBlockDirectives])
        return HTMLFormatter.format(document)
    }

    static func plainText(fromMarkdown text: String) -> String {
        let document = Document(parsing: text)
        var out = ""
        var walker = PlainTextWalker(out: "")
        walker.visit(document)
        out = walker.out
        return out.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct PlainTextWalker: MarkupWalker {
        var out: String
        mutating func visitText(_ text: Markdown.Text) { out += text.string }
        mutating func visitInlineCode(_ inlineCode: InlineCode) { out += inlineCode.code }
        mutating func visitCodeBlock(_ codeBlock: CodeBlock) { out += codeBlock.code + "\n" }
        mutating func visitSoftBreak(_ softBreak: SoftBreak) { out += " " }
        mutating func visitLineBreak(_ lineBreak: LineBreak) { out += "\n" }
        mutating func visitParagraph(_ paragraph: Paragraph) { descendInto(paragraph); out += "\n\n" }
        mutating func visitHeading(_ heading: Heading) { descendInto(heading); out += "\n\n" }
        mutating func visitListItem(_ listItem: ListItem) { out += "• "; descendInto(listItem) }
        mutating func visitTableCell(_ tableCell: Markdown.Table.Cell) { descendInto(tableCell); out += "\t" }
        mutating func visitTableRow(_ tableRow: Markdown.Table.Row) { descendInto(tableRow); out += "\n" }
        mutating func visitTableHead(_ tableHead: Markdown.Table.Head) { descendInto(tableHead); out += "\n" }
    }

    /// A complete HTML page with a clean print style, for PDF and Word output.
    static func page(body: String, title: String) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>\(HTMLEntities.encode(title))</title>
        <style>
        body { font: 11pt -apple-system, "Helvetica Neue", Helvetica, sans-serif; line-height: 1.5; color: #1d1d1f; max-width: 46em; margin: 0 auto; padding: 0 1.5em; }
        h1, h2, h3, h4 { line-height: 1.25; margin: 1.3em 0 0.5em; }
        h1 { font-size: 1.9em; } h2 { font-size: 1.5em; } h3 { font-size: 1.2em; }
        code, pre { font: 0.92em ui-monospace, Menlo, monospace; background: #f3f3f5; border-radius: 4px; }
        code { padding: 0.1em 0.3em; } pre { padding: 0.8em 1em; overflow-wrap: anywhere; white-space: pre-wrap; }
        pre code { background: none; padding: 0; }
        blockquote { margin: 1em 0; padding: 0 1em; color: #555; border-left: 3px solid #ccc; }
        table { border-collapse: collapse; margin: 1em 0; } th, td { border: 1px solid #ccc; padding: 0.35em 0.7em; text-align: left; }
        th { background: #f3f3f5; } img { max-width: 100%; } hr { border: none; border-top: 1px solid #ddd; margin: 2em 0; }
        li > input[type=checkbox] { margin-right: 0.4em; }
        @page { margin: 2cm; }
        </style></head><body>
        \(body)
        </body></html>
        """
    }
}

/// HTML to Markdown, keeping structure (headings, lists, links, emphasis, code, tables), not styling.
enum HTMLMarkdown {
    static func markdown(fromHTML html: String) -> String {
        guard let document = try? XMLDocument(xmlString: html, options: [.documentTidyHTML]),
              let root = document.rootElement() else { return plainText(fromHTML: html) }
        let body = (try? root.nodes(forXPath: "//body"))?.first ?? root
        var out = ""
        convert(children(of: body), into: &out, listDepth: 0)
        return out.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    static func plainText(fromHTML html: String) -> String {
        guard let data = html.data(using: .utf8),
              let attributed = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.html,
                                                                             .characterEncoding: String.Encoding.utf8.rawValue],
                                                       documentAttributes: nil) else {
            return html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        }
        return attributed.string
    }

    private static func children(of node: XMLNode) -> [XMLNode] { node.children ?? [] }

    private static func convert(_ nodes: [XMLNode], into out: inout String, listDepth: Int) {
        for node in nodes { convert(node, into: &out, listDepth: listDepth) }
    }

    private static func inline(_ nodes: [XMLNode]) -> String {
        var out = ""
        for node in nodes {
            if node.kind == .text {
                out += (node.stringValue ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                continue
            }
            guard let element = node as? XMLElement else { continue }
            let inner = inline(children(of: element))
            switch element.name?.lowercased() {
            case "strong", "b": out += inner.trimmingCharacters(in: .whitespaces).isEmpty ? inner : "**\(inner.trimmingCharacters(in: .whitespaces))**"
            case "em", "i": out += inner.trimmingCharacters(in: .whitespaces).isEmpty ? inner : "*\(inner.trimmingCharacters(in: .whitespaces))*"
            case "del", "s", "strike": out += "~~\(inner)~~"
            case "code": out += "`\(element.stringValue ?? "")`"
            case "a":
                let href = element.attribute(forName: "href")?.stringValue ?? ""
                out += href.isEmpty ? inner : "[\(inner)](\(href))"
            case "img":
                out += "![\(element.attribute(forName: "alt")?.stringValue ?? "")](\(element.attribute(forName: "src")?.stringValue ?? ""))"
            case "br": out += "  \n"
            case "input":
                if element.attribute(forName: "type")?.stringValue == "checkbox" {
                    out += element.attribute(forName: "checked") != nil ? "[x] " : "[ ] "
                }
            default: out += inner
            }
        }
        return out
    }

    private static func convert(_ node: XMLNode, into out: inout String, listDepth: Int) {
        if node.kind == .text {
            let text = (node.stringValue ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            if !text.trimmingCharacters(in: .whitespaces).isEmpty { out += text }
            return
        }
        guard let element = node as? XMLElement, let name = element.name?.lowercased() else { return }
        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(name.dropFirst()) ?? 1
            out += "\n\n" + String(repeating: "#", count: level) + " " + inline(children(of: element)).trimmingCharacters(in: .whitespaces) + "\n\n"
        case "p", "div", "section", "article", "header", "footer", "main", "figure":
            let hasBlocks = children(of: element).contains { ["p", "div", "ul", "ol", "table", "pre", "h1", "h2", "h3", "blockquote"].contains(($0 as? XMLElement)?.name?.lowercased() ?? "") }
            if hasBlocks { convert(children(of: element), into: &out, listDepth: listDepth) } else {
                let text = inline(children(of: element)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { out += "\n\n" + text + "\n\n" }
            }
        case "br": out += "  \n"
        case "hr": out += "\n\n---\n\n"
        case "pre":
            let code = element.stringValue ?? ""
            let language = ((try? element.nodes(forXPath: ".//code"))?.first as? XMLElement)?.attribute(forName: "class")?.stringValue?
                .replacingOccurrences(of: "language-", with: "") ?? ""
            out += "\n\n```\(language)\n\(code.trimmingCharacters(in: .newlines))\n```\n\n"
        case "blockquote":
            var inner = ""
            convert(children(of: element), into: &inner, listDepth: listDepth)
            out += "\n\n" + inner.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") + "\n\n"
        case "ul", "ol":
            out += listDepth == 0 ? "\n\n" : "\n"
            var number = 1
            for item in children(of: element) {
                guard let li = item as? XMLElement, li.name?.lowercased() == "li" else { continue }
                let marker = name == "ol" ? "\(number). " : "- "
                number += 1
                let nested = children(of: li).filter { ["ul", "ol"].contains(($0 as? XMLElement)?.name?.lowercased() ?? "") }
                let text = inline(children(of: li).filter { node in !nested.contains { $0 === node } }).trimmingCharacters(in: .whitespacesAndNewlines)
                out += String(repeating: "  ", count: listDepth) + marker + text + "\n"
                for sub in nested { convert(sub, into: &out, listDepth: listDepth + 1) }
            }
            if listDepth == 0 { out += "\n" }
        case "table":
            if let table = try? TableFormat.fromHTML("<html><body>\(element.xmlString)</body></html>").first {
                out += "\n\n" + TableFormat.markdown(table) + "\n"
            }
        case "script", "style", "head", "nav", "noscript", "template": break
        default:
            let text = inline([element])
            if !text.trimmingCharacters(in: .whitespaces).isEmpty { out += text }
        }
    }
}

// MARK: - Contacts and calendars

enum VCard {
    typealias Card = [(String, String)]

    static func unfold(_ text: String) -> [String] {
        var lines: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if (raw.hasPrefix(" ") || raw.hasPrefix("\t")), !lines.isEmpty { lines[lines.count - 1] += raw.dropFirst() } else { lines.append(raw) }
        }
        return lines
    }

    static func parse(_ text: String) -> [Card] {
        var cards: [Card] = []
        var current: Card?
        for line in unfold(text) {
            let upper = line.uppercased()
            if upper.hasPrefix("BEGIN:VCARD") { current = [] ; continue }
            if upper.hasPrefix("END:VCARD") { if let c = current { cards.append(c) }; current = nil; continue }
            guard current != nil, let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            let value = String(line[line.index(after: colon)...]).replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";")
            current?.append((key, value))
        }
        return cards
    }

    static func table(_ cards: [Card]) -> DataTable {
        let header = ["Name", "First name", "Last name", "Organization", "Title", "Email", "Phone", "Address", "Website", "Birthday", "Note"]
        let rows = cards.map { card -> [String] in
            func values(_ field: String) -> [String] {
                card.filter { $0.0.uppercased().split(separator: ";").first.map(String.init) == field }.map(\.1)
            }
            let n = values("N").first?.components(separatedBy: ";") ?? []
            let address = values("ADR").first?.components(separatedBy: ";").filter { !$0.isEmpty }.joined(separator: ", ") ?? ""
            return [values("FN").first ?? "", n[safe: 1] ?? "", n[safe: 0] ?? "", values("ORG").first?.replacingOccurrences(of: ";", with: " ") ?? "",
                    values("TITLE").first ?? "", values("EMAIL").joined(separator: "; "), values("TEL").joined(separator: "; "), address,
                    values("URL").first ?? "", values("BDAY").first ?? "", values("NOTE").first ?? ""]
        }
        return DataTable(header: header, rows: rows)
    }

    static func write(_ table: DataTable) throws -> String {
        let header = table.paddedHeader.map { $0.lowercased() }
        func column(_ names: [String]) -> Int? { header.firstIndex { h in names.contains { h == $0 || h.contains($0) } } }
        let name = column(["full name", "name", "display name"]), first = column(["first", "given"]), last = column(["last", "family", "surname"])
        let email = column(["email", "e-mail", "mail"]), phone = column(["phone", "mobile", "tel"]), org = column(["organization", "organisation", "company"])
        let title = column(["title", "job"]), address = column(["address"]), url = column(["website", "url", "web"]), note = column(["note"])
        let birthday = column(["birthday", "bday"])
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
        }
        var out = ""
        for row in table.paddedRows {
            func get(_ i: Int?) -> String { i.map { row[$0].trimmingCharacters(in: .whitespaces) } ?? "" }
            let fn = get(name).isEmpty ? [get(first), get(last)].filter { !$0.isEmpty }.joined(separator: " ") : get(name)
            guard !fn.isEmpty || !get(email).isEmpty else { continue }
            out += "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:\(esc(fn.isEmpty ? get(email) : fn))\r\n"
            var lastName = get(last), firstName = get(first)
            if lastName.isEmpty && firstName.isEmpty {
                let parts = fn.split(separator: " ")
                firstName = parts.dropLast().joined(separator: " ")
                lastName = parts.last.map(String.init) ?? ""
            }
            out += "N:\(esc(lastName));\(esc(firstName));;;\r\n"
            for e in get(email).components(separatedBy: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where !e.isEmpty { out += "EMAIL;TYPE=INTERNET:\(esc(e))\r\n" }
            for p in get(phone).components(separatedBy: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where !p.isEmpty { out += "TEL:\(esc(p))\r\n" }
            if !get(org).isEmpty { out += "ORG:\(esc(get(org)))\r\n" }
            if !get(title).isEmpty { out += "TITLE:\(esc(get(title)))\r\n" }
            if !get(address).isEmpty { out += "ADR:;;\(esc(get(address)));;;;\r\n" }
            if !get(url).isEmpty { out += "URL:\(get(url))\r\n" }
            if !get(birthday).isEmpty { out += "BDAY:\(esc(get(birthday)))\r\n" }
            if !get(note).isEmpty { out += "NOTE:\(esc(get(note)))\r\n" }
            out += "END:VCARD\r\n"
        }
        guard !out.isEmpty else {
            throw DataError(message: "No row has a name or an email. Contacts need a Name (or First and Last) or an Email column.")
        }
        return out
    }
}

enum ICalendar {
    static func table(_ text: String) -> DataTable {
        var rows: [[String]] = []
        var event: [String: String]?
        for line in VCard.unfold(text) {
            if line.hasPrefix("BEGIN:VEVENT") { event = [:]; continue }
            if line.hasPrefix("END:VEVENT") {
                if let e = event {
                    rows.append([e["SUMMARY"] ?? "", format(e["DTSTART"]), format(e["DTEND"]), e["LOCATION"] ?? "",
                                 e["DESCRIPTION"] ?? "", e["RRULE"] ?? "", e["UID"] ?? ""])
                }
                event = nil
                continue
            }
            guard event != nil, let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon].split(separator: ";").first ?? "")
            let value = String(line[line.index(after: colon)...]).replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";")
            if event?[key] == nil { event?[key] = value }
        }
        return DataTable(header: ["Title", "Start", "End", "Location", "Notes", "Repeats", "ID"], rows: rows)
    }

    private static func format(_ value: String?) -> String {
        guard let value else { return "" }
        guard let date = TimeTools.parseDate(value) else { return value }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = value.count == 8 ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    static func write(_ table: DataTable) throws -> String {
        let header = table.paddedHeader.map { $0.lowercased() }
        func column(_ names: [String]) -> Int? { header.firstIndex { h in names.contains { h.contains($0) } } }
        guard let title = column(["title", "summary", "subject", "name", "event"]), let start = column(["start", "date", "when", "begin"]) else {
            throw DataError(message: "The CSV needs a title column and a start (or date) column")
        }
        let end = column(["end", "finish"]), location = column(["location", "where", "place"]), notes = column(["note", "description", "details"])
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(identifier: "UTC")
        utc.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyyMMdd"
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;") }
        var out = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//NotchShelf//Convert//EN\r\n"
        let stamp = utc.string(from: Date())
        for row in table.paddedRows {
            let startText = row[start].trimmingCharacters(in: .whitespaces)
            guard let startDate = TimeTools.parseDate(startText) else { continue }
            let allDay = startText.count <= 10 && !startText.contains(":")
            out += "BEGIN:VEVENT\r\nUID:\(UUID().uuidString)@notchshelf\r\nDTSTAMP:\(stamp)\r\nSUMMARY:\(esc(row[title]))\r\n"
            if allDay {
                out += "DTSTART;VALUE=DATE:\(day.string(from: startDate))\r\n"
                let endDate = end.flatMap { TimeTools.parseDate(row[$0]) } ?? startDate
                out += "DTEND;VALUE=DATE:\(day.string(from: endDate.addingTimeInterval(86_400)))\r\n"
            } else {
                out += "DTSTART:\(utc.string(from: startDate))\r\n"
                let endDate = end.flatMap { TimeTools.parseDate(row[$0]) } ?? startDate.addingTimeInterval(3600)
                out += "DTEND:\(utc.string(from: endDate))\r\n"
            }
            if let location, !row[location].isEmpty { out += "LOCATION:\(esc(row[location]))\r\n" }
            if let notes, !row[notes].isEmpty { out += "DESCRIPTION:\(esc(row[notes]))\r\n" }
            out += "END:VEVENT\r\n"
        }
        guard out.contains("BEGIN:VEVENT") else {
            throw DataError(message: "No row has a start date that could be read, such as 2026-12-20 10:00")
        }
        return out + "END:VCALENDAR\r\n"
    }
}

// MARK: - Subtitles

enum Subtitles {
    struct Cue: Equatable { var start: Double; var end: Double; var text: String }

    static func parse(_ text: String) -> [Cue] {
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        var cues: [Cue] = []
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let timeIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timeIndex].components(separatedBy: "-->")
            guard parts.count == 2, let start = time(parts[0]), let end = time(parts[1].split(separator: " ").first.map(String.init) ?? parts[1]) else { continue }
            cues.append(Cue(start: start, end: end, text: lines[(timeIndex + 1)...].joined(separator: "\n")))
        }
        return cues
    }

    static func time(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: ":").map(String.init)
        guard (2...3).contains(parts.count), let seconds = Double(parts.last!) else { return nil }
        var total = 0.0
        for part in parts.dropLast() {
            guard let n = Double(part) else { return nil }
            total = total * 60 + n
        }
        return total * 60 + seconds
    }

    static func stamp(_ seconds: Double, comma: Bool) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, comma ? "," : ".", ms % 1000)
    }

    static func srt(_ cues: [Cue]) -> String {
        cues.enumerated().map { "\($0 + 1)\n\(stamp($1.start, comma: true)) --> \(stamp($1.end, comma: true))\n\($1.text)\n" }.joined(separator: "\n")
    }

    static func vtt(_ cues: [Cue]) -> String {
        "WEBVTT\n\n" + cues.map { "\(stamp($0.start, comma: false)) --> \(stamp($0.end, comma: false))\n\($0.text)\n" }.joined(separator: "\n")
    }

    static func shift(_ cues: [Cue], by seconds: Double) -> [Cue] {
        cues.map { Cue(start: max(0, $0.start + seconds), end: max(0, $0.end + seconds), text: $0.text) }
    }
}
