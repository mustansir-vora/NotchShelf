import AppKit
import AVFoundation

/// The small pieces of UI conversions need: asking for a password or a page range, explaining
/// a missing engine, and copying a result.
@MainActor
enum ConvertUI {
    /// Set by the self-test to catch what would be copied, so the real clipboard is left alone.
    static var copyInterceptor: ((String) -> Void)?

    static func copy(_ text: String) {
        if let copyInterceptor { copyInterceptor(text); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Says what to install for a conversion, with a button that gets it.
    static func explainMissing(_ engine: ConvertEngine, for conversion: Conversion) {
        let alert = NSAlert()
        alert.messageText = "\(conversion.title) needs \(engine.name)"
        alert.informativeText = engine.getHint
        let hasBrew = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew") || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/brew")
        enum Choice { case copyCommand, open, settings }
        var choices: [Choice] = []
        if [.pages, .keynote, .numbers].contains(engine), !AppSettings.shared.convertUseIWork {
            alert.addButton(withTitle: "Open Settings"); choices.append(.settings)
        } else if engine == .ffmpeg, hasBrew {
            alert.addButton(withTitle: "Copy Install Command"); choices.append(.copyCommand)
            alert.addButton(withTitle: "Open Download Page"); choices.append(.open)
        } else if engine.getURL != nil {
            alert.addButton(withTitle: "Get \(engine.name)"); choices.append(.open)
        }
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard index >= 0, index < choices.count else { return }
        switch choices[index] {
        case .copyCommand:
            copy("brew install ffmpeg")
            HUDCenter.shared.message("Copied. Paste it in Terminal", symbol: "terminal")
        case .open:
            if let url = engine.getURL { NSWorkspace.shared.open(url) }
        case .settings:
            AppModel.shared.showSettings()
        }
    }

    /// Asks for the options a conversion can't do without. Returns nil when cancelled.
    static func ask(_ fields: [ConvertOptions.Field], for conversion: Conversion, options: ConvertOptions) -> ConvertOptions? {
        guard !fields.isEmpty else { return options }
        let alert = NSAlert()
        alert.messageText = conversion.title.replacingOccurrences(of: "…", with: "")
        alert.informativeText = conversion.note ?? ""
        alert.addButton(withTitle: "Convert")
        alert.addButton(withTitle: "Cancel")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        var readers: [(inout ConvertOptions) -> String?] = []

        func field(_ label: String, placeholder: String, value: String = "", secure: Bool = false) -> NSTextField {
            let text: NSTextField = secure ? NSSecureTextField() : NSTextField()
            text.placeholderString = placeholder
            text.stringValue = value
            text.translatesAutoresizingMaskIntoConstraints = false
            text.widthAnchor.constraint(equalToConstant: 260).isActive = true
            let caption = NSTextField(labelWithString: label)
            caption.font = .systemFont(ofSize: 11)
            caption.textColor = .secondaryLabelColor
            stack.addArrangedSubview(caption)
            stack.addArrangedSubview(text)
            return text
        }
        func number(_ text: NSTextField) -> Double? {
            Double(text.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        }
        func time(_ text: NSTextField) -> Double? {
            let value = text.stringValue.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { return nil }
            return value.contains(":") ? Subtitles.time(value) : Double(value)
        }

        for item in fields {
            switch item {
            case .password:
                let text = field("Password", placeholder: "Password", secure: true)
                readers.append { o in
                    o.password = text.stringValue
                    return text.stringValue.isEmpty ? "Type a password" : nil
                }
            case .pages:
                let text = field("Pages, in the order you want them", placeholder: "1-3, 5, 8-")
                readers.append { o in
                    o.pages = text.stringValue
                    return text.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? "Type the pages to keep" : nil
                }
            case .size:
                let text = field("Longest side, in pixels", placeholder: "1600")
                readers.append { o in
                    guard let n = number(text), n >= 8, n <= 20_000 else { return "Type a size between 8 and 20000 pixels" }
                    o.maxPixels = Int(n)
                    return nil
                }
            case .targetMB:
                let text = field("Largest file size, in MB", placeholder: "25", value: options.targetMB.map { $0.formatted() } ?? "25")
                readers.append { o in
                    guard let n = number(text), n > 0 else { return "Type a size in MB" }
                    o.targetMB = n
                    return nil
                }
            case .trim:
                let start = field("Start (seconds, or minutes:seconds)", placeholder: "0:00")
                let end = field("End (leave empty for the end)", placeholder: "1:30")
                readers.append { o in
                    if !start.stringValue.isEmpty, time(start) == nil { return "The start isn't a time" }
                    if !end.stringValue.isEmpty, time(end) == nil { return "The end isn't a time" }
                    o.trimStart = time(start)
                    o.trimEnd = time(end)
                    if let s = o.trimStart, let e = o.trimEnd, e <= s { return "The end must come after the start" }
                    if o.trimStart == nil && o.trimEnd == nil { return "Type a start or an end" }
                    return nil
                }
            case .everySeconds:
                let text = field("Every how many seconds", placeholder: "5", value: options.everySeconds.formatted())
                readers.append { o in
                    guard let n = number(text), n >= 0.1 else { return "Type a number of seconds" }
                    o.everySeconds = n
                    return nil
                }
            case .atSeconds:
                let text = field("Time (seconds, or minutes:seconds)", placeholder: "0:05")
                readers.append { o in
                    guard let n = time(text), n >= 0 else { return "Type a time" }
                    o.atSeconds = n
                    return nil
                }
            case .shiftSeconds:
                let text = field("Seconds to move them (negative is earlier)", placeholder: "-1.5")
                readers.append { o in
                    guard let n = number(text) else { return "Type a number of seconds" }
                    o.shiftSeconds = n
                    return nil
                }
            case .fadeSeconds:
                let text = field("Fade length, in seconds", placeholder: "2", value: options.fadeSeconds.formatted())
                readers.append { o in
                    guard let n = number(text), n > 0 else { return "Type a number of seconds" }
                    o.fadeSeconds = n
                    return nil
                }
            default:
                break
            }
        }
        stack.layoutSubtreeIfNeeded()
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        alert.accessoryView = stack
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = stack.arrangedSubviews.first { $0 is NSTextField && ($0 as! NSTextField).isEditable }

        while true {
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            var filled = options
            if let problem = readers.lazy.compactMap({ $0(&filled) }).first {
                alert.informativeText = problem
                continue
            }
            return filled
        }
    }
}
