import AppKit

/// Conversions between data files: tables, trees, tidying, contacts, calendars and subtitles.
enum DataConversions {
    static let tableInputs: Set<FileKind> = [.csv, .tsv, .json, .jsonLines, .spreadsheet]
    static let treeInputs: Set<FileKind> = [.json, .yaml, .toml, .xml, .plist]
    static let textKinds: Set<FileKind> = [.plainText, .markdown, .csv, .tsv, .json, .jsonLines, .yaml, .toml, .xml, .html,
                                           .srt, .vtt, .vcard, .icalendar]

    static func write(_ text: String, _ context: ConvertContext, ext: String, suffix: String = "") throws -> URL {
        let url = context.output(ext: ext, suffix: suffix)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static let all: [Conversion] = {
        var list: [Conversion] = []

        // Tables
        func table(_ id: String, _ title: String, ext: String, excluding: Set<FileKind>, _ render: @escaping @Sendable (DataTable, String) throws -> String) {
            list.append(Conversion(id: "table.\(id)", title: title, group: .data, symbol: "tablecells",
                                   inputs: tableInputs.subtracting(excluding)) { context in
                var outputs: [URL] = []
                let sheets = try await DataFile.tables(context.file)
                for sheet in sheets {
                    let suffix = sheets.count > 1 ? " - \(sheet.name)" : ""
                    let name = context.file.deletingPathExtension().lastPathComponent
                    outputs.append(try write(try render(sheet.table, name), context, ext: ext, suffix: suffix))
                }
                return outputs
            })
        }
        table("csv", "CSV", ext: "csv", excluding: [.csv]) { t, _ in CSV.write(t) }
        table("tsv", "TSV", ext: "tsv", excluding: [.tsv]) { t, _ in CSV.write(t, delimiter: "\t") }
        table("jsonl", "JSON Lines", ext: "jsonl", excluding: [.jsonLines]) { t, _ in TableFormat.jsonLines(t) }
        table("md", "Markdown table", ext: "md", excluding: []) { t, _ in TableFormat.markdown(t) }
        table("html", "HTML table", ext: "html", excluding: []) { t, name in
            MarkdownHTML.page(body: TableFormat.html(t), title: name)
        }
        table("sql", "SQL inserts", ext: "sql", excluding: []) { t, name in TableFormat.sql(t, name: name) }
        list.append(Conversion(id: "table.json", title: "JSON", group: .data, symbol: "curlybraces",
                               inputs: [.csv, .tsv, .jsonLines, .spreadsheet], fields: [.indent]) { context in
            let sheets = try await DataFile.tables(context.file)
            let value: DataValue = sheets.count == 1 ? TableFormat.toTree(sheets[0].table)
                : .object(DataObject(sheets.map { ($0.name, TableFormat.toTree($0.table)) }))
            return [try write(JSONWriter.write(value, indent: context.options.indent), context, ext: "json")]
        })
        list.append(Conversion(id: "table.xlsx", title: "Excel (.xlsx)", group: .data, symbol: "tablecells.fill",
                               inputs: [.csv, .tsv, .json, .jsonLines], combinesFiles: true,
                               note: "One sheet per file, numbers typed, header row in bold.") { context in
            var sheets: [XLSX.Sheet] = []
            for (index, file) in context.files.enumerated() {
                sheets.append(XLSX.Sheet(name: file.deletingPathExtension().lastPathComponent, table: try await DataFile.table(file)))
                context.progress(Double(index + 1) / Double(context.files.count + 1))
            }
            let url = context.output(ext: "xlsx", name: context.files.count == 1 ? nil : "Workbook")
            try await XLSX.write(sheets, to: url)
            return [url]
        })

        // Trees
        func tree(_ id: String, _ title: String, ext: String, excluding: Set<FileKind>, symbol: String = "curlybraces",
                  _ render: @escaping @Sendable (DataValue, ConvertOptions) throws -> Data) {
            list.append(Conversion(id: "tree.\(id)", title: title, group: .data, symbol: symbol,
                                   inputs: treeInputs.subtracting(excluding), fields: id == "json" ? [.indent, .sortKeys] : []) { context in
                var value = try await DataFile.tree(context.file)
                if context.options.sortKeys { value = value.sortingKeys() }
                let url = context.output(ext: ext)
                try render(value, context.options).write(to: url)
                return [url]
            })
        }
        tree("json", "JSON", ext: "json", excluding: [.json]) { v, o in Data(JSONWriter.write(v, indent: o.indent).utf8) }
        tree("yaml", "YAML", ext: "yaml", excluding: [.yaml]) { v, _ in Data(try YAMLFormat.write(v).utf8) }
        tree("toml", "TOML", ext: "toml", excluding: [.toml]) { v, _ in Data(try TOMLFormat.write(v).utf8) }
        tree("xml", "XML", ext: "xml", excluding: [.xml], symbol: "chevron.left.forwardslash.chevron.right") { v, _ in Data(XMLFormat.write(v).utf8) }
        tree("plist", "Property list (XML)", ext: "plist", excluding: []) { v, _ in Data(PlistFormat.writeXML(v).utf8) }
        tree("bplist", "Property list (binary)", ext: "plist", excluding: []) { v, _ in try PlistFormat.writeBinary(v) }
        // CSV and spreadsheets to YAML too.
        list.append(Conversion(id: "table.yaml", title: "YAML", group: .data, symbol: "curlybraces",
                               inputs: [.csv, .tsv, .jsonLines, .spreadsheet]) { context in
            [try write(try YAMLFormat.write(TableFormat.toTree(try await DataFile.table(context.file))), context, ext: "yaml")]
        })

        // Tidying JSON
        func tidy(_ id: String, _ title: String, suffix: String, _ render: @escaping @Sendable (DataValue) -> String) {
            list.append(Conversion(id: "json.\(id)", title: title, group: .data, kind: .tool, symbol: "wand.and.stars",
                                   inputs: [.json]) { context in
                [try write(render(try JSONTolerant.parse(try DataFile.text(context.file))), context, ext: "json", suffix: suffix)]
            })
        }
        tidy("pretty", "Beautify JSON", suffix: " (pretty)") { JSONWriter.write($0, indent: "  ") }
        tidy("minify", "Minify JSON", suffix: " (min)") { JSONWriter.write($0, indent: nil) }
        tidy("sort", "Sort JSON Keys", suffix: " (sorted)") { JSONWriter.write($0.sortingKeys()) }

        // Text files
        list.append(Conversion(id: "text.utf8", title: "Save as UTF-8 with Mac Line Endings", group: .text, kind: .tool,
                               symbol: "textformat", inputs: textKinds) { context in
            let text = try DataFile.text(context.file).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            return [try write(text, context, ext: context.file.pathExtension, suffix: " (UTF-8)")]
        })
        list.append(Conversion(id: "text.crlf", title: "Save with Windows Line Endings", group: .text, kind: .tool,
                               symbol: "textformat", inputs: textKinds) { context in
            let text = try DataFile.text(context.file).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
            return [try write(text, context, ext: context.file.pathExtension, suffix: " (Windows)")]
        })

        // Contacts, calendars, subtitles
        list.append(Conversion(id: "vcard.csv", title: "CSV", group: .data, symbol: "person.crop.rectangle", inputs: [.vcard]) { context in
            [try write(CSV.write(VCard.table(VCard.parse(try DataFile.text(context.file)))), context, ext: "csv")]
        })
        list.append(Conversion(id: "csv.vcard", title: "Contacts (vCard)", group: .data, symbol: "person.crop.rectangle",
                               inputs: [.csv, .tsv], note: "Reads columns named like Name, Email, Phone and Company.") { context in
            [try write(try VCard.write(try await DataFile.table(context.file)), context, ext: "vcf")]
        })
        list.append(Conversion(id: "ics.csv", title: "CSV", group: .data, symbol: "calendar", inputs: [.icalendar]) { context in
            [try write(CSV.write(ICalendar.table(try DataFile.text(context.file))), context, ext: "csv")]
        })
        list.append(Conversion(id: "csv.ics", title: "Calendar (.ics)", group: .data, symbol: "calendar",
                               inputs: [.csv, .tsv], note: "Needs a title column and a start or date column.") { context in
            [try write(try ICalendar.write(try await DataFile.table(context.file)), context, ext: "ics")]
        })
        list.append(Conversion(id: "srt.vtt", title: "WebVTT", group: .data, symbol: "captions.bubble", inputs: [.srt]) { context in
            [try write(Subtitles.vtt(Subtitles.parse(try DataFile.text(context.file))), context, ext: "vtt")]
        })
        list.append(Conversion(id: "vtt.srt", title: "SRT", group: .data, symbol: "captions.bubble", inputs: [.vtt]) { context in
            [try write(Subtitles.srt(Subtitles.parse(try DataFile.text(context.file))), context, ext: "srt")]
        })
        list.append(Conversion(id: "subs.shift", title: "Shift Subtitle Timings…", group: .data, kind: .tool, symbol: "clock.arrow.2.circlepath",
                               inputs: [.srt, .vtt], fields: [.shiftSeconds], asks: [.shiftSeconds]) { context in
            let cues = Subtitles.shift(Subtitles.parse(try DataFile.text(context.file)), by: context.options.shiftSeconds)
            let isVTT = context.file.pathExtension.lowercased() == "vtt"
            let sign = context.options.shiftSeconds >= 0 ? "+" : ""
            return [try write(isVTT ? Subtitles.vtt(cues) : Subtitles.srt(cues), context, ext: isVTT ? "vtt" : "srt",
                              suffix: " (\(sign)\(context.options.shiftSeconds.formatted())s)")]
        })

        // Checksums and Base64 (copied, not saved)
        for (id, title) in [("md5", "MD5"), ("sha1", "SHA-1"), ("sha256", "SHA-256"), ("sha512", "SHA-512")] {
            list.append(Conversion(id: "hash.\(id)", title: "Copy \(title) Checksum", group: .text, kind: .tool,
                                   symbol: "number", inputs: Set(FileKind.allCases).subtracting([.folder]), copiesResult: true, needsPlainFiles: true) { context in
                let hash = try Hashing.file(context.file, algorithm: id)
                await MainActor.run { ConvertUI.copy(hash) }
                return []
            })
        }
        list.append(Conversion(id: "file.base64", title: "Copy as Base64", group: .text, kind: .tool, symbol: "doc.text",
                               inputs: Set(FileKind.allCases).subtracting([.folder]), copiesResult: true, needsPlainFiles: true) { context in
            let data = try Data(contentsOf: context.file)
            guard !data.isEmpty else { throw ConvertError.failed("The file is empty") }
            guard data.count < 50_000_000 else { throw ConvertError.failed("That file is too big to copy as text") }
            let text = data.base64EncodedString()
            await MainActor.run { ConvertUI.copy(text) }
            return []
        })
        return list
    }()
}
