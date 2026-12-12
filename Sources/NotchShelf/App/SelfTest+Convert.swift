import AVFoundation
import AppKit
import Compression
import PDFKit
import UniformTypeIdentifiers

/// Self-tests for the conversion system, on files generated in a temporary folder:
/// `NOTCHSHELF_SELFTEST=convert`. Pages, Keynote and Numbers run only with
/// NOTCHSHELF_TEST_IWORK=1 (macOS asks for Automation permission the first time).
extension SelfTest {
    static func convertTests() async {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("NotchShelfConvert-\(UUID().uuidString.prefix(6))")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        func file(_ name: String, _ text: String) -> URL {
            let url = dir.appendingPathComponent(name)
            try? text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        func run(_ id: String, _ files: [URL], _ configure: (inout ConvertOptions) -> Void = { _ in }) async -> Result<[URL], Error> {
            guard let conversion = ConvertRegistry.conversion(id: id) else { return .failure(ConvertError.failed("no conversion \(id)")) }
            var options = ConvertOptions()
            configure(&options)
            // Pages, Keynote and Numbers are driven by Apple Events, and macOS asks before allowing
            // that: they're used only with NOTCHSHELF_TEST_IWORK=1.
            let iWork = ProcessInfo.processInfo.environment["NOTCHSHELF_TEST_IWORK"] == "1"
            let engine = conversion.engines.first { $0.isAvailable && (iWork || ![.pages, .keynote, .numbers].contains($0)) } ?? .builtIn
            let context = ConvertContext(files: files, engine: engine, options: options) { _ in }
            do { return .success(try await conversion.run(context)) } catch { return .failure(error) }
        }
        func one(_ id: String, _ files: [URL], _ configure: (inout ConvertOptions) -> Void = { _ in }) async -> URL? {
            if case .success(let urls) = await run(id, files, configure) { return urls.first }
            return nil
        }
        func why(_ result: Result<[URL], Error>) -> String {
            switch result {
            case .success(let urls): return urls.map(\.lastPathComponent).joined(separator: ", ")
            case .failure(let error): return error.localizedDescription
            }
        }
        func text(_ url: URL?) -> String { url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }
        func same(_ a: Any?, _ b: Any?) -> Bool {
            guard let a, let b else { return false }
            return (a as AnyObject).isEqual(b)
        }
        func json(_ s: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed]) }

        // MARK: Detection
        let hiddenJSON = file("notes.txt", "{\"a\": [1, 2]}")
        report("a .txt holding JSON is detected as JSON", FileKind.of(hiddenJSON) == .json, "\(FileKind.of(hiddenJSON))")
        report("CSV is detected from content", TextSniffer.kind(of: "name,age\nAda,36\nAlan,41") == .csv)
        report("YAML is detected from content", TextSniffer.kind(of: "name: Ada\nage: 36\n") == .yaml)

        // MARK: JSON
        let messy = "// settings\n{\n  name: 'Ada',  /* inline */\n  \"tags\": [\"x\", \"y\",],\n  \"n\": 0x10,\n}"
        let pretty = try? TextTransform.find("json.pretty")!.apply(messy)
        report("tolerant JSON: comments, single quotes, bare keys, trailing commas", same(json(pretty ?? ""), ["name": "Ada", "tags": ["x", "y"], "n": 16]), pretty ?? "")
        do {
            _ = try JSONTolerant.parse("{\n  \"a\": 1,\n  \"b\": \n}")
            report("JSON errors give line and column", false, "no error")
        } catch {
            report("JSON errors give line and column", error.localizedDescription.hasPrefix("Line 4") || error.localizedDescription.hasPrefix("Line 3"), error.localizedDescription)
        }
        var deep = "\"bottom 🎉\""
        for i in 0..<120 { deep = i % 2 == 0 ? "[\(deep)]" : "{\"k\(i)\": \(deep)}" }
        let original: [String: Any] = ["title": "Café ☕️ 日本語 👩‍💻", "big": 12345678901234567, "pi": 3.14159, "ok": true, "none": NSNull(),
                                       "list": [1, "two", ["three": 3]], "deep": json(deep) as Any]
        let originalText = String(data: try! JSONSerialization.data(withJSONObject: original, options: [.sortedKeys]), encoding: .utf8)!
        let src = file("data.json", originalText)
        for id in ["tree.yaml", "tree.toml", "tree.plist", "tree.xml"] {
            let middle = await one(id, [src])
            let back = await middle.asyncFlatMap { await one("tree.json", [$0]) }
            let ok = same(json(text(back)), original)
            if id == "tree.xml" {
                // XML keeps text, not types, so numbers and booleans come back as text.
                report("JSON → XML → JSON keeps the structure", json(text(back)) != nil && text(back).contains("Café ☕️"), String(text(back).prefix(80)))
            } else if id == "tree.toml" || id == "tree.plist" {
                // TOML and property lists have no null, so the null is left out.
                var expected = original
                expected["none"] = nil
                report("JSON → \(id.dropFirst(5).uppercased()) → JSON round trip, with emoji and 120 levels", same(json(text(back)), expected),
                       difference(json(text(back)), expected as Any) ?? "")
            } else {
                report("JSON → \(id.dropFirst(5).uppercased()) → JSON round trip, with emoji and 120 levels", ok, String(text(back).prefix(80)))
            }
        }
        let toml = """
        title = "Example"
        [owner]
        name = "Tom"
        dob = 1979-05-27T07:32:00-08:00
        [[products]]
        name = "Hammer"
        sku = 738594937
        [[products]]
        name = "Nail"
        sku = 284758393
        color = "gray"
        """
        let nested = try? TOMLFormat.write(JSONTolerant.parse("{\"a\": [{\"b\": [{\"c\": [1]}, {\"c\": [2]}]}]}"))
        let nestedBack = nested.flatMap { try? TOMLFormat.parse($0) }.map { JSONWriter.write($0, indent: nil) } ?? ""
        report("TOML arrays of tables inside arrays of tables", nestedBack == "{\"a\":[{\"b\":[{\"c\":[1]},{\"c\":[2]}]}]}", (nested ?? "") + " → " + nestedBack)
        let parsedTOML = try? TOMLFormat.parse(toml)
        let tomlJSON = parsedTOML.map { JSONWriter.write($0) } ?? ""
        report("TOML tables and arrays of tables", tomlJSON.contains("\"Hammer\"") && tomlJSON.contains("\"products\"") && tomlJSON.contains("284758393"), String(tomlJSON.prefix(120)))

        // MARK: Tables
        let csvText = "name,quote,amount,notes\r\nAda,\"Hello, \"\"world\"\"\",3.5,\"two\nlines\"\r\nAlan,plain,42,\r\n"
        let csv = file("table.csv", csvText)
        let viaJSON = await one("table.json", [csv])
        let jsonBack = await viaJSON.asyncFlatMap { await one("table.csv", [$0]) }
        report("CSV → JSON → CSV comes back identical", text(jsonBack) == CSV.write(TableFormat.fromDelimited(csvText, delimiter: nil)) && text(jsonBack).contains("\"Hello, \"\"world\"\"\""), text(jsonBack).debugDescription)
        let xlsx = await one("table.xlsx", [csv])
        let xlsxBack = await xlsx.asyncFlatMap { await one("table.csv", [$0]) }
        report("CSV → Excel → CSV comes back identical", text(xlsxBack) == text(jsonBack), text(xlsxBack).debugDescription)
        let markdown = TableFormat.markdown(TableFormat.fromDelimited(csvText, delimiter: nil))
        let fromMarkdown = (try? TableFormat.fromMarkdown(markdown)).map { CSV.write($0) } ?? ""
        report("CSV → Markdown table → CSV", fromMarkdown.contains("Ada") && fromMarkdown.contains("Hello, \"\"world\"\""), markdown.components(separatedBy: "\n").prefix(3).joined(separator: " / "))
        let sql = await one("table.sql", [csv])
        report("CSV → SQL inserts", text(sql).contains("INSERT INTO") && text(sql).contains("'Hello, \"world\"'"), String(text(sql).prefix(100)))
        let semicolons = file("semi.csv", "a;b;c\n1;2;3\n4;5;6\n")
        report("semicolon CSVs are read", (try? await DataFile.table(semicolons))?.header == ["a", "b", "c"])

        // MARK: Text tools
        func t(_ id: String, _ input: String) -> String { (try? TextTransform.find(id)!.apply(input)) ?? "ERROR" }
        report("camelCase, snake_case, kebab-case",
               t("case.camel", "hello world example") == "helloWorldExample" && t("case.snake", "helloWorldExample") == "hello_world_example"
               && t("case.kebab", "Hello World") == "hello-world" && t("case.title", "the lord of the rings") == "The Lord of the Rings")
        report("Base64 and URL round trips", t("b64.decode", t("b64.encode", "héllo ✓")) == "héllo ✓" && t("url.decode", t("url.encode", "a b&c=d/é")) == "a b&c=d/é")
        report("SHA-256", t("hash.sha256", "abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        report("JWT decoding", t("jwt", jwt).contains("\"name\": \"John Doe\"") && t("jwt", jwt).contains("Issued"))
        report("Unix time and number bases", t("time.fromUnix", "0").contains("1970") && t("number.bases", "255").contains("0xFF") && t("number.bases", "0b1010").contains("Decimal  10"))
        report("HTML entities", t("html.decode", t("html.encode", "<a href=\"x\">Tom & Jerry</a>")) == "<a href=\"x\">Tom & Jerry</a>" && t("html.decode", "&#x1F600;&eacute;&amp;") == "😀&eacute;&")
        report("sort and dedupe lines", t("lines.unique", "b\na\nb\nc") == "b\na\nc" && t("lines.sort", "b\nA\nc") == "A\nb\nc")
        let md = "# Title\n\nSome **bold** and *italic* text with `code`.\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n- [x] done\n- [ ] todo\n"
        let html = t("md.html", md)
        report("Markdown → HTML", html.contains("<h1>Title</h1>") && html.contains("<strong>bold</strong>") && html.contains("<table>"), String(html.prefix(80)))
        let backMD = t("html.md", "<html><body><h1>Title</h1><p>Some <b>bold</b> and <a href=\"https://x.org\">a link</a>.</p><ul><li>one</li><li>two</li></ul></body></html>")
        report("HTML → Markdown", backMD.contains("# Title") && backMD.contains("**bold**") && backMD.contains("[a link](https://x.org)") && backMD.contains("- one"), backMD.debugDescription)

        // MARK: Contacts, calendars, subtitles
        let vcf = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ada Lovelace\r\nN:Lovelace;Ada;;;\r\nEMAIL:ada@example.com\r\nTEL:+44 20 1234\r\nORG:Analytical\\, Ltd\r\nEND:VCARD\r\nBEGIN:VCARD\r\nVERSION:3.0\r\nFN:Alan Turing\r\nEMAIL:alan@example.com\r\nEND:VCARD\r\n"
        let vcardCSV = t("vcard.csv", vcf)
        let vcardBack = t("csv.vcard", vcardCSV)
        report("vCard → CSV → vCard", VCard.parse(vcardBack).count == 2 && vcardBack.contains("EMAIL;TYPE=INTERNET:ada@example.com") && vcardCSV.contains("\"Analytical, Ltd\""), vcardCSV.components(separatedBy: "\n").first ?? "")
        let eventsCSV = "Title,Start,End,Location\nStandup,2026-12-14 09:30,2026-12-14 09:45,Room 2\nHoliday,2026-12-25,,\n"
        let ics = t("csv.ics", eventsCSV)
        let icsBack = t("ics.csv", ics)
        report("CSV → calendar → CSV", ics.contains("SUMMARY:Standup") && ics.contains("DTSTART;VALUE=DATE:20261225") && icsBack.contains("Standup") && icsBack.contains("Room 2"), icsBack.debugDescription)
        let srt = "1\n00:00:01,000 --> 00:00:02,500\nHello there\n\n2\n00:01:02,250 --> 00:01:04,000\nSecond line\nwith two rows\n"
        let srtFile = file("talk.srt", srt)
        let vtt = await one("srt.vtt", [srtFile])
        let srtBack = await vtt.asyncFlatMap { await one("vtt.srt", [$0]) }
        report("SRT → WebVTT → SRT comes back identical", text(srtBack).trimmingCharacters(in: .whitespacesAndNewlines) == srt.trimmingCharacters(in: .whitespacesAndNewlines), text(vtt).debugDescription)
        let shifted = await one("subs.shift", [srtFile]) { $0.shiftSeconds = 1.5 }
        report("shifting subtitle timings", text(shifted).contains("00:00:02,500 --> 00:00:04,000"), text(shifted).components(separatedBy: "\n").prefix(2).joined(separator: " "))

        if ProcessInfo.processInfo.environment["NOTCHSHELF_CONVERT_QUICK"] == "1" { return }

        // MARK: Documents
        let styled = NSMutableAttributedString(string: "Quarterly Report\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 20)])
        styled.append(NSAttributedString(string: "The widgets sold well this quarter, with strong growth in Europe.\n", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        let rtf = dir.appendingPathComponent("Report.rtf")
        try? styled.data(from: NSRange(location: 0, length: styled.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: rtf)
        let docx = await one("doc.docx", [rtf])
        let docxText = docx.flatMap { try? NSAttributedString(url: $0, options: [:], documentAttributes: nil).string } ?? ""
        report("RTF → Word", docxText.contains("widgets sold well"), docx?.lastPathComponent ?? "failed")
        let odt = await one("doc.odt", [rtf])
        report("RTF → OpenDocument", odt.flatMap { try? NSAttributedString(url: $0, options: [:], documentAttributes: nil).string }?.contains("Quarterly") ?? false)
        let wordPDFResult = await run("doc.pdf", [docx ?? rtf])
        let wordPDF = (try? wordPDFResult.get())?.first
        let wordPDFText = wordPDF.flatMap { PDFDocument(url: $0)?.string } ?? ""
        report("Word → PDF", wordPDFText.contains("widgets sold well"), why(wordPDFResult))
        let pdfToWord = await wordPDF.asyncFlatMap { await one("doc.docx", [$0]) }
        let pdfToWordText = pdfToWord.flatMap { try? NSAttributedString(url: $0, options: [:], documentAttributes: nil).string } ?? ""
        report("PDF → Word keeps the text", pdfToWordText.contains("widgets sold well"), String(pdfToWordText.prefix(60)).debugDescription)
        let mdFile = file("Readme.md", md)
        let mdPDFResult = await run("doc.pdf", [mdFile])
        let mdPDF = (try? mdPDFResult.get())?.first.flatMap { PDFDocument(url: $0) }
        report("Markdown → PDF through WebKit", (mdPDF?.pageCount ?? 0) >= 1 && (mdPDF?.string ?? "").contains("Title"), why(mdPDFResult))
        let mdDocx = await one("doc.docx", [mdFile])
        report("Markdown → Word", mdDocx.flatMap { try? NSAttributedString(url: $0, options: [:], documentAttributes: nil).string }?.contains("bold") ?? false)
        let htmlFile = file("Page.html", "<html><body><h1>Hello</h1><p>A <b>bold</b> page.</p></body></html>")
        let htmlMD = await one("doc.md", [htmlFile])
        report("HTML file → Markdown", text(htmlMD).contains("# Hello") && text(htmlMD).contains("**bold**"), text(htmlMD).debugDescription)
        if let epub = await makeEPUB(in: dir) {
            let epubText = await one("doc.txt", [epub])
            report("EPUB → text, chapters in order", text(epubText).contains("Chapter one text") && (text(epubText).range(of: "Chapter one")?.lowerBound ?? text(epubText).endIndex) < (text(epubText).range(of: "Chapter two")?.lowerBound ?? text(epubText).startIndex), String(text(epubText).prefix(80)).debugDescription)
            let epubPDF = await one("doc.pdf", [epub])
            report("EPUB → PDF", (epubPDF.flatMap { PDFDocument(url: $0)?.string } ?? "").contains("Chapter two"))
        } else {
            report("EPUB test book", false, "couldn't make one")
        }

        // MARK: PDF tools
        let three = dir.appendingPathComponent("Three.pdf")
        makePDF(pages: ["Alpha page", "Bravo page", "Charlie page"], to: three)
        let split = await run("pdf.split", [three])
        let splitFiles = (try? split.get()).flatMap { $0.first }.map { (try? fm.contentsOfDirectory(atPath: $0.path)) ?? [] } ?? []
        report("split into pages", splitFiles.filter { $0.hasSuffix(".pdf") }.count == 3, why(split))
        let picked = await one("pdf.pick", [three]) { $0.pages = "3, 1" }
        let pickedDoc = picked.flatMap { PDFDocument(url: $0) }
        report("pick and reorder pages", pickedDoc?.pageCount == 2 && (pickedDoc?.page(at: 0)?.string ?? "").contains("Charlie") && (pickedDoc?.page(at: 1)?.string ?? "").contains("Alpha"))
        let badPages = await run("pdf.pick", [three]) { $0.pages = "2-9" }
        report("a page that doesn't exist is explained", why(badPages).contains("no page"), why(badPages))
        let reversed = await one("pdf.reverse", [three]).flatMap { PDFDocument(url: $0) }
        report("reverse page order", (reversed?.page(at: 0)?.string ?? "").contains("Charlie"))
        let rotated = await one("pdf.rotateRight", [three]).flatMap { PDFDocument(url: $0) }
        report("rotate pages", rotated?.page(at: 0)?.rotation == 90)
        let locked = await one("pdf.lock", [three]) { $0.password = "s3cret pass" }
        let lockedDoc = locked.flatMap { PDFDocument(url: $0) }
        report("add a password", lockedDoc?.isLocked == true && lockedDoc?.unlock(withPassword: "s3cret pass") == true)
        let wrong = await locked.asyncMap { await run("pdf.unlock", [$0]) { $0.password = "nope" } }
        report("a wrong password is refused", wrong.map(why)?.contains("password") ?? false, wrong.map(why) ?? "")
        let unlocked = await locked.asyncFlatMap { await one("pdf.unlock", [$0]) { $0.password = "s3cret pass" } }
        report("remove the password", unlocked.flatMap { PDFDocument(url: $0) }.map { !$0.isLocked && $0.pageCount == 3 } ?? false)
        let numbered = await one("pdf.numbers", [three]).flatMap { PDFDocument(url: $0) }
        report("page numbers", (numbered?.page(at: 1)?.string ?? "").contains("2 / 3"), numbered?.page(at: 1)?.string ?? "")
        let merged = await one("pdf.merge", [three, picked ?? three]).flatMap { PDFDocument(url: $0) }
        report("merge PDFs", merged?.pageCount == 5)
        let images = await run("pdf.png", [three]) { $0.dpi = 72 }
        let pngCount = (try? images.get()).flatMap { $0.first }.map { ((try? fm.contentsOfDirectory(atPath: $0.path)) ?? []).filter { $0.hasSuffix(".png") }.count } ?? 0
        report("PDF pages → PNGs", pngCount == 3, why(images))
        let scanned = dir.appendingPathComponent("Scan.pdf")
        makeScannedPDF(text: "INVOICE 2048 PAID", to: scanned)
        let ocr = await run("pdf.ocr", [scanned])
        let ocrText = (try? ocr.get())?.first.flatMap { PDFDocument(url: $0)?.string } ?? ""
        report("make a scanned PDF searchable", ocrText.uppercased().contains("INVOICE"), ocrText.isEmpty ? why(ocr) : ocrText)
        let scannedWord = await one("doc.txt", [scanned])
        report("PDF → text uses OCR for scanned pages", text(scannedWord).uppercased().contains("INVOICE"), text(scannedWord).debugDescription)

        // MARK: Images
        let png = dir.appendingPathComponent("Picture.png")
        writePicture(to: png, size: NSSize(width: 640, height: 400))
        func imageType(_ url: URL?) -> String? {
            guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceGetType(source) as String?
        }
        func frameCount(_ url: URL?) -> Int {
            guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
            return CGImageSourceGetCount(source)
        }
        for (id, type) in [("image.webp", "org.webmproject.webp"), ("image.heic", "public.heic"), ("image.avif", "public.avif"),
                           ("image.jpg", "public.jpeg"), ("image.tiff", "public.tiff"), ("image.ico", "com.microsoft.ico"), ("image.icns", "com.apple.icns")] {
            guard ConvertRegistry.conversion(id: id) != nil else { skip("PNG → \(id.dropFirst(6))", "macOS here can't write it"); continue }
            let out = await run(id, [png])
            report("PNG → \(id.dropFirst(6).uppercased())", imageType((try? out.get())?.first) == type, why(out))
        }
        let imagePDF = await one("image.pdf", [png]).flatMap { PDFDocument(url: $0) }
        report("image → PDF", imagePDF?.pageCount == 1)
        let gif = dir.appendingPathComponent("Spinner.gif")
        writeAnimatedGIF(to: gif, frames: 6)
        report("animated GIFs are detected", FileKind.of(gif) == .animatedImage)
        let webpAnim = await one("image.webp", [gif])
        report("animated GIF → animated WebP", frameCount(webpAnim) == 6, "\(frameCount(webpAnim)) frames")
        let apng = await one("image.png", [gif])
        report("animated GIF → animated PNG", frameCount(apng) == 6, "\(frameCount(apng)) frames")
        let gifMovie = await one("anim.mp4", [gif])
        let gifSeconds = await duration(gifMovie)
        report("animated GIF → MP4", gifSeconds > 0.4, String(format: "%.2f s", gifSeconds))
        let svg = file("Logo.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"200\" height=\"100\" viewBox=\"0 0 200 100\"><rect width=\"200\" height=\"100\" fill=\"#3a7\"/><circle cx=\"100\" cy=\"50\" r=\"30\" fill=\"#fff\"/></svg>")
        let svgPNG = await run("image.png", [svg])
        let svgImage = (try? svgPNG.get())?.first.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        report("SVG → PNG", svgImage.map { abs(Double($0.width) / Double($0.height) - 2) < 0.05 } ?? false, svgImage.map { "\($0.width)×\($0.height)" } ?? why(svgPNG))
        let resized = await one("image.resize800", [png]).flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        report("resize leaves small images alone", resized?.width == 640)
        let custom = await one("image.resize", [png]) { $0.maxPixels = 320 }.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        report("resize to a size", custom?.width == 320 && custom?.height == 200)
        let located = dir.appendingPathComponent("Located.jpg")
        writeJPEGWithLocation(from: png, to: located)
        let stripped = await one("image.strip", [located])
        func hasGPS(_ url: URL?) -> Bool {
            guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
            return properties[kCGImagePropertyGPSDictionary] != nil
        }
        report("remove location from a photo", hasGPS(located) && stripped != nil && !hasGPS(stripped), "before: \(hasGPS(located)), after: \(hasGPS(stripped))")
        let favicons = await one("image.favicon", [png])
        report("website icon set", ((favicons.flatMap { try? fm.contentsOfDirectory(atPath: $0.path) }) ?? []).contains("favicon.ico"))
        let appIcon = await one("image.appicon", [png])
        report("app icon set with .icns", appIcon.map { fm.fileExists(atPath: $0.appendingPathComponent("AppIcon.icns").path) } ?? false)
        let qrText = file("Link.txt", "https://example.org/notchshelf?x=1")
        let qr = await one("text.qr", [qrText])
        let decoded = qr.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map(ImageConversions.readCodes) ?? []
        report("QR code made and read back", decoded.first == "https://example.org/notchshelf?x=1", decoded.joined())

        // MARK: Video
        let clip = dir.appendingPathComponent("Clip.mov")
        var clipOK = await makeTestVideo(at: clip, seconds: 2, fps: 30, withAudio: true)
        if !clipOK {
            // The encoder can be slow to start while several copies of the app are opening.
            try? fm.removeItem(at: clip)
            try? await Task.sleep(for: .seconds(2))
            clipOK = await makeTestVideo(at: clip, seconds: 2, fps: 30, withAudio: true)
        }
        report("create a test video", clipOK)
        if clipOK {
            func size(_ url: URL?) async -> CGSize {
                guard let url, let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
                      let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return .zero }
                let r = CGRect(origin: .zero, size: natural).applying(transform)
                return CGSize(width: abs(r.width), height: abs(r.height))
            }
            func hasSound(_ url: URL?) async -> Bool {
                guard let url else { return false }
                return !((try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)) ?? []).isEmpty
            }
            let mp4 = await run("video.mp4", [clip])
            let mp4URL = (try? mp4.get())?.first
            let mp4Seconds = await duration(mp4URL)
            report("video → MP4", abs(mp4Seconds - 2) < 0.2, why(mp4))
            let hevc = await one("video.hevc", [clip])
            report("video → HEVC", await duration(hevc) > 1.8)
            let trimmed = await one("video.trim", [clip]) { $0.trimStart = 0.5; $0.trimEnd = 1.5 }
            let trimSeconds = await duration(trimmed)
            report("trim a video", abs(trimSeconds - 1) < 0.15, String(format: "%.2f s", trimSeconds))
            let muted = await one("video.mute", [clip])
            let mutedHasSound = await hasSound(muted)
            report("remove the sound", muted != nil && !mutedHasSound)
            let fast = await one("video.speed2.0", [clip])
            let fastSeconds = await duration(fast)
            report("speed up 2×", abs(fastSeconds - 1) < 0.15, String(format: "%.2f s", fastSeconds))
            let turned = await one("video.rotate90", [clip])
            let turnedSize = await size(turned)
            report("rotate a video", turnedSize == CGSize(width: 720, height: 1280), "\(turnedSize)")
            let square = await one("video.cropsquare", [clip])
            let squareSize = await size(square)
            report("crop to square", squareSize.width == squareSize.height && squareSize.width == 720, "\(squareSize)")
            let small = await one("video.size480", [clip])
            let smallSize = await size(small)
            report("resize to 480p", smallSize.height == 480, "\(smallSize)")
            let joined = await one("video.merge", [clip, clip])
            let joinedSeconds = await duration(joined)
            report("join clips", abs(joinedSeconds - 4) < 0.25, String(format: "%.2f s", joinedSeconds))
            let target = await run("video.target", [clip]) { $0.targetMB = 0.4 }
            let targetBytes = (try? target.get())?.first.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? .max
            report("make it smaller than 0.4 MB", targetBytes <= 400_000, targetBytes == .max ? why(target) : "\(targetBytes / 1000) KB")
            let frames = await one("video.frames", [clip]) { $0.everySeconds = 1 }
            report("save frames every second", (frames.flatMap { try? fm.contentsOfDirectory(atPath: $0.path) } ?? []).filter { $0.hasSuffix(".png") }.count == 2)
            let frame = await one("video.frame", [clip]) { $0.atSeconds = 1 }
            report("save the frame at a time", imageType(frame) == "public.png")
            let videoGIF = await one("video.gif", [clip])
            report("video → GIF", frameCount(videoGIF) > 10)
            let videoAPNG = await one("video.apng", [clip])
            report("video → animated PNG", frameCount(videoAPNG) > 10, "\(frameCount(videoAPNG)) frames")
            let videoWebP = await one("video.webp", [clip])
            report("video → animated WebP", frameCount(videoWebP) > 10, "\(frameCount(videoWebP)) frames")
            let subtitles = file("Clip.srt", "1\n00:00:00,200 --> 00:00:01,500\nHello from the subtitles\n")
            let burned = await run("video.subtitles", [clip, subtitles])
            report("burn in subtitles", await duration((try? burned.get())?.first) > 1.8, why(burned))
            let picture2 = dir.appendingPathComponent("Second.png")
            writePicture(to: picture2, size: NSSize(width: 400, height: 640))
            let slideshow = await one("video.slideshow", [png, picture2])
            let slideshowSeconds = await duration(slideshow)
            report("slideshow from pictures", abs(slideshowSeconds - 6) < 0.2, String(format: "%.2f s", slideshowSeconds))
            let soundtrack = await one("video.m4a", [clip])
            report("video → audio", await duration(soundtrack) > 1.8)
        }

        // MARK: Audio
        let wav = dir.appendingPathComponent("Tone.wav")
        writeTone(to: wav, seconds: 3, amplitude: 0.05)
        for id in ["audio.m4a", "audio.alac", "audio.flac", "audio.opus", "audio.aiff"] {
            let out = await run(id, [wav])
            let seconds = await duration((try? out.get())?.first)
            report("WAV → \(id.dropFirst(6).uppercased())", abs(seconds - 3) < 0.15, seconds > 0 ? String(format: "%.2f s", seconds) : why(out))
        }
        let m4aTone = await one("audio.m4a", [wav])
        let mp3Free = await m4aTone.asyncFlatMap { await one("audio.wav", [$0]) }
        report("M4A → WAV", await duration(mp3Free) > 2.8)
        let audioTrim = await one("audio.trim", [wav]) { $0.trimStart = 1; $0.trimEnd = 2.5 }
        report("trim audio", abs(await duration(audioTrim) - 1.5) < 0.05)
        let faded = await one("audio.fade", [wav]) { $0.fadeSeconds = 1 }
        report("fade in and out", abs(peak(faded, at: 0.05) ) < abs(peak(faded, at: 1.5)), String(format: "start %.3f, middle %.3f", peak(faded, at: 0.05), peak(faded, at: 1.5)))
        let louder = await one("audio.normalize", [wav])
        report("even out the volume", peak(louder, at: 1.5) > 0.15, String(format: "peak %.3f → %.3f", peak(wav, at: 1.5), peak(louder, at: 1.5)))
        let mono = await one("audio.mono", [wav])
        report("make mono", (mono.flatMap { try? AVAudioFile(forReading: $0) }?.fileFormat.channelCount) == 1)
        let joinedAudio = await one("audio.merge", [wav, wav])
        report("join audio", abs(await duration(joinedAudio) - 6) < 0.1)
        let ringtone = await one("audio.m4r", [wav])
        let ringSeconds = await duration(ringtone)
        report("iPhone ringtone", ringtone?.pathExtension == "m4r" && abs(ringSeconds - 3) < 0.1)
        let book = await one("audio.m4b", [wav, wav])
        let bookSeconds = await duration(book)
        report("audiobook from several files", book?.pathExtension == "m4b" && abs(bookSeconds - 6) < 0.15)
        let speechText = file("Speech.txt", "Hello world. This is a test of reading text aloud.")
        let spoken = await run("text.speech", [speechText])
        let spokenURL = (try? spoken.get())?.first
        let spokenSeconds = await duration(spokenURL)
        report("read text aloud to a file", spokenSeconds > 1, spokenSeconds > 0 ? String(format: "%.1f s", spokenSeconds) : why(spoken))
        if let spokenURL, spokenSeconds > 1 {
            let transcript = await run("audio.transcribe", [spokenURL])
            let words = text((try? transcript.get())?.first).lowercased()
            if case .failure(let error) = transcript, error.localizedDescription.lowercased().contains("speech") || error.localizedDescription.lowercased().contains("authoriz") {
                skip("transcribe audio", error.localizedDescription)
            } else {
                report("transcribe audio to text", words.contains("hello") || words.contains("test"), words.isEmpty ? why(transcript) : words)
                let subs = await one("audio.srt", [spokenURL])
                report("transcribe to subtitles", text(subs).contains("-->"), String(text(subs).prefix(60)).debugDescription)
            }
        }
        // A whole document is read, not only its first line or paragraph.
        let voices = await MainActor.run { SpeechFileWriter.voices() }
        report("spoken audio offers no novelty voices", !voices.isEmpty && !voices.contains { $0.voiceTraits.contains(.isNoveltyVoice) },
               voices.first.map { "best: \($0.name), \($0.language)" } ?? "no voices")
        report("bullets and tabs aren't read out", SpeechFileWriter.speakable("• Apples\n- Pears\nName\tAge") == "Apples\nPears\nName, Age",
               SpeechFileWriter.speakable("• Apples\n- Pears\nName\tAge").debugDescription)
        let document = file("Spoken Notes.md", """
            # Weekly notes

            The first line is short.
            The second line follows straight after it.

            ## Things to do

            - Water the plants on the balcony before the weekend.
            - Send the report to the team on Monday morning.
            - Book a table for dinner on Friday evening.

            Another paragraph comes after the list, with a few more sentences to read. It talks about the weather, which was
            mild and sunny for most of the week. Rain is expected on Sunday afternoon.

            ## Longer notes

            The garden needs more attention than it got last month. The tomatoes are growing well, but the beans have
            been eaten by snails again, and the herbs by the kitchen door need cutting back before they flower.

            At work, the new project starts properly next week. There is a kickoff meeting on Tuesday at ten, a design
            review on Thursday, and a short demo for the wider team at the end of the month. Everyone should read the brief
            before the first meeting, and bring questions about the timeline and the budget.

            For the holiday, the train tickets are booked and the hotel is confirmed. We still need to decide on a day trip,
            either to the lakes or to the old town by the coast, and to find someone to look after the cat while we are away.

            Finally, remember to call the bank about the new card, renew the library books, and pick up the parcel from
            the post office before it is sent back.

            The very last line mentions a purple pineapple.
            """)
        let words = MarkdownHTML.plainText(fromMarkdown: (try? String(contentsOf: document, encoding: .utf8)) ?? "").split { $0.isWhitespace }.count
        let whole = await run("text.speech", [document])
        let wholeURL = (try? whole.get())?.first
        let wholeSeconds = await duration(wholeURL)
        // People speak about 150–200 words a minute. The voice pauses about every 20 seconds of a long text, and
        // stopping at the first pause gave only the first line or paragraph.
        report("spoken audio reads the whole document", wholeSeconds >= Double(words) / 4,
               wholeURL == nil ? why(whole) : String(format: "%.1f s for %d words", wholeSeconds, words))
        if let wholeURL, wholeSeconds >= Double(words) / 4 {
            let transcript = await run("audio.transcribe", [wholeURL])
            let heard = text((try? transcript.get())?.first).lowercased()
            if case .failure(let error) = transcript {
                skip("spoken audio reaches the last line", error.localizedDescription)
            } else {
                report("spoken audio reaches the last line", heard.contains("pineapple") || heard.contains("purple"), String(heard.suffix(80)).debugDescription)
            }
        }
        // Cancelling stops the voice at once and leaves no file.
        let cancelledURL = dir.appendingPathComponent("Cancelled speech.m4a")
        let essay = String(repeating: "This sentence is read aloud again and again, so the voice has a lot to say. ", count: 120)
        let writer = await MainActor.run { SpeechFileWriter() }
        let speaking = Task { try await writer.write(essay, voice: nil, to: cancelledURL) }
        try? await Task.sleep(for: .seconds(1))
        speaking.cancel()
        let cancelledAt = Date()
        let outcome = await speaking.result
        let stopTime = Date().timeIntervalSince(cancelledAt)
        var threwCancel = false
        if case .failure(let error) = outcome, error is CancellationError { threwCancel = true }
        report("cancelling spoken audio stops the voice at once", threwCancel && stopTime < 3 && !fm.fileExists(atPath: cancelledURL.path),
               String(format: "stopped in %.1f s, ", stopTime) + (threwCancel ? "cancelled" : "\(outcome)"))

        // MARK: Archives
        let folder = dir.appendingPathComponent("Bundle")
        try? fm.createDirectory(at: folder.appendingPathComponent("inner"), withIntermediateDirectories: true)
        try? "first".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? "second ✓".write(to: folder.appendingPathComponent("inner/b.txt"), atomically: true, encoding: .utf8)
        func contents(_ url: URL?) -> String {
            guard let url else { return "" }
            return text(url.appendingPathComponent("a.txt")) + "|" + text(url.appendingPathComponent("inner/b.txt"))
        }
        for id in ["archive.zip", "archive.7z", "archive.tar", "archive.tgz", "archive.tbz", "archive.txz", "archive.dmg"] {
            let made = await run(id, [folder])
            let archive = (try? made.get())?.first
            let extracted = await archive.asyncFlatMap { await one("archive.extract", [$0]) }
            report("\(id.dropFirst(8)) archive and extract", contents(extracted) == "first|second ✓", archive == nil ? why(made) : contents(extracted))
        }
        let locked7 = await one("archive.zipPassword", [folder]) { $0.password = "open sesame" }
        let noPassword = await locked7.asyncMap { await run("archive.extract", [$0]) }
        report("a zip with a password asks for it", noPassword.map(why)?.contains("password") ?? false, noPassword.map(why) ?? "")
        let withPassword = await locked7.asyncFlatMap { await one("archive.extractPassword", [$0]) { $0.password = "open sesame" } }
        report("zip with a password, extracted with it", contents(withPassword) == "first|second ✓", contents(withPassword))
        let secureDMG = await one("archive.dmgEncrypted", [folder]) { $0.password = "vault pass" }
        let openedDMG = await secureDMG.asyncFlatMap { await one("archive.extractPassword", [$0]) { $0.password = "vault pass" } }
        report("encrypted disk image", contents(openedDMG) == "first|second ✓", contents(openedDMG))
        let plain = file("Plain.txt", String(repeating: "compress me ", count: 500))
        for (ext, tool) in [("gz", "/usr/bin/gzip"), ("bz2", "/usr/bin/bzip2")] {
            _ = try? await ProcessRunner.run(tool, ["-k", "-f", plain.path])
            let packed = plain.appendingPathExtension(ext)
            let out = await one("archive.extract", [packed])
            report("single .\(ext) file", text(out) == text(plain), out?.lastPathComponent ?? "failed")
            if let out { try? fm.removeItem(at: out) }
        }
        let xz = plain.appendingPathExtension("xz")
        if let data = try? Data(contentsOf: plain), let packed = compressXZ(data) { try? packed.write(to: xz) }
        let xzOut = await one("archive.extract", [xz])
        report("single .xz file", text(xzOut) == text(plain), xzOut?.lastPathComponent ?? "failed")

        // MARK: Menus, queue and engines
        let menuFormats = ConvertRegistry.available(for: [png]).filter { $0.kind == .format }.map(\.title)
        report("the menu offers image formats but not the file's own", menuFormats.contains("WebP") && !menuFormats.contains("PNG"), menuFormats.joined(separator: ", "))
        let csvMenu = ConvertRegistry.available(for: [csv]).map(\.id)
        report("CSV is offered Excel, JSON and vCard", csvMenu.contains("table.xlsx") && csvMenu.contains("table.json") && csvMenu.contains("csv.vcard"))
        let twoPDFs = ConvertRegistry.available(for: [three, three]).map(\.id)
        report("two PDFs are offered Merge", twoPDFs.contains("pdf.merge"))
        if FFmpeg.executable == nil {
            let webm = ConvertRegistry.conversion(id: "ff.webm")
            report("without ffmpeg, WebM says what it needs", webm?.engine == nil && webm?.missingEngine == .ffmpeg)
        } else if clipOK {
            let webm = await run("ff.webm", [clip])
            report("ffmpeg: video → WebM", (try? webm.get())?.first != nil, why(webm))
        }
        let iWorkReady = [ConvertEngine.pages, .keynote, .numbers].allSatisfy { IWork.app(for: $0) != nil }
        report("Pages, Keynote and Numbers are found", iWorkReady || !AppSettings.shared.convertUseIWork, [ConvertEngine.pages, .keynote, .numbers].map { "\($0.name): \(IWork.app(for: $0)?.url.lastPathComponent ?? "missing")" }.joined(separator: ", "))
        if ProcessInfo.processInfo.environment["NOTCHSHELF_TEST_IWORK"] == "1", iWorkReady, let docx {
            let pagesPDF = await run("doc.pdf", [docx])
            report("Word → PDF through Pages", (try? pagesPDF.get())?.first.flatMap { PDFDocument(url: $0)?.string }?.contains("widgets") ?? false, why(pagesPDF))
            let numbersCSV = await run("sheet.csv", [xlsx ?? csv])
            report("Excel → CSV through Numbers", (try? numbersCSV.get()) != nil, why(numbersCSV))
        } else {
            skip("Pages, Keynote and Numbers conversions", "run with NOTCHSHELF_TEST_IWORK=1 (macOS asks for Automation permission)")
        }

        // The queue, with a shelf of its own so the real one isn't touched.
        let testShelf = ShelfStore(label: "Test", persistenceURL: nil)
        let queue = ConvertQueue.shared
        let before = queue.jobs.count
        if let conversion = ConvertRegistry.conversion(id: "table.json") {
            queue.start(conversion, files: [csv, semicolons], store: testShelf, askForMissing: false)
            for _ in 0..<50 where queue.isBusy { try? await Task.sleep(for: .milliseconds(100)) }
            let job = queue.jobs.first
            var done = false
            if case .done(let urls)? = job?.state { done = urls.count == 2 }
            report("the queue converts several files and shelves the results", done && testShelf.items.count == 2 && queue.jobs.count == before + 1,
                   "\(testShelf.items.map(\.url.lastPathComponent))")
            queue.clearFinished()
        }
        let longClip = dir.appendingPathComponent("Long.mov")
        var longOK = await makeTestVideo(at: longClip, seconds: 20, fps: 30, withAudio: true)
        if !longOK {
            try? fm.removeItem(at: longClip)
            try? await Task.sleep(for: .seconds(2))
            longOK = await makeTestVideo(at: longClip, seconds: 20, fps: 30, withAudio: true)
        }
        if !longOK { report("create a 20-second test video for the long-job checks", false) }
        if let slow = ConvertRegistry.conversion(id: "video.prores"), longOK {
            queue.start(slow, files: [longClip, longClip], store: testShelf, askForMissing: false)
            try? await Task.sleep(for: .milliseconds(150))
            let ringShown = ToolCenter.shared.activities.contains { $0.toolID == "fileJob" && $0.handlesClick }
            let stillRunning = queue.isBusy
            let keptAwake = ToolCenter.shared.isKeepingJobAwake
            let settings = AppSettings.shared
            let opens = AppModel.shared.notch.openingTarget.tab
            let wanted: NotchTab? = settings.isEnabled(.convert) ? .convert : settings.shelfEnabled ? .shelf : nil
            report("opening the notch during a conversion shows its progress", wanted == nil || opens == wanted, "opens \(opens)")
            ToolCenter.shared.activityClicked(LiveActivity(toolID: "fileJob", priority: 0, leading: .dot(.white, pulse: false), trailing: .dot(.white, pulse: false)))
            try? await Task.sleep(for: .milliseconds(800))
            var cancelled = false
            if case .cancelled? = queue.jobs.first?.state { cancelled = true }
            let leftovers = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("Long ") || ($0.hasPrefix("Long") && $0 != "Long.mov") }
            report("clicking the progress ring cancels a long job", ringShown && cancelled && !queue.isBusy && testShelf.items.count == 2,
                   "ring: \(ringShown), running: \(stillRunning), cancelled: \(cancelled), busy: \(queue.isBusy), left: \(leftovers)")
            report("App Nap is held off while a job runs, and allowed again after", keptAwake && !ToolCenter.shared.isKeepingJobAwake,
                   "during: \(keptAwake), after: \(ToolCenter.shared.isKeepingJobAwake)")
            queue.clearFinished()
        }
    }

    // MARK: - Test files

    /// Where two JSON values first differ, for test details.
    private static func difference(_ a: Any?, _ b: Any?, path: String = "") -> String? {
        switch (a, b) {
        case (let x as [String: Any], let y as [String: Any]):
            for key in Set(x.keys).union(y.keys).sorted() {
                if let d = difference(x[key], y[key], path: path + "." + key) { return d }
            }
            return nil
        case (let x as [Any], let y as [Any]):
            guard x.count == y.count else { return "\(path): \(x.count) items, expected \(y.count)" }
            for (i, pair) in zip(x, y).enumerated() { if let d = difference(pair.0, pair.1, path: path + "[\(i)]") { return d } }
            return nil
        default:
            guard let a, let b else { return a == nil && b == nil ? nil : "\(path): \(String(describing: a)) vs \(String(describing: b))" }
            return (a as AnyObject).isEqual(b) ? nil : "\(path): \(a) vs \(b)"
        }
    }

    private static func duration(_ url: URL?) async -> Double {
        guard let url, let time = try? await AVURLAsset(url: url).load(.duration) else { return 0 }
        return time.seconds.isFinite ? time.seconds : 0
    }

    /// The loudest sample in the 0.1 seconds after a time.
    private static func peak(_ url: URL?, at seconds: Double) -> Float {
        guard let url, let file = try? AVAudioFile(forReading: url) else { return 0 }
        let rate = file.processingFormat.sampleRate
        file.framePosition = AVAudioFramePosition(seconds * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate / 10)),
              (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData else { return 0 }
        var peak: Float = 0
        for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[0][i])) }
        return peak
    }

    static func writeTone(to url: URL, seconds: Double, amplitude: Float) {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        guard let file = try? AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100,
                                                                      AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                                                      AVLinearPCMIsFloatKey: false],
                                          commonFormat: .pcmFormatFloat32, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 44_100)) else { return }
        buffer.frameLength = buffer.frameCapacity
        for c in 0..<2 {
            for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][i] = sin(Float(i) * 2 * .pi * 440 / 44_100) * amplitude }
        }
        try? file.write(from: buffer)
    }

    /// A picture exactly `size` pixels big (not doubled on a Retina screen).
    static func writePicture(to url: URL, size: NSSize) {
        let width = Int(size.width), height = Int(size.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(NSColor.systemIndigo.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(.white)
        context.fillEllipse(in: CGRect(x: 0, y: 0, width: width, height: height).insetBy(dx: size.width * 0.3, dy: size.height * 0.25))
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    static func writeAnimatedGIF(to url: URL, frames: Int) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil) else { return }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for index in 0..<frames {
            let image = NSImage(size: NSSize(width: 120, height: 120), flipped: false) { rect in
                NSColor(hue: CGFloat(index) / CGFloat(frames), saturation: 0.7, brightness: 0.9, alpha: 1).setFill()
                rect.fill()
                return true
            }
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                CGImageDestinationAddImage(destination, cg, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
            }
        }
        CGImageDestinationFinalize(destination)
    }

    static func writeJPEGWithLocation(from png: URL, to url: URL) {
        guard let source = CGImageSourceCreateWithURL(png as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
                                    kCGImagePropertyGPSLongitude: 0.12, kCGImagePropertyGPSLongitudeRef: "W"]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyGPSDictionary: gps,
                                                        kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Test Lens"]] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    static func makePDF(pages: [String], to url: URL) {
        let document = PDFDocument()
        for (index, words) in pages.enumerated() {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            guard let consumer = CGDataConsumer(data: data as CFMutableData), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { continue }
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 28)]))
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
            context.closePDF()
            if let page = PDFDocument(data: data as Data)?.page(at: 0) { document.insert(page, at: index) }
        }
        document.write(to: url)
    }

    /// A PDF whose page is only a picture of text, like a scan.
    static func makeScannedPDF(text: String, to url: URL) {
        let image = NSImage(size: NSSize(width: 1240, height: 1754), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: NSColor.black])
                .draw(at: NSPoint(x: 120, y: 1400))
            return true
        }
        guard let page = PDFPage(image: image) else { return }
        let document = PDFDocument()
        document.insert(page, at: 0)
        document.write(to: url)
    }

    static func makeEPUB(in dir: URL) async -> URL? {
        let fm = FileManager.default
        let root = dir.appendingPathComponent("epub-src")
        try? fm.createDirectory(at: root.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: root.appendingPathComponent("OEBPS"), withIntermediateDirectories: true)
        let files: [String: String] = [
            "mimetype": "application/epub+zip",
            "META-INF/container.xml": "<?xml version=\"1.0\"?><container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>",
            "OEBPS/content.opf": "<?xml version=\"1.0\"?><package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>Test Book</dc:title></metadata><manifest><item id=\"c1\" href=\"one.xhtml\" media-type=\"application/xhtml+xml\"/><item id=\"c2\" href=\"two.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"c1\"/><itemref idref=\"c2\"/></spine></package>",
            "OEBPS/one.xhtml": "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><h1>Chapter one</h1><p>Chapter one text.</p></body></html>",
            "OEBPS/two.xhtml": "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><h1>Chapter two</h1><p>Chapter two text.</p></body></html>",
        ]
        for (path, content) in files { try? content.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8) }
        let book = dir.appendingPathComponent("Book.epub")
        guard (try? await ProcessRunner.run("/usr/bin/zip", ["-X", "-q", "-0", book.path, "mimetype"], cwd: root))?.status == 0,
              (try? await ProcessRunner.run("/usr/bin/zip", ["-X", "-q", "-r", book.path, "META-INF", "OEBPS"], cwd: root))?.status == 0 else { return nil }
        return book
    }

    static func compressXZ(_ data: Data) -> Data? {
        var out = Data()
        guard let filter = try? OutputFilter(.compress, using: .lzma, writingTo: { if let chunk = $0 { out.append(chunk) } }) else { return nil }
        try? filter.write(data)
        try? filter.finalize()
        return out
    }
}

extension Optional {
    func asyncFlatMap<T>(_ transform: (Wrapped) async -> T?) async -> T? {
        guard let value = self else { return nil }
        return await transform(value)
    }

    func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        guard let value = self else { return nil }
        return await transform(value)
    }
}

extension SelfTest {
    /// Real Markdown files (this project's README and CONVERSIONS.md, copied) through the job
    /// queue, the way the Convert tab's button runs them.
    static func markdownQueueTests() async {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let sources = [root.appendingPathComponent("README.md"), root.appendingPathComponent("docs/CONVERSIONS.md")]
            .filter { fm.fileExists(atPath: $0.path) }
        guard !sources.isEmpty else { skip("real Markdown files through the queue", "the project's Markdown files aren't on this Mac"); return }
        // Next to the project (on the Desktop here, which macOS guards), like a file the user drops.
        let dir = root.appendingPathComponent(".build/selftest-markdown-\(UUID().uuidString.prefix(6))")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let files = sources.compactMap { source -> URL? in
            let copy = dir.appendingPathComponent(source.lastPathComponent)
            return (try? fm.copyItem(at: source, to: copy)) != nil ? copy : nil
        }
        let queue = ConvertQueue.shared
        let store = ShelfStore(label: "Markdown test", persistenceURL: nil)
        for id in ["doc.docx", "doc.pdf", "doc.html", "doc.rtf"] {
            guard let conversion = ConvertRegistry.conversion(id: id) else { report("\(id) exists", false); continue }
            let started = Date()
            queue.start(conversion, files: files, store: store, askForMissing: false)
            while queue.isBusy, Date().timeIntervalSince(started) < 90 { try? await Task.sleep(for: .milliseconds(200)) }
            let job = queue.jobs.first
            var detail = "still running after 90 s"
            var outputs: [URL] = []
            if let job {
                switch job.state {
                case .done(let urls): outputs = urls; detail = urls.map(\.lastPathComponent).joined(separator: ", ")
                case .failed(let why): detail = "failed: \(why)"
                case .cancelled: detail = "cancelled"
                case .running: break
                }
            }
            let sizes = outputs.map { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
            report("real Markdown files to \(conversion.title) through the queue (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)",
                   outputs.count == files.count && sizes.allSatisfy { $0 > 1000 }, detail + " " + sizes.map(String.init).joined(separator: "/"))
            if id == "doc.pdf", let pdf = outputs.first(where: { $0.lastPathComponent.hasPrefix("README") }) ?? outputs.first {
                let document = PDFDocument(url: pdf)
                let text = document?.string ?? ""
                report("the PDF from Markdown has its pages and text", (document?.pageCount ?? 0) > 1 && text.contains("NotchShelf"),
                       "\(document?.pageCount ?? 0) pages")
            }
            if id == "doc.docx", let docx = outputs.first {
                let listing = String(decoding: (try? await ProcessRunner.run("/usr/bin/unzip", ["-l", docx.path]))?.stdout ?? Data(), as: UTF8.self)
                report("the Word file from Markdown is a real .docx", listing.contains("word/document.xml"), String(listing.prefix(120)))
            }
            queue.clearFinished()
        }

        // The Convert tab's own path: add the file, pick the format, press Convert.
        let tool = ToolCenter.shared.convert
        let savedFiles = tool.files, savedSelection = tool.selectedID
        let notch = AppModel.shared.notch
        notch.lockInteraction()
        notch.expand(tab: .convert, pin: true)
        var madeOnShelf: [URL] = []
        for id in ["doc.docx", "doc.pdf"] {
            tool.clear()
            tool.add([files[0]])
            tool.selectedID = id
            let offered = tool.selected?.id == id
            let started = Date()
            tool.run()
            try? await Task.sleep(for: .milliseconds(300))
            while queue.isBusy, Date().timeIntervalSince(started) < 90 { try? await Task.sleep(for: .milliseconds(200)) }
            var detail = "no job started" + (tool.problem.map { " (\($0))" } ?? "")
            var ok = false
            if let job = queue.jobs.first {
                switch job.state {
                case .done(let urls):
                    ok = urls.count == 1
                    madeOnShelf += urls
                    detail = urls.map(\.lastPathComponent).joined(separator: ", ")
                case .failed(let why): detail = "failed: \(why)"
                case .cancelled: detail = "cancelled"
                case .running: detail = "still running"
                }
            }
            report("with the notch open, the Convert tab's button turns Markdown into \(id == "doc.pdf" ? "PDF" : "Word")", offered && ok, detail)
            queue.clearFinished()
        }
        // The tab puts results on the real shelf; take them off again.
        AppModel.shared.shelf.remove(urls: madeOnShelf)
        notch.unlockInteraction()
        notch.collapse()
        tool.clear()
        if !savedFiles.isEmpty { tool.add(savedFiles) }
        tool.selectedID = savedSelection
    }
}
