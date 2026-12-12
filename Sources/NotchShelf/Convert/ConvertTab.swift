import AVFoundation
import SwiftUI

/// The Convert tool: a notch tab where files are dropped, a target is picked, options are set,
/// and jobs are watched. The same conversions are in the shelf's right-click menu.
@MainActor
final class ConvertTool: NotchTool {
    @Published var files: [URL] = []
    @Published var selectedID: String?
    @Published var options = ConvertOptions()
    @Published var problem: String?

    init() {
        super.init(id: "convert", title: "Convert", symbol: "arrow.triangle.2.circlepath",
                   summary: "Convert documents, PDFs, images, video, audio, data and archives, on this Mac.")
    }

    func registerShortcuts() {
        ShortcutCenter.shared.register(.init(
            id: "convert.data", title: "Open the Data workspace", defaultShortcut: nil,
            isActive: { [weak self] in self?.isRunning ?? false },
            handler: { DataWorkspace.shared.show() }))
    }

    override func makeSettings() -> AnyView? { AnyView(ConvertSettings()) }

    var available: [Conversion] { ConvertRegistry.available(for: files) }

    var selected: Conversion? {
        guard let selectedID else { return nil }
        return available.first { $0.id == selectedID }
    }

    func add(_ urls: [URL]) {
        let new = urls.filter { !files.contains($0) }
        guard !new.isEmpty else { return }
        files += new
        problem = nil
        if let selectedID, !available.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
    }

    func remove(_ url: URL) {
        files.removeAll { $0 == url }
        if let selectedID, !available.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
    }

    /// The menu last opened from the tab, kept alive (with the items that carry the choice) until
    /// the next one opens.
    private(set) var openMenu: NSMenu?

    /// Opens a picker's menu at the pointer: a native menu, so long lists get grouped headings.
    func showMenu(_ conversions: [Conversion], at point: NSPoint = NSEvent.mouseLocation) {
        let menu = ShelfMenu.conversionMenu(conversions, checked: selectedID) { [weak self] conversion in
            self?.choose(conversion)
        }
        openMenu = menu
        let notch = AppModel.shared.notch
        notch.lockInteraction()
        menu.popUp(positioning: nil, at: point, in: nil)
        notch.unlockInteraction()
    }

    func choose(_ conversion: Conversion) {
        selectedID = conversion.id
        problem = nil
    }

    func clear() {
        files = []
        selectedID = nil
        problem = nil
    }

    func run() {
        guard let conversion = selected else { return }
        // Fields shown in the tab are filled in there; the rest use their defaults.
        for field in conversion.asks {
            switch field {
            case .password where options.password.isEmpty: problem = "Type a password"; return
            case .pages where options.pages.trimmingCharacters(in: .whitespaces).isEmpty: problem = "Type the pages"; return
            case .targetMB where (options.targetMB ?? 0) <= 0: problem = "Type a size in MB"; return
            case .size where (options.maxPixels ?? 0) <= 0: problem = "Type a size in pixels"; return
            case .trim where options.trimStart == nil && options.trimEnd == nil: problem = "Type a start or an end"; return
            default: break
            }
        }
        problem = nil
        let shownAll = conversion.asks.allSatisfy(conversion.fields.contains)
        ConvertQueue.shared.start(conversion, files: files, options: options, askForMissing: !shownAll)
    }
}

// MARK: - Tab

struct ConvertTabView: View {
    @ObservedObject var tool: ConvertTool
    @ObservedObject var queue = ConvertQueue.shared
    @ObservedObject var vm: NotchViewModel
    @ObservedObject private var shelf = AppModel.shared.shelf
    /// How tall the format buttons are when they wrap, measured as they're laid out.
    @LocalState private var chipsHeight: CGFloat = 22

    var body: some View {
        // The side cards keep a fixed width and the middle one takes what's left; nothing in it
        // may insist on more, or the row spills out of the notch on both sides.
        HStack(spacing: 12) {
            WidgetCard { filesCard }.frame(width: 170)
            WidgetCard { convertCard }.frame(minWidth: 0, maxWidth: .infinity)
            WidgetCard { jobsCard }.frame(width: 164)
        }
    }

    // MARK: Files

    private var dropTargeted: Bool { vm.dropZone == .convert }

    private var filesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            ToolTileHeader(symbol: "doc.on.doc", title: tool.files.isEmpty ? "Files" : "\(tool.files.count) file\(tool.files.count == 1 ? "" : "s")") {
                if !tool.files.isEmpty {
                    Button("Clear", action: tool.clear)
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            if tool.files.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.down.doc").font(.system(size: 20, weight: .medium))
                    Text("Drop files here").font(.system(size: 11, weight: .semibold))
                    Text("Or right-click files on the Shelf and choose Convert to.")
                        .font(.system(size: 9.5)).multilineTextAlignment(.center).opacity(0.55)
                }
                .foregroundStyle(.white.opacity(dropTargeted ? 1 : 0.75))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    .foregroundStyle(dropTargeted ? Color.accentColor : .white.opacity(0.2)))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(tool.files.prefix(4), id: \.self) { url in
                        HStack(spacing: 6) {
                            FileThumbnail(url: url, size: 18)
                            Text(url.lastPathComponent).font(.system(size: 10.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(.white.opacity(0.85))
                            Spacer(minLength: 0)
                            RemoveFileButton { tool.remove(url) }
                        }
                    }
                    if tool.files.count > 4 {
                        Text("and \(tool.files.count - 4) more").font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.5))
                    }
                    Spacer(minLength: 0)
                    Text(dropTargeted ? "Drop to add" : "Drop more files to add them")
                        .font(.system(size: 9)).foregroundStyle(dropTargeted ? Color.accentColor : .white.opacity(0.4))
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            if !shelfSelection.isEmpty, shelfSelection != tool.files {
                Button { tool.add(shelfSelection) } label: {
                    Label("Add the Shelf's selection (\(shelfSelection.count))", systemImage: "tray.full")
                        .font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var shelfSelection: [URL] {
        shelf.items.filter { shelf.selection.contains($0.id) }.map(\.url)
    }

    // MARK: Convert

    private var convertCard: some View {
        let available = tool.available
        let formats = available.filter { $0.kind == .format }
        let tools = available.filter { $0.kind == .tool }
        return VStack(alignment: .leading, spacing: 7) {
            ToolTileHeader(symbol: "arrow.triangle.2.circlepath", title: "Convert") {
                // The tools menu sits here, always in sight, beside the Data workspace (just its
                // icon while the menu is showing).
                let showsTools = !tool.files.isEmpty && !tools.isEmpty
                HStack(spacing: 8) {
                    if showsTools { toolsChip(tools) }
                    Button { DataWorkspace.shared.show() } label: {
                        if showsTools {
                            Image(systemName: "curlybraces.square").font(.system(size: 11, weight: .medium))
                        } else {
                            Label("Data workspace", systemImage: "curlybraces.square").font(.system(size: 9.5, weight: .medium))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.55))
                    .help("Data workspace: convert and tidy JSON, YAML, CSV and more as you type")
                }
            }
            if tool.files.isEmpty {
                Text("Documents, PDFs, images, video, audio, data and archives. Everything happens on this Mac.")
                    .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 0)
            } else if available.isEmpty {
                Text("Nothing converts these files together. Try them one kind at a time.")
                    .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 0)
            } else {
                if !formats.isEmpty { choices(formats) }
                if let conversion = tool.selected {
                    options(for: conversion)
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        if let problem = tool.problem {
                            Text(problem).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.orange)
                        } else if let missing = conversion.missingEngine {
                            Text("Needs \(missing.name)").font(.system(size: 9.5, weight: .medium)).foregroundStyle(.orange)
                        } else if let note = conversion.note {
                            Text(note).font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Button(action: tool.run) {
                            // The full name when it fits, else just "Convert".
                            ViewThatFits(in: .horizontal) {
                                runLabel(runTitle(conversion))
                                runLabel(conversion.missingEngine == nil ? "Convert" : runTitle(conversion))
                            }
                        }
                        .buttonStyle(.plain)
                        .layoutPriority(1)
                        .help(runTitle(conversion))
                    }
                } else {
                    Text(formats.isEmpty ? "Pick a tool from the Tools menu." : tools.isEmpty ? "Pick a format." : "Pick a format, or a tool from the Tools menu.")
                        .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func runLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .bold))
            .lineLimit(1)
            .padding(.horizontal, 14).frame(height: 26)
            .background(Color.accentColor, in: Capsule())
            .foregroundStyle(.white)
            .fixedSize()
    }

    /// What the Convert button says: the conversion it runs, so a choice left over from before
    /// can't run unnoticed.
    private func runTitle(_ conversion: Conversion) -> String {
        if let missing = conversion.missingEngine { return "Get \(missing.name)…" }
        let title = conversion.title.replacingOccurrences(of: "…", with: "")
        return conversion.kind == .format ? "Convert to \(title)" : title
    }

    /// Every format is a button of its own, so the one you want is always in sight and a click
    /// away. Three rows (two when the choice has options to show), and they scroll when there
    /// are more.
    private func choices(_ formats: [Conversion]) -> some View {
        let rows: CGFloat = tool.selected?.fields.isEmpty == false ? 2 : 3
        let limit = rows * 22 + (rows - 1) * 5
        let scrolls = chipsHeight > limit + 0.5
        return ScrollView(.vertical) {
            ChipFlow(spacing: 5, lineSpacing: 5) {
                ForEach(formats) { formatChip($0) }
            }
            .padding(.trailing, scrolls ? 10 : 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chipsHeight = $0 }
        }
        .scrollIndicators(scrolls ? .visible : .never)
        .scrollDisabled(!scrolls)
        .frame(height: min(max(chipsHeight, 22), limit))
    }

    private func formatChip(_ conversion: Conversion) -> some View {
        let selected = tool.selectedID == conversion.id
        return Button { tool.choose(conversion) } label: {
            Text(conversion.title)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .chip(selected: selected, dimmed: conversion.missingEngine != nil)
        }
        .buttonStyle(.plain)
        .help(conversion.missingEngine.map { "Needs \($0.name)" } ?? conversion.note ?? conversion.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The tools menu, named after the tool in use.
    private func toolsChip(_ tools: [Conversion]) -> some View {
        let current = tools.first { $0.id == tool.selectedID }
        return Button { tool.showMenu(tools) } label: {
            HStack(spacing: 4) {
                Image(systemName: current?.symbol ?? "wrench.and.screwdriver").font(.system(size: 9, weight: .semibold))
                Text(current?.title ?? "Tools").font(.system(size: 10, weight: .semibold))
                    .lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6)
            }
            .chip(selected: current != nil, dimmed: current?.missingEngine != nil, height: 19)
        }
        .buttonStyle(.plain)
        .layoutPriority(-1)
        .help(current?.title ?? "Tools for these files")
    }

    // MARK: Options

    @ViewBuilder
    private func options(for conversion: Conversion) -> some View {
        let fields = conversion.fields
        if !fields.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], alignment: .leading, spacing: 6) {
                ForEach(fields, id: \.self) { field in
                    optionView(field)
                }
            }
        }
    }

    @ViewBuilder
    private func optionView(_ field: ConvertOptions.Field) -> some View {
        switch field {
        case .quality:
            labelled("Quality \(Int(tool.options.quality * 100))%") {
                Slider(value: $tool.options.quality, in: 0.3...1).controlSize(.mini)
            }
        case .size:
            labelled("Longest side (px)") { numberField("1600", value: Binding(get: { tool.options.maxPixels.map(Double.init) }, set: { tool.options.maxPixels = $0.map { Int($0) } })) }
        case .dpi:
            labelled("Resolution") { choice($tool.options.dpi, [(72, "72 dpi"), (150, "150 dpi"), (300, "300 dpi")]) }
        case .videoHeight:
            labelled("Size") {
                choice(Binding(get: { tool.options.videoHeight ?? 0 }, set: { tool.options.videoHeight = $0 == 0 ? nil : $0 }),
                       [(0, "Original"), (2160, "4K"), (1080, "1080p"), (720, "720p"), (480, "480p")])
            }
        case .targetMB:
            labelled("Under (MB)") { numberField("25", value: $tool.options.targetMB) }
        case .trim:
            labelled("Trim (start – end)") {
                HStack(spacing: 4) {
                    timeField("0:00", value: $tool.options.trimStart)
                    timeField("end", value: $tool.options.trimEnd)
                }
            }
        case .speed:
            labelled("Speed") { choice($tool.options.speed, [(0.5, "0.5×"), (1, "1×"), (1.5, "1.5×"), (2, "2×")]) }
        case .everySeconds:
            labelled("Every (seconds)") { numberField("5", value: Binding(get: { tool.options.everySeconds }, set: { tool.options.everySeconds = $0 ?? 5 })) }
        case .atSeconds:
            labelled("At (time)") { timeField("0:05", value: Binding(get: { tool.options.atSeconds }, set: { tool.options.atSeconds = $0 ?? 0 })) }
        case .audioBitrate:
            labelled("Bitrate") { choice($tool.options.audioBitrate, [(96, "96 kbps"), (128, "128 kbps"), (192, "192 kbps"), (256, "256 kbps"), (320, "320 kbps")]) }
        case .sampleRate:
            labelled("Sample rate") {
                choice(Binding(get: { tool.options.sampleRate ?? 0 }, set: { tool.options.sampleRate = $0 == 0 ? nil : $0 }),
                       [(0, "Original"), (44_100, "44.1 kHz"), (48_000, "48 kHz")])
            }
        case .mono:
            NotchToggle(title: "Mono", isOn: $tool.options.mono)
        case .indent:
            labelled("Indent") { choice($tool.options.indent, [("  ", "2 spaces"), ("    ", "4 spaces"), ("\t", "Tabs")]) }
        case .sortKeys:
            NotchToggle(title: "Sort keys", isOn: $tool.options.sortKeys)
        case .password:
            labelled("Password") {
                SecureField("Password", text: $tool.options.password).textFieldStyle(.roundedBorder).controlSize(.small)
            }
        case .pages:
            labelled("Pages, in order") {
                TextField("1-3, 5, 8-", text: $tool.options.pages).textFieldStyle(.roundedBorder).controlSize(.small)
            }
        case .shiftSeconds:
            labelled("Move by (seconds)") { numberField("-1.5", value: Binding(get: { tool.options.shiftSeconds }, set: { tool.options.shiftSeconds = $0 ?? 0 })) }
        case .fadeSeconds:
            labelled("Fade (seconds)") { numberField("2", value: Binding(get: { tool.options.fadeSeconds }, set: { tool.options.fadeSeconds = $0 ?? 2 })) }
        case .voice:
            labelled("Voice") {
                let voices = SpeechFileWriter.voices().prefix(30)
                choice(Binding(get: { tool.options.voice ?? "" }, set: { tool.options.voice = $0.isEmpty ? nil : $0 }),
                       [("", "Best (\(voices.first.map(SpeechFileWriter.label) ?? "system"))")] + voices.map { ($0.identifier, SpeechFileWriter.label($0)) })
            }
        case .scale:
            EmptyView()
        }
    }

    private func labelled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
            content()
        }
    }

    private func choice<T: Hashable>(_ selection: Binding<T>, _ items: [(T, String)]) -> some View {
        Picker("", selection: selection) {
            ForEach(items, id: \.0) { Text($0.1).tag($0.0) }
        }
        .labelsHidden()
        .controlSize(.small)
    }

    private func numberField(_ placeholder: String, value: Binding<Double?>) -> some View {
        TextField(placeholder, text: Binding(
            get: { value.wrappedValue.map { $0.formatted(.number.grouping(.never)) } ?? "" },
            set: { value.wrappedValue = Double($0.replacingOccurrences(of: ",", with: ".")) }))
            .textFieldStyle(.roundedBorder).controlSize(.small)
    }

    private func timeField(_ placeholder: String, value: Binding<Double?>) -> some View {
        TextField(placeholder, text: Binding(
            get: { value.wrappedValue.map { Subtitles.stamp($0, comma: false).replacingOccurrences(of: "^00:", with: "", options: .regularExpression) } ?? "" },
            set: { text in
                let t = text.trimmingCharacters(in: .whitespaces)
                value.wrappedValue = t.isEmpty ? nil : (t.contains(":") ? Subtitles.time(t) : Double(t))
            }))
            .textFieldStyle(.roundedBorder).controlSize(.small)
    }

    // MARK: Jobs

    private var jobsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            ToolTileHeader(symbol: "clock.arrow.circlepath", title: "Jobs") {
                if queue.jobs.contains(where: { !$0.isRunning }) {
                    Button("Clear") { queue.clearFinished() }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            if queue.jobs.isEmpty {
                Text("Conversions show here while they run. Results go on the Shelf, next to the originals.")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
            }
            ForEach(queue.jobs.prefix(4)) { job in
                JobRow(job: job)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct JobRow: View {
    let job: ConvertQueue.Job

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                icon
                Text(job.title).font(.system(size: 10, weight: .semibold)).lineLimit(1).foregroundStyle(.white.opacity(0.85))
                Spacer(minLength: 2)
                if job.isRunning {
                    Button { ConvertQueue.shared.cancel(job.id) } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                    .help("Cancel")
                }
            }
            switch job.state {
            case .running:
                ProgressView(value: job.progress).progressViewStyle(.linear).controlSize(.mini)
            case .done(let urls):
                if let first = urls.first {
                    Button { NSWorkspace.shared.activateFileViewerSelecting(urls) } label: {
                        Text(urls.count == 1 ? first.lastPathComponent : "\(urls.count) files")
                            .font(.system(size: 9)).lineLimit(1).truncationMode(.middle).foregroundStyle(.white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                    .help("Show in Finder")
                } else {
                    Text("Copied").font(.system(size: 9)).foregroundStyle(.white.opacity(0.5))
                }
            case .failed(let why):
                Text(why).font(.system(size: 9)).lineLimit(2).foregroundStyle(.orange.opacity(0.9))
            case .cancelled:
                Text("Cancelled").font(.system(size: 9)).foregroundStyle(.white.opacity(0.4))
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch job.state {
        case .running: ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 10, height: 10)
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange)
        case .cancelled: Image(systemName: "xmark.circle").font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
        }
    }
}

// MARK: - Settings

private struct ConvertSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @LocalState private var refresh = 0

    var body: some View {
        let _ = refresh
        Toggle("Use Pages, Keynote and Numbers for Office files", isOn: $settings.convertUseIWork)
        Text("They give the best free results for Word, PowerPoint and Excel files. macOS asks once per app before NotchShelf can use it. Nothing is uploaded.")
            .font(.caption)
            .foregroundStyle(.secondary)
        ForEach([ConvertEngine.pages, .keynote, .numbers, .libreOffice, .ffmpeg], id: \.self) { engine in
            EngineRow(engine: engine)
        }
        LabeledContent("Open the Data workspace") { ShortcutRecorder(actionID: "convert.data") }
        Text("Right-click files on the Shelf and choose Convert to or Tools. Results are saved next to the originals and never replace them.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .onAppear { refresh += 1 }
    }
}

private struct EngineRow: View {
    let engine: ConvertEngine

    var body: some View {
        let installed: Bool = {
            switch engine {
            case .pages, .keynote, .numbers: return IWork.app(for: engine) != nil
            case .libreOffice: return LibreOffice.executable != nil
            case .ffmpeg: return FFmpeg.executable != nil
            case .builtIn: return true
            }
        }()
        HStack(spacing: 8) {
            Image(systemName: installed ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(installed ? .green : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(engine.name)
                Text(Self.covers[engine] ?? "").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !installed {
                if engine == .ffmpeg, FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew") || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/brew") {
                    Button("Copy Install Command") {
                        ConvertUI.copy("brew install ffmpeg")
                        HUDCenter.shared.message("Copied. Paste it in Terminal", symbol: "terminal")
                    }
                } else if let url = engine.getURL {
                    Button("Get…") { NSWorkspace.shared.open(url) }
                }
            } else {
                Text("Installed").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static let covers: [ConvertEngine: String] = [
        .pages: "Word and Pages documents",
        .keynote: "PowerPoint and Keynote decks, slide images and videos",
        .numbers: "Excel and Numbers spreadsheets",
        .libreOffice: "Old .doc, .ppt and .xls files, and OpenDocument files",
        .ffmpeg: "WebM, MKV, AVI, MP3 and Ogg",
    ]
}

/// The × beside a file: small to look at, with a 22-point target that lights up on hover.
private struct RemoveFileButton: View {
    let action: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white.opacity(hovering ? 0.9 : 0.4))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.14 : 0)).frame(width: 18, height: 18))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The target reaches into the card's margin, so the file name keeps its room.
        .padding(.trailing, -7)
        .onHover { hovering = $0 }
        .help("Remove from the list")
    }
}

private extension View {
    /// A choice in the Convert tab: a capsule, filled with the highlight colour when chosen.
    func chip(selected: Bool, dimmed: Bool, height: CGFloat = 22) -> some View {
        padding(.horizontal, 9).frame(height: height)
            .background(selected ? Color.accentColor : Color.white.opacity(0.1), in: Capsule())
            .foregroundStyle(.white.opacity(dimmed ? 0.5 : 1))
            .contentShape(Capsule())
    }
}

/// Lays its views out left to right and wraps onto new rows, like words in a paragraph. A view
/// wider than the row is narrowed to fit (its text is cut short).
struct ChipFlow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = proposal.width ?? rows.map { $0.last.map { $0.x + $0.size.width } ?? 0 }.max() ?? 0
        return CGSize(width: width, height: rows.last.map { ($0.first?.y ?? 0) + ($0.map(\.size.height).max() ?? 0) } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            for item in row {
                subviews[item.index].place(at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + item.y),
                                           proposal: ProposedViewSize(item.size))
            }
        }
    }

    private struct Placed { let index: Int; let x: CGFloat; let y: CGFloat; let size: CGSize }

    private func arrange(width: CGFloat, subviews: Subviews) -> [[Placed]] {
        var rows: [[Placed]] = []
        var row: [Placed] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: size.height)); size.width = min(size.width, width) }
            if !row.isEmpty, x + size.width > width {
                rows.append(row)
                row = []
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            row.append(Placed(index: index, x: x, y: y, size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }
}
