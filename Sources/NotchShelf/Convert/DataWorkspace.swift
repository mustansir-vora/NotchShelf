import AppKit
import SwiftUI

/// A small window with text in on the left and the converted text on the right, updated as you
/// type: JSON, YAML, TOML, XML, CSV, Markdown, encodings, hashes and the rest of the text tools.
@MainActor
final class DataWorkspace: NSObject, NSWindowDelegate {
    static let shared = DataWorkspace()
    private var window: NSWindow?
    let model = DataWorkspaceModel()

    func show(text: String? = nil) {
        if let text { model.input = text }
        if window == nil {
            let hosting = NSHostingController(rootView: DataWorkspaceView(model: model))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Data Workspace"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 880, height: 520))
            window.contentMinSize = NSSize(width: 620, height: 320)
            window.setFrameAutosaveName("DataWorkspace")
            window.delegate = self
            if window.frame.origin == .zero { window.center() }
            self.window = window
        }
        AppModel.shared.notch.collapse()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func close() { window?.close() }
}

@MainActor
final class DataWorkspaceModel: ObservableObject {
    @Published var input = "" { didSet { schedule() } }
    @Published var transformID = "json.pretty" { didSet { schedule() } }
    @Published private(set) var output = ""
    @Published private(set) var error: String?
    @Published private(set) var detected: FileKind?
    private var work: Task<Void, Never>?

    var transform: TextTransform? { TextTransform.find(transformID) }

    private func schedule() {
        work?.cancel()
        let text = input
        let id = transformID
        work = Task { [weak self] in
            // Large inputs wait a moment so typing stays smooth.
            if text.utf8.count > 50_000 { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { () -> (FileKind?, Result<String, Error>) in
                let kind = TextSniffer.kind(of: text)
                guard !text.isEmpty, let transform = TextTransform.find(id) else { return (kind, .success("")) }
                do { return (kind, .success(try transform.apply(text))) } catch { return (kind, .failure(error)) }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.detected = result.0
            switch result.1 {
            case .success(let text): self.output = text; self.error = nil
            case .failure(let error): self.error = error.localizedDescription
            }
        }
    }

    func useOutput() {
        guard !output.isEmpty else { return }
        input = output
    }

    func copyOutput() {
        guard !output.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output, forType: .string)
        HUDCenter.shared.message("Copied")
    }

    func paste() {
        if let text = NSPasteboard.general.string(forType: .string) { input = text }
    }

    func save() {
        guard !output.isEmpty else { return }
        let panel = NSSavePanel()
        let ext: String = {
            switch transformID {
            case let id where id.hasPrefix("json") || id == "to.json" || id == "jwt": return "json"
            case "to.yaml": return "yaml"
            case "to.toml": return "toml"
            case "to.xml": return "xml"
            case "to.plist": return "plist"
            case "to.csv", "vcard.csv", "ics.csv": return "csv"
            case "to.tsv": return "tsv"
            case "to.jsonl": return "jsonl"
            case "to.mdtable", "html.md": return "md"
            case "to.htmltable", "md.html": return "html"
            case "to.sql": return "sql"
            case "csv.vcard": return "vcf"
            case "csv.ics": return "ics"
            case "srt.vtt": return "vtt"
            case "vtt.srt": return "srt"
            default: return "txt"
            }
        }()
        panel.nameFieldStringValue = "Converted.\(ext)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? output.write(to: url, atomically: true, encoding: .utf8)
    }
}

struct DataWorkspaceView: View {
    @ObservedObject var model: DataWorkspaceModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Input").font(.headline)
                if let kind = model.detected {
                    Text("looks like \(Self.name(kind))").font(.caption).foregroundStyle(.secondary)
                }
                Button("Paste", action: model.paste).controlSize(.small)
                Spacer()
                Picker("Convert", selection: $model.transformID) {
                    ForEach(TextTransform.Group.allCases, id: \.self) { group in
                        Section(group.rawValue) {
                            ForEach(TextTransform.all.filter { $0.group == group }) { transform in
                                Text(transform.title).tag(transform.id)
                            }
                        }
                    }
                }
                .frame(width: 280)
                Button(action: model.useOutput) { Image(systemName: "arrow.left") }
                    .help("Use the result as the input")
                    .disabled(model.output.isEmpty)
                Button("Copy", action: model.copyOutput).keyboardShortcut("c", modifiers: [.command, .shift]).disabled(model.output.isEmpty)
                Button("Save…", action: model.save).disabled(model.output.isEmpty)
            }
            .padding(10)
            Divider()
            HStack(spacing: 0) {
                editor(text: $model.input, editable: true)
                Divider()
                editor(text: .constant(model.output), editable: false)
                    .opacity(model.error == nil ? 1 : 0.45)
            }
            Divider()
            HStack(spacing: 6) {
                if let error = model.error {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.callout).textSelection(.enabled)
                } else if !model.input.isEmpty {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("\(model.output.count.formatted()) characters").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Paste or type on the left. Nothing leaves this Mac.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
        }
    }

    private func editor(text: Binding<String>, editable: Bool) -> some View {
        TextEditor(text: text)
            .font(.system(size: 12, design: .monospaced))
            .scrollContentBackground(.hidden)
            .background(Color(nsColor: .textBackgroundColor))
            .disabled(!editable && false)
            .autocorrectionDisabled()
    }

    static func name(_ kind: FileKind) -> String {
        switch kind {
        case .json: return "JSON"
        case .jsonLines: return "JSON Lines"
        case .yaml: return "YAML"
        case .toml: return "TOML"
        case .xml: return "XML"
        case .plist: return "a property list"
        case .csv: return "CSV"
        case .tsv: return "TSV"
        case .markdown: return "Markdown"
        case .html: return "HTML"
        case .vcard: return "contacts (vCard)"
        case .icalendar: return "a calendar"
        case .srt: return "SRT subtitles"
        case .vtt: return "WebVTT subtitles"
        default: return "text"
        }
    }
}
