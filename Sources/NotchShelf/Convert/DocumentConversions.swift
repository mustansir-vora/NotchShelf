import AppKit
import PDFKit
import Vision
import WebKit

// Documents: Word, RTF, ODT, HTML, Markdown, EPUB and PDF text through macOS's text system and
// WebKit; Office files through Pages, Keynote and Numbers (or LibreOffice) when installed.

// MARK: - Reading and writing with the text system

@MainActor
enum DocText {
    /// Any document as styled text.
    static func read(_ url: URL, kind: FileKind? = nil) async throws -> NSAttributedString {
        let kind = kind ?? FileKind.of(url)
        switch kind {
        case .markdown:
            let html = MarkdownHTML.page(body: MarkdownHTML.html(fromMarkdown: try DataFile.text(url)), title: url.deletingPathExtension().lastPathComponent)
            return try fromHTML(html, base: url.deletingLastPathComponent())
        case .plainText, .csv, .tsv, .json, .yaml, .toml, .xml, .srt, .vtt:
            let text = try DataFile.text(url)
            return NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)])
        case .epub:
            let book = try await EPUB.html(url)
            defer { try? FileManager.default.removeItem(at: book.folder) }
            return try fromHTML(book.html, base: book.base)
        case .pdf:
            return try await PDFText.attributed(url)
        default:
            var attributes: NSDictionary?
            do {
                return try NSAttributedString(url: url, options: [:], documentAttributes: &attributes)
            } catch {
                throw ConvertError.unreadable(url.lastPathComponent)
            }
        }
    }

    static func fromHTML(_ html: String, base: URL?) throws -> NSAttributedString {
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        if let base { options[.baseURL] = base }
        do {
            return try NSAttributedString(data: Data(html.utf8), options: options, documentAttributes: nil)
        } catch {
            throw ConvertError.failed("The HTML couldn't be read")
        }
    }

    /// Writes styled text in a format chosen by extension: docx, doc, rtf, odt, html, txt or md.
    static func write(_ text: NSAttributedString, to url: URL, title: String) throws {
        let text = portableFonts(text, office: ["docx", "doc", "odt"].contains(url.pathExtension.lowercased()))
        let range = NSRange(location: 0, length: text.length)
        func save(_ type: NSAttributedString.DocumentType) throws {
            let data = try text.data(from: range, documentAttributes: [.documentType: type, .title: title])
            try data.write(to: url)
        }
        switch url.pathExtension.lowercased() {
        case "docx": try save(.officeOpenXML)
        case "doc": try save(.docFormat)
        case "rtf": try save(.rtf)
        case "odt": try save(.openDocument)
        case "html": try save(.html)
        case "md":
            let html = String(decoding: try text.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.html]), as: UTF8.self)
            try HTMLMarkdown.markdown(fromHTML: html).write(to: url, atomically: true, encoding: .utf8)
        default: try text.string.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// macOS's screen fonts (".AppleSystemUIFont", ".SFNS-Regular" and their monospaced kin) only
    /// exist on a Mac's screen: saved under those names, Word and other apps fall back to
    /// whatever they like. Swap them for real fonts, keeping bold and italic.
    static func portableFonts(_ text: NSAttributedString, office: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        let manager = NSFontManager.shared
        result.enumerateAttribute(.font, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            guard let font = value as? NSFont, font.fontName.hasPrefix(".") || (font.familyName ?? "").hasPrefix(".") else { return }
            let mono = font.isFixedPitch || font.fontName.localizedCaseInsensitiveContains("mono")
            // Courier New is on every Mac and every Windows PC; Menlo reads better on a Mac.
            let family = mono ? (office ? "Courier New" : "Menlo") : "Helvetica Neue"
            var replacement = manager.convert(font, toFamily: family)
            if replacement.familyName != family { replacement = NSFont(name: family, size: font.pointSize) ?? replacement }
            result.addAttribute(.font, value: replacement, range: range)
        }
        return result
    }
}

// MARK: - Printing to PDF

@MainActor
enum PDFPrinter {
    static var paperSize: NSSize {
        // A4 everywhere except where Letter is the norm.
        let letter = ["US", "CA", "MX", "PH", "CL", "CO", "VE", "GT"]
        return letter.contains(Locale.current.region?.identifier ?? "") ? NSSize(width: 612, height: 792) : NSSize(width: 595, height: 842)
    }

    private static func printInfo(saving url: URL) -> NSPrintInfo {
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: url])
        info.paperSize = paperSize
        info.topMargin = 56; info.bottomMargin = 56; info.leftMargin = 56; info.rightMargin = 56
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        return info
    }

    /// Paginates styled text onto pages and saves a PDF.
    static func pdf(from text: NSAttributedString, to url: URL) throws {
        let info = printInfo(saving: url)
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.textStorage?.setAttributedString(text)
        view.isVerticallyResizable = true
        view.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        view.sizeToFit()
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run(), FileManager.default.fileExists(atPath: url.path) else {
            throw ConvertError.failed("The PDF couldn't be made")
        }
    }

    /// Renders HTML with WebKit and saves a paginated PDF.
    static func pdf(fromHTML html: String, base: URL?, to url: URL) async throws {
        let renderer = WebRenderer()
        try await renderer.load(html: html, base: base)
        try await renderer.printPDF(to: url, info: printInfo(saving: url))
    }

    static func pdf(fromHTMLFile file: URL, to url: URL) async throws {
        let renderer = WebRenderer()
        try await renderer.load(file: file)
        try await renderer.printPDF(to: url, info: printInfo(saving: url))
    }
}

/// An off-screen web view that loads a page and prints it, or snapshots it.
@MainActor
final class WebRenderer: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private let window: NSWindow
    private var loaded: CheckedContinuation<Void, Error>?
    private var printed: CheckedContinuation<Bool, Never>?

    init(size: NSSize = NSSize(width: 900, height: 1200)) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        window.contentView = webView
        window.isReleasedWhenClosed = false
        webView.navigationDelegate = self
    }

    func load(html: String, base: URL?) async throws {
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: base)
        }
        try await Task.sleep(for: .milliseconds(150))
    }

    func load(file: URL) async throws {
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        }
        try await Task.sleep(for: .milliseconds(150))
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { loaded?.resume(); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loaded?.resume(throwing: ConvertError.failed("The page couldn't be loaded")); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loaded?.resume(throwing: ConvertError.failed("The page couldn't be loaded")); loaded = nil }
    }

    func printPDF(to url: URL, info: NSPrintInfo) async throws {
        let operation = webView.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = webView.bounds
        let ok = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            printed = continuation
            operation.runModal(for: window, delegate: self, didRun: #selector(printDone(_:success:contextInfo:)), contextInfo: nil)
        }
        guard ok, FileManager.default.fileExists(atPath: url.path) else { throw ConvertError.failed("The PDF couldn't be made") }
    }

    @objc private func printDone(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        printed?.resume(returning: success)
        printed = nil
    }

    /// The page's content as an image of the given width.
    func snapshot(width: CGFloat) async throws -> NSImage {
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(width))
        return try await webView.takeSnapshot(configuration: configuration)
    }

    /// A single-page PDF of the whole content.
    func pagePDF() async throws -> Data {
        try await webView.pdf(configuration: WKPDFConfiguration())
    }
}

// MARK: - EPUB

enum EPUB {
    struct Book { let html: String; let base: URL; let folder: URL }

    /// The book's chapters in reading order, as one HTML page.
    static func html(_ url: URL) async throws -> Book {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("epub-\(UUID().uuidString)")
        try await ProcessRunner.check("/usr/bin/ditto", ["-x", "-k", url.path, folder.path], failure: "The book couldn't be opened")
        guard let container = try? XMLDocument(contentsOf: folder.appendingPathComponent("META-INF/container.xml"), options: []),
              let rootPath = (try? container.nodes(forXPath: "//*[local-name()='rootfile']/@full-path"))?.first?.stringValue else {
            throw ConvertError.unreadable(url.lastPathComponent)
        }
        let opfURL = folder.appendingPathComponent(rootPath)
        let base = opfURL.deletingLastPathComponent()
        guard let opf = try? XMLDocument(contentsOf: opfURL, options: []) else { throw ConvertError.unreadable(url.lastPathComponent) }
        var manifest: [String: String] = [:]
        for node in (try? opf.nodes(forXPath: "//*[local-name()='item']")) ?? [] {
            guard let item = node as? XMLElement, let id = item.attribute(forName: "id")?.stringValue,
                  let href = item.attribute(forName: "href")?.stringValue else { continue }
            manifest[id] = href.removingPercentEncoding ?? href
        }
        var body = ""
        for node in (try? opf.nodes(forXPath: "//*[local-name()='itemref']/@idref")) ?? [] {
            guard let id = node.stringValue, let href = manifest[id] else { continue }
            let chapterURL = base.appendingPathComponent(href)
            guard let data = try? Data(contentsOf: chapterURL), let xhtml = try? XMLDocument(data: data, options: [.documentTidyHTML]),
                  let chapterBody = (try? xhtml.nodes(forXPath: "//*[local-name()='body']"))?.first as? XMLElement else { continue }
            // Image paths are relative to the chapter; make them relative to the book's base.
            let chapterFolder = chapterURL.deletingLastPathComponent()
            for imageNode in (try? chapterBody.nodes(forXPath: ".//*[local-name()='img']")) ?? [] {
                guard let image = imageNode as? XMLElement, let src = image.attribute(forName: "src")?.stringValue else { continue }
                image.attribute(forName: "src")?.stringValue = chapterFolder.appendingPathComponent(src).standardizedFileURL.absoluteString
            }
            body += (chapterBody.children ?? []).map { $0.xmlString }.joined() + "\n<hr style=\"page-break-after: always; border: none\">\n"
        }
        let title = (try? opf.nodes(forXPath: "//*[local-name()='title']"))?.first?.stringValue ?? url.deletingPathExtension().lastPathComponent
        return Book(html: MarkdownHTML.page(body: "<h1>\(HTMLEntities.encode(title))</h1>\n" + body, title: title), base: base, folder: folder)
    }
}

// MARK: - PDF text

enum PDFText {
    /// Styled text from every page, with OCR for pages that are pictures and the photos that
    /// are embedded as JPEG.
    @MainActor
    static func attributed(_ url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> NSAttributedString {
        guard let document = PDFDocument(url: url) else { throw ConvertError.unreadable(url.lastPathComponent) }
        if document.isLocked { throw ConvertError.failed("This PDF is locked with a password. Remove the password first.") }
        let result = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { continue }
            if index > 0 { result.append(NSAttributedString(string: "\u{0C}", attributes: body)) }
            if let text = page.attributedString, text.string.trimmingCharacters(in: .whitespacesAndNewlines).count > 20 {
                result.append(cleaned(restoringSystemFont(text, on: page)))
            } else if let image = PageImage.render(page, dpi: 200) {
                let recognized = await Task.detached { FileActions.recognizeText(in: image) }.value
                result.append(NSAttributedString(string: recognized + "\n", attributes: body))
            }
            if let cgPage = page.pageRef {
                for jpeg in PDFImages.jpegs(in: cgPage).prefix(12) {
                    guard let image = NSImage(data: jpeg) else { continue }
                    let attachment = NSTextAttachment()
                    attachment.image = image
                    let maxWidth: CGFloat = 460
                    if image.size.width > maxWidth {
                        attachment.bounds = CGRect(x: 0, y: 0, width: maxWidth, height: image.size.height * maxWidth / image.size.width)
                    }
                    result.append(NSAttributedString(attachment: attachment))
                    result.append(NSAttributedString(string: "\n", attributes: body))
                }
            }
            progress?(Double(index + 1) / Double(document.pageCount))
        }
        return result
    }

    /// Joins lines broken by the PDF's layout back into paragraphs.
    /// Text a Mac app set in the system font (San Francisco) comes back from PDFKit in Times New
    /// Roman, because that font can't be asked for by name. When the page's own fonts are San
    /// Francisco and not Times, put back a sans-serif face (Helvetica Neue, or Menlo for code).
    private static func restoringSystemFont(_ text: NSAttributedString, on page: PDFPage) -> NSAttributedString {
        let names = fontNames(on: page)
        let usesSystem = names.contains { $0.hasPrefix(".SF") || $0.hasPrefix("SFNS") || $0.hasPrefix("SFPro") || $0.hasPrefix(".AppleSystemUIFont") }
        guard usesSystem, !names.contains(where: { $0.localizedCaseInsensitiveContains("Times") }) else { return text }
        let onlyMono = names.allSatisfy { $0.localizedCaseInsensitiveContains("Mono") }
        let result = NSMutableAttributedString(attributedString: text)
        let manager = NSFontManager.shared
        result.enumerateAttribute(.font, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            guard let font = value as? NSFont, font.familyName == "Times New Roman" else { return }
            let family = onlyMono ? "Menlo" : "Helvetica Neue"
            var replacement = manager.convert(font, toFamily: family)
            if replacement.familyName != family { replacement = NSFont(name: family, size: font.pointSize) ?? replacement }
            result.addAttribute(.font, value: replacement, range: range)
        }
        return result
    }

    /// The fonts a page names, without the subset prefix ("ABCDEF+Helvetica" → "Helvetica").
    private static func fontNames(on page: PDFPage) -> [String] {
        guard let dictionary = page.pageRef?.dictionary else { return [] }
        var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts else { return [] }
        final class Names { var list: [String] = [] }
        let names = Names()
        CGPDFDictionaryApplyBlock(fonts, { _, object, info in
            var font: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(object, .dictionary, &font), let font, CGPDFDictionaryGetName(font, "BaseFont", &name), let name, let info {
                let full = String(cString: name)
                let plain = full.count > 7 && full.dropFirst(6).first == "+" ? String(full.dropFirst(7)) : full
                Unmanaged<Names>.fromOpaque(info).takeUnretainedValue().list.append(plain)
            }
            return true
        }, Unmanaged.passUnretained(names).toOpaque())
        return names.list
    }

    private static func cleaned(_ text: NSAttributedString) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: text)
        let string = mutable.string as NSString
        var index = string.length - 2
        while index > 0 {
            if string.character(at: index) == 10 {
                let before = string.character(at: index - 1)
                let after = string.character(at: index + 1)
                // A line break mid-sentence (lowercase follows, no full stop before) becomes a space.
                let endsSentence = [46, 58, 33, 63, 10].contains(Int(before))
                let nextIsLower = (97...122).contains(Int(after))
                if !endsSentence && nextIsLower {
                    mutable.replaceCharacters(in: NSRange(location: index, length: 1), with: before == 45 ? "" : " ")
                }
            }
            index -= 1
        }
        if !mutable.string.hasSuffix("\n") { mutable.append(NSAttributedString(string: "\n")) }
        return mutable
    }
}

enum PageImage {
    /// A PDF page drawn on white at a resolution.
    static func render(_ page: PDFPage, dpi: Int) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = CGFloat(dpi) / 72
        let rotated = page.rotation % 180 != 0
        let width = Int((rotated ? bounds.height : bounds.width) * scale), height = Int((rotated ? bounds.width : bounds.height) * scale)
        guard width > 0, height > 0, width * height < 400_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }
}

enum PDFImages {
    /// JPEG photos embedded in a page (the common case for photos in PDFs).
    static func jpegs(in page: CGPDFPage) -> [Data] {
        guard let dictionary = page.dictionary else { return [] }
        var resources: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources else { return [] }
        var xobjects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return [] }
        final class Box { var found: [Data] = [] }
        let box = Box()
        CGPDFDictionaryApplyBlock(xobjects, { _, object, info in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let streamDict = CGPDFStreamGetDictionary(stream) else { return true }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(streamDict, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image" else { return true }
            var width: CGPDFInteger = 0
            CGPDFDictionaryGetInteger(streamDict, "Width", &width)
            guard width >= 64 else { return true }
            var format = CGPDFDataFormat.raw
            if let data = CGPDFStreamCopyData(stream, &format), format == .jpegEncoded || format == .JPEG2000 {
                Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue().found.append(data as Data)
            }
            return true
        }, Unmanaged.passUnretained(box).toOpaque())
        return box.found
    }
}

// MARK: - Office through Pages, Keynote, Numbers or LibreOffice

enum Office {
    /// Converts with whichever engine the context chose.
    static func convert(_ context: ConvertContext, iWorkFormat: String, properties: String = "", loFilter: String?, ext: String) async throws -> [URL] {
        let output = context.output(ext: ext)
        switch context.engine {
        case .pages, .keynote, .numbers:
            context.progress(0.2)
            try await IWork.export(context.file, with: context.engine, format: iWorkFormat, to: output, properties: properties)
        case .libreOffice:
            guard let loFilter else { throw ConvertError.needsEngine(.keynote) }
            context.progress(0.2)
            try await LibreOffice.convert(context.file, to: loFilter, ext: ext, output: output)
        default:
            throw ConvertError.failed("No engine for this conversion")
        }
        // Numbers saves several CSVs in a folder when a document has several tables.
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: output.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return [output]
        }
        return [output]
    }
}

// MARK: - Registry

enum DocumentConversions {
    static let textFamily: Set<FileKind> = [.wordDoc, .html, .webArchive, .markdown, .plainText, .epub]

    static let all: [Conversion] = {
        var list: [Conversion] = []

        // Word, RTF, ODT, HTML, Markdown, text and EPUB to each other, built in.
        let writable: [(String, String, String, Set<FileKind>)] = [
            ("docx", "Word (.docx)", "doc.richtext", []),
            ("rtf", "Rich text (RTF)", "doc.richtext", []),
            ("odt", "OpenDocument text", "doc.richtext", []),
            ("html", "Web page (HTML)", "globe", [.html]),
            ("md", "Markdown", "text.badge.checkmark", [.markdown]),
            ("txt", "Plain text", "doc.plaintext", [.plainText]),
        ]
        for (ext, title, symbol, skip) in writable {
            list.append(Conversion(id: "doc.\(ext)", title: title, group: .documents, symbol: symbol,
                                   inputs: textFamily.union([.pdf]).subtracting(skip),
                                   note: ext == "docx" ? "Editable text, styles, lists, tables and pictures. From a PDF, scanned pages are read with OCR and columns become flowing text." : nil,
                                   excludesExtensions: [ext]) { context in
                let output = context.output(ext: ext)
                let kind = FileKind.of(context.file)
                if ext == "html", kind == .markdown {
                    let page = MarkdownHTML.page(body: MarkdownHTML.html(fromMarkdown: try DataFile.text(context.file)),
                                                 title: context.file.deletingPathExtension().lastPathComponent)
                    try page.write(to: output, atomically: true, encoding: .utf8)
                    return [output]
                }
                if ext == "md", kind == .html {
                    try HTMLMarkdown.markdown(fromHTML: try DataFile.text(context.file)).write(to: output, atomically: true, encoding: .utf8)
                    return [output]
                }
                if ext == "md", kind == .epub {
                    let book = try await EPUB.html(context.file)
                    defer { try? FileManager.default.removeItem(at: book.folder) }
                    try HTMLMarkdown.markdown(fromHTML: book.html).write(to: output, atomically: true, encoding: .utf8)
                    return [output]
                }
                let progress = context.progress
                let text: NSAttributedString
                if kind == .pdf {
                    text = try await PDFText.attributed(context.file, progress: progress)
                } else {
                    text = try await DocText.read(context.file, kind: kind)
                }
                try await MainActor.run {
                    try DocText.write(text, to: output, title: context.file.deletingPathExtension().lastPathComponent)
                }
                return [output]
            })
        }

        // To PDF: Pages or LibreOffice for Word files (closest to Word's own layout), WebKit for
        // HTML, Markdown and books, the text system for the rest.
        list.append(Conversion(id: "doc.pdf", title: "PDF", group: .documents, symbol: "doc.richtext.fill",
                               inputs: textFamily.union([.pagesDoc]), engines: [.pages, .libreOffice, .builtIn],
                               note: "Word files look closest to Word with Pages or LibreOffice. Without them: text, styles, lists, tables and images, but no headers, footers or columns.") { context in
            let kind = FileKind.of(context.file)
            if kind == .wordDoc || kind == .pagesDoc, context.engine != .builtIn {
                return try await Office.convert(context, iWorkFormat: "PDF", loFilter: "pdf", ext: "pdf")
            }
            if kind == .pagesDoc { throw ConvertError.needsEngine(.pages) }
            let output = context.output(ext: "pdf")
            let title = context.file.deletingPathExtension().lastPathComponent
            switch kind {
            case .markdown:
                let html = MarkdownHTML.page(body: MarkdownHTML.html(fromMarkdown: try DataFile.text(context.file)), title: title)
                try await PDFPrinter.pdf(fromHTML: html, base: context.file.deletingLastPathComponent(), to: output)
            case .html:
                try await PDFPrinter.pdf(fromHTMLFile: context.file, to: output)
            case .epub:
                let book = try await EPUB.html(context.file)
                defer { try? FileManager.default.removeItem(at: book.folder) }
                try await PDFPrinter.pdf(fromHTML: book.html, base: book.base, to: output)
            default:
                let text = try await DocText.read(context.file, kind: kind)
                try await MainActor.run { try PDFPrinter.pdf(from: text, to: output) }
            }
            return [output]
        })

        // Pages documents and Word files through Pages.
        for (format, title, ext) in [("Microsoft Word", "Word (.docx)", "docx"), ("EPUB", "EPUB book", "epub"),
                                     ("unformatted text", "Plain text", "txt"), ("formatted text", "Rich text (RTF)", "rtf")] {
            list.append(Conversion(id: "pages.\(ext)", title: title, group: .documents, symbol: "doc.richtext",
                                   inputs: ext == "epub" ? [.pagesDoc, .wordDoc] : [.pagesDoc], engines: [.pages]) { context in
                try await Office.convert(context, iWorkFormat: format, loFilter: nil, ext: ext)
            })
        }

        // Presentations
        let decks: Set<FileKind> = [.presentation, .keynote]
        list.append(Conversion(id: "deck.pdf", title: "PDF", group: .documents, symbol: "rectangle.on.rectangle",
                               inputs: decks, engines: [.keynote, .libreOffice]) { context in
            try await Office.convert(context, iWorkFormat: "PDF", loFilter: "pdf", ext: "pdf")
        })
        list.append(Conversion(id: "deck.pptx", title: "PowerPoint (.pptx)", group: .documents, symbol: "rectangle.on.rectangle",
                               inputs: [.keynote, .presentation], engines: [.keynote, .libreOffice], excludesExtensions: ["pptx"]) { context in
            try await Office.convert(context, iWorkFormat: "Microsoft PowerPoint", loFilter: "pptx", ext: "pptx")
        })
        list.append(Conversion(id: "deck.key", title: "Keynote", group: .documents, symbol: "rectangle.on.rectangle",
                               inputs: [.presentation], engines: [.keynote]) { context in
            try await Office.convert(context, iWorkFormat: "Keynote", loFilter: nil, ext: "key")
        })
        list.append(Conversion(id: "deck.images", title: "Slide images (PNG)", group: .documents, symbol: "photo.on.rectangle",
                               inputs: decks, engines: [.keynote]) { context in
            let folder = context.output(ext: "", suffix: " slides")
            try await IWork.export(context.file, with: .keynote, format: "slide images", to: folder, properties: "image format:PNG")
            return [folder]
        })
        list.append(Conversion(id: "deck.movie", title: "Video of the slides", group: .documents, symbol: "film",
                               inputs: decks, engines: [.keynote], note: "Keynote plays the deck with its builds and transitions into a movie.") { context in
            try await Office.convert(context, iWorkFormat: "QuickTime movie", loFilter: nil, ext: "m4v")
        })

        // Spreadsheets
        let sheets: Set<FileKind> = [.spreadsheet, .legacySpreadsheet, .numbers]
        list.append(Conversion(id: "sheet.pdf", title: "PDF", group: .documents, symbol: "tablecells",
                               inputs: sheets, engines: [.numbers, .libreOffice]) { context in
            try await Office.convert(context, iWorkFormat: "PDF", loFilter: "pdf", ext: "pdf")
        })
        list.append(Conversion(id: "sheet.xlsx", title: "Excel (.xlsx)", group: .documents, symbol: "tablecells",
                               inputs: [.legacySpreadsheet, .numbers], engines: [.numbers, .libreOffice]) { context in
            try await Office.convert(context, iWorkFormat: "Microsoft Excel", loFilter: "xlsx", ext: "xlsx")
        })
        list.append(Conversion(id: "sheet.csv", title: "CSV", group: .documents, symbol: "tablecells",
                               inputs: [.legacySpreadsheet, .numbers], engines: [.numbers, .libreOffice]) { context in
            try await Office.convert(context, iWorkFormat: "CSV", loFilter: "csv", ext: "csv")
        })
        // Old Word and OpenDocument files to modern Word through an engine when there is one.
        list.append(Conversion(id: "doc.docx.office", title: "Word (.docx), keeping layout", group: .documents, symbol: "doc.richtext",
                               inputs: [.wordDoc], engines: [.pages, .libreOffice],
                               note: "Pages or LibreOffice keep headers, footers, columns and text boxes.", excludesExtensions: ["docx", "rtfd"]) { context in
            try await Office.convert(context, iWorkFormat: "Microsoft Word", loFilter: "docx", ext: "docx")
        })
        return list
    }()
}
