import AppKit

/// Self-tests for clipboard pins, formatting, colours and app exclusions. They use a store in
/// a temporary folder and a private pasteboard, so the real history and clipboard are untouched.
extension SelfTest {
    static func clipboardTests() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("NotchShelfClips-\(UUID().uuidString.prefix(6))")
        defer { try? fm.removeItem(at: folder) }
        let store = ClipboardStore(folder: folder)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("NotchShelfClipboardSelfTest"))
        defer { pasteboard.releaseGlobally() }

        func copy(_ text: String, rtf: Data? = nil, html: String? = nil, app: String = "TextEdit", bundle: String = "com.apple.TextEdit") {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            if let rtf { pasteboard.setData(rtf, forType: .rtf) }
            if let html { pasteboard.setString(html, forType: .html) }
            store.capture(pasteboard, types: pasteboard.types ?? [], appName: app, bundleID: bundle)
        }

        // Rich text keeps its formatting and pastes back with it, or plain on request.
        let styled = NSAttributedString(string: "Bold move", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
        let rtf = styled.rtf(from: NSRange(location: 0, length: styled.length), documentAttributes: [:])
        copy("Bold move", rtf: rtf, html: "<b>Bold move</b>")
        let rich = store.items.first
        report("formatted text is kept with its formatting",
               rich?.isRich == true && rich.flatMap { store.url(forClip: $0.rtfFile) }.map { fm.fileExists(atPath: $0.path) } == true)
        if let rich {
            store.copy(rich, to: pasteboard)
            let withFormatting = pasteboard.types ?? []
            store.copy(rich, plain: true, to: pasteboard)
            let plainTypes = pasteboard.types ?? []
            report("it pastes back with formatting, or as plain text on request",
                   withFormatting.contains(.rtf) && withFormatting.contains(.html) && withFormatting.contains(.string)
                       && !plainTypes.contains(.rtf) && !plainTypes.contains(.html) && plainTypes.contains(.string))
            let decoded = pasteboard.string(forType: .string)
            store.copy(rich, to: pasteboard)
            let font = pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }?
                .attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            report("the formatting survives the round trip",
                   decoded == "Bold move" && font?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        }

        // The same text copied plain, then formatted, is one item that gains the formatting.
        copy("Same words")
        copy("Same words", rtf: rtf)
        let same = store.items.filter { $0.text == "Same words" }
        report("copying the same text again updates one item", same.count == 1 && same.first?.isRich == true)

        // Colours.
        let colors: [(String, ClipColor?)] = [
            ("#1E90FF", ClipColor(red: 30 / 255, green: 144 / 255, blue: 1)),
            ("#abc", ClipColor(red: 0xAA / 255, green: 0xBB / 255, blue: 0xCC / 255)),
            ("#FF000080", ClipColor(red: 1, green: 0, blue: 0, alpha: 128 / 255)),
            ("rgb(255, 128, 0)", ClipColor(red: 1, green: 128 / 255, blue: 0)),
            ("rgba(0 128 255 / 50%)", ClipColor(red: 0, green: 128 / 255, blue: 1, alpha: 0.5)),
            ("hsl(120, 100%, 50%)", ClipColor(red: 0, green: 1, blue: 0)),
            ("hsla(240deg 100% 50% / 0.25)", ClipColor(red: 0, green: 0, blue: 1, alpha: 0.25)),
            ("#12345", nil), ("#zzzzzz", nil), ("beaded", nil), ("rgb(300, 0, 0)", nil), ("hsl(120, 100, 50)", nil),
        ]
        func close(_ a: ClipColor?, _ b: ClipColor?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return [a.red - b.red, a.green - b.green, a.blue - b.blue, a.alpha - b.alpha].allSatisfy { abs($0) < 0.003 }
        }
        let wrong = colors.filter { !close(ClipColor(parsing: $0.0), $0.1) }.map(\.0)
        report("colours are recognised in hex, rgb() and hsl(); other text isn't", wrong.isEmpty,
               wrong.isEmpty ? "" : "wrong: " + wrong.joined(separator: ", "))
        report("a colour converts to hex and rgb",
               ClipColor(parsing: "rgb(30, 144, 255)")?.hexString == "#1E90FF"
                   && ClipColor(parsing: "#1E90FF80")?.rgbString == "rgba(30, 144, 255, 0.5)")
        copy("#1E90FF")
        copy("A sentence mentioning #1E90FF")
        report("a copied colour shows as a swatch, a sentence doesn't",
               store.items.first { $0.text == "#1E90FF" }?.color != nil
                   && store.items.first { $0.text == "A sentence mentioning #1E90FF" }?.color == nil)

        // Pins: pinned items come first and survive trimming and clearing.
        if let colour = store.items.first(where: { $0.text == "#1E90FF" }) { store.togglePin(colour) }
        copy("Newest copy")
        let browser = ClipboardBrowserState()
        let order = browser.filtered(store.items).map { $0.text ?? "" }
        report("pinned items are listed first", order.first == "#1E90FF" && order.dropFirst().first == "Newest copy",
               order.prefix(3).joined(separator: ", "))
        browser.pinnedOnly = true
        report("“pinned only” shows just those", browser.filtered(store.items).map(\.text) == ["#1E90FF"])
        let richFile = store.items.first { $0.text == "Bold move" }.flatMap { store.url(forClip: $0.rtfFile) }
        store.clearHistory()
        report("clearing keeps pinned items and deletes the others' files",
               store.items.map(\.text) == ["#1E90FF"] && richFile.map { !fm.fileExists(atPath: $0.path) } == true)

        // Exclusions: copies from excluded apps, concealed copies and NotchShelf's own are skipped.
        let settings = AppSettings.shared
        let saved = settings.clipboardExcludedApps
        settings.clipboardExcludedApps = saved + ["com.example.secrets"]
        let excluded = !store.shouldCapture(types: [.string], from: "com.example.secrets")
        let allowed = store.shouldCapture(types: [.string], from: "com.apple.TextEdit")
        let concealed = !store.shouldCapture(types: [.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")], from: nil)
            || !settings.ignoreConcealed
        let own = !store.shouldCapture(types: [.string, ClipboardStore.ownType], from: nil)
        settings.clipboardExcludedApps = saved
        report("copies from excluded apps, passwords and NotchShelf itself aren't kept",
               excluded && allowed && concealed && own)
    }
}
