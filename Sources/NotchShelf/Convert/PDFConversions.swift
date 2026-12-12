import AppKit
import CoreText
import PDFKit
import UniformTypeIdentifiers
import Vision

/// PDF tools, all built in: merge, split, pick and reorder pages, rotate, compress, passwords,
/// page numbers, OCR, and pages to images.
enum PDFConversions {
    static func open(_ url: URL, password: String = "") throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else { throw ConvertError.unreadable(url.lastPathComponent) }
        if document.isLocked {
            guard !password.isEmpty, document.unlock(withPassword: password) else {
                throw password.isEmpty ? ConvertError.failed("This PDF is locked. Use Remove Password first.") : ConvertError.wrongPassword
            }
        }
        return document
    }

    /// Page numbers from text such as "1-3, 5, 8-" (1-based, in the order given, so it can
    /// reorder). Returns 0-based indexes.
    static func pages(_ spec: String, count: Int) throws -> [Int] {
        var result: [Int] = []
        for part in spec.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }) where !part.isEmpty {
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if bounds.count == 1, let n = Int(bounds[0]) {
                result.append(n)
            } else if bounds.count == 2 {
                let start = Int(bounds[0]) ?? 1, end = bounds[1].isEmpty ? count : (Int(bounds[1]) ?? count)
                result += start <= end ? Array(start...end) : Array((end...start).reversed())
            } else {
                throw ConvertError.failed("\"\(part)\" isn't a page or a range like 2-5")
            }
        }
        guard !result.isEmpty else { throw ConvertError.failed("Give the pages to keep, such as 1-3, 5") }
        if let bad = result.first(where: { $0 < 1 || $0 > count }) {
            throw ConvertError.failed("This PDF has \(count) \(count == 1 ? "page" : "pages"), so there's no page \(bad)")
        }
        return result.map { $0 - 1 }
    }

    static func write(_ document: PDFDocument, to url: URL, options: [PDFDocumentWriteOption: Any] = [:]) throws {
        guard document.write(to: url, withOptions: options) else { throw ConvertError.failed("The PDF couldn't be saved") }
    }

    /// A new document holding copies of some pages.
    static func copy(_ document: PDFDocument, pages: [Int]) -> PDFDocument {
        let out = PDFDocument()
        for (n, index) in pages.enumerated() {
            if let page = document.page(at: index)?.copy() as? PDFPage { out.insert(page, at: n) }
        }
        return out
    }

    /// Draws every page into a new PDF, with something drawn on top of each.
    static func redraw(_ document: PDFDocument, to url: URL, overlay: (CGContext, CGRect, Int) -> Void) throws {
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw ConvertError.failed("The PDF couldn't be saved") }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            var box = page.bounds(for: .mediaBox)
            let rotation = ((page.rotation % 360) + 360) % 360
            let size = rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
            box = CGRect(origin: .zero, size: size)
            // The media box has to be passed as data holding the rectangle.
            let boxData = withUnsafeBytes(of: &box) { Data($0) } as CFData
            context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            context.saveGState()
            page.draw(with: .mediaBox, to: context)
            context.restoreGState()
            overlay(context, box, index)
            context.endPDFPage()
        }
        context.closePDF()
    }

    static func drawText(_ text: String, in context: CGContext, at point: CGPoint, size: CGFloat, invisible: Bool = false, width: CGFloat? = nil) {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if !invisible { attributes[.foregroundColor] = NSColor(white: 0.35, alpha: 1).cgColor }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.saveGState()
        if invisible { context.setTextDrawingMode(.invisible) }
        if let width {
            let natural = CTLineGetTypographicBounds(line, nil, nil, nil)
            if natural > 0 { context.translateBy(x: point.x, y: point.y); context.scaleBy(x: width / natural, y: 1); context.textPosition = .zero }
            else { context.textPosition = point }
        } else {
            context.textPosition = point
        }
        CTLineDraw(line, context)
        context.restoreGState()
    }

    static let all: [Conversion] = {
        var list: [Conversion] = []
        func tool(_ id: String, _ title: String, symbol: String, inputs: Set<FileKind> = [.pdf], combines: Bool = false, minimum: Int = 1,
                  fields: [ConvertOptions.Field] = [], asks: [ConvertOptions.Field] = [], note: String? = nil,
                  _ run: @escaping @Sendable (ConvertContext) async throws -> [URL]) {
            list.append(Conversion(id: "pdf.\(id)", title: title, group: .pdf, kind: .tool, symbol: symbol, inputs: inputs,
                                   combinesFiles: combines, minimumFiles: minimum, fields: fields, asks: asks, note: note, perform: run))
        }

        tool("merge", "Merge into One PDF", symbol: "doc.on.doc", inputs: [.pdf, .image], combines: true, minimum: 2) { context in
            let merged = PDFDocument()
            for file in context.files {
                if FileKind.of(file) == .pdf {
                    let document = try open(file)
                    for i in 0..<document.pageCount { if let page = document.page(at: i)?.copy() as? PDFPage { merged.insert(page, at: merged.pageCount) } }
                } else if let image = NSImage(contentsOf: file), let page = PDFPage(image: image) {
                    merged.insert(page, at: merged.pageCount)
                }
            }
            let url = context.output(context.files[0], ext: "pdf", name: "Merged")
            try write(merged, to: url)
            return [url]
        }
        tool("split", "Split into Pages", symbol: "square.split.1x2") { context in
            let document = try open(context.file)
            let folder = context.outputFolder(suffix: " pages")
            let name = context.file.deletingPathExtension().lastPathComponent
            var made: [URL] = []
            for index in 0..<document.pageCount {
                let url = folder.appendingPathComponent("\(name) p\(index + 1).pdf")
                try write(copy(document, pages: [index]), to: url)
                made.append(url)
                context.progress(Double(index + 1) / Double(document.pageCount))
            }
            return [folder]
        }
        tool("pick", "Pick or Reorder Pages…", symbol: "list.number", fields: [.pages], asks: [.pages],
             note: "Pages in the order you want them, such as 3, 1-2, 5-.") { context in
            let document = try open(context.file)
            let picked = try pages(context.options.pages, count: document.pageCount)
            let url = context.output(ext: "pdf", suffix: " (pages)")
            try write(copy(document, pages: picked), to: url)
            return [url]
        }
        for (id, title, degrees, symbol) in [("rotateRight", "Rotate Pages Right", 90, "rotate.right"), ("rotateLeft", "Rotate Pages Left", -90, "rotate.left")] {
            tool(id, title, symbol: symbol) { context in
                let document = try open(context.file)
                for i in 0..<document.pageCount { if let page = document.page(at: i) { page.rotation = (page.rotation + degrees + 360) % 360 } }
                let url = context.output(ext: "pdf", suffix: " (rotated)")
                try write(document, to: url)
                return [url]
            }
        }
        tool("reverse", "Reverse Page Order", symbol: "arrow.up.arrow.down") { context in
            let document = try open(context.file)
            let url = context.output(ext: "pdf", suffix: " (reversed)")
            try write(copy(document, pages: Array((0..<document.pageCount).reversed())), to: url)
            return [url]
        }
        tool("compress", "Compress PDF", symbol: "arrow.down.right.and.arrow.up.left",
             note: "Re-saves photos as smaller JPEGs. Text stays sharp.") { context in
            let document = try open(context.file)
            let url = context.output(ext: "pdf", suffix: " (compressed)")
            try write(document, to: url, options: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true])
            let before = (try? context.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let after = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if after >= before {
                try? FileManager.default.removeItem(at: url)
                throw ConvertError.failed("This PDF is already as small as it gets")
            }
            return [url]
        }
        tool("lock", "Add a Password…", symbol: "lock.doc", fields: [.password], asks: [.password],
             note: "Opening the PDF will need the password (AES-256).") { context in
            guard !context.options.password.isEmpty else { throw ConvertError.failed("Type a password") }
            let document = try open(context.file)
            let url = context.output(ext: "pdf", suffix: " (locked)")
            try write(document, to: url, options: [.userPasswordOption: context.options.password, .ownerPasswordOption: context.options.password])
            return [url]
        }
        tool("unlock", "Remove the Password…", symbol: "lock.open", fields: [.password], asks: [.password]) { context in
            guard let probe = PDFDocument(url: context.file) else { throw ConvertError.unreadable(context.file.lastPathComponent) }
            guard probe.isEncrypted else { throw ConvertError.failed("This PDF has no password to remove") }
            let document = try open(context.file, password: context.options.password)
            let url = context.output(ext: "pdf", suffix: " (unlocked)")
            try write(copy(document, pages: Array(0..<document.pageCount)), to: url)
            return [url]
        }
        tool("numbers", "Add Page Numbers", symbol: "number") { context in
            let document = try open(context.file)
            let url = context.output(ext: "pdf", suffix: " (numbered)")
            let total = document.pageCount
            try redraw(document, to: url) { cg, box, index in
                let text = "\(index + 1) / \(total)"
                let size: CGFloat = 9
                let width = CGFloat(text.count) * size * 0.55
                drawText(text, in: cg, at: CGPoint(x: box.midX - width / 2, y: 22), size: size)
            }
            return [url]
        }
        tool("ocr", "Make Searchable (OCR)", symbol: "text.viewfinder",
             note: "Adds an invisible layer of recognised text to scanned pages, so they can be searched and copied.") { context in
            let document = try open(context.file)
            let url = context.output(ext: "pdf", suffix: " (searchable)")
            var layers: [Int: [(String, CGRect)]] = [:]
            for index in 0..<document.pageCount {
                try Task.checkCancellation()
                guard let page = document.page(at: index) else { continue }
                // Pages that already have text are left as they are.
                if (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count > 30 { continue }
                guard let image = PageImage.render(page, dpi: 220) else { continue }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                try? VNImageRequestHandler(cgImage: image).perform([request])
                layers[index] = (request.results ?? []).compactMap { observation in
                    guard let text = observation.topCandidates(1).first?.string else { return nil }
                    return (text, observation.boundingBox)
                }
                context.progress(Double(index + 1) / Double(document.pageCount) * 0.95)
            }
            guard !layers.isEmpty else { throw ConvertError.failed("Every page already has text") }
            try redraw(document, to: url) { cg, box, index in
                for (text, normalized) in layers[index] ?? [] {
                    let rect = CGRect(x: normalized.minX * box.width, y: normalized.minY * box.height,
                                      width: normalized.width * box.width, height: normalized.height * box.height)
                    drawText(text, in: cg, at: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.2), size: max(4, rect.height * 0.85),
                             invisible: true, width: rect.width)
                }
            }
            return [url]
        }

        // Pages to images
        for (ext, title, type) in [("png", "PNG images", UTType.png), ("jpg", "JPEG images", .jpeg), ("heic", "HEIC images", .heic)] {
            list.append(Conversion(id: "pdf.\(ext)", title: title, group: .pdf, symbol: "photo.on.rectangle", inputs: [.pdf],
                                   fields: [.dpi], note: "One image per page.") { context in
                let document = try open(context.file)
                let name = context.file.deletingPathExtension().lastPathComponent
                let single = document.pageCount == 1
                let folder = single ? Paths.outputDirectory(near: context.file) : context.outputFolder(suffix: " pages")
                var made: [URL] = []
                for index in 0..<document.pageCount {
                    try Task.checkCancellation()
                    guard let page = document.page(at: index), let image = PageImage.render(page, dpi: context.options.dpi) else { continue }
                    let url = Paths.uniqueURL(in: folder, name: single ? "\(name).\(ext)" : "\(name) p\(index + 1).\(ext)")
                    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { continue }
                    let dpi = Double(context.options.dpi)
                    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: context.options.quality,
                                                                    kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
                    if CGImageDestinationFinalize(destination) { made.append(url) }
                    context.progress(Double(index + 1) / Double(document.pageCount))
                }
                return single ? made : [folder]
            })
        }
        return list
    }()
}
