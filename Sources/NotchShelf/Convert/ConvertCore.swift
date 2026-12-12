import AppKit
import UniformTypeIdentifiers

// The conversion system: what a file is, which engines can convert it, one registry of
// conversions that the shelf menu, the Convert tab, the clipboard and the Data workspace all
// read from, and one queue that runs the jobs with progress and cancel.

// MARK: - What a file is

enum FileKind: String, CaseIterable, Sendable {
    case image, rawImage, svg, animatedImage, pdf
    case wordDoc, pagesDoc, html, webArchive, markdown, plainText, epub
    case presentation, keynote, spreadsheet, legacySpreadsheet, numbers
    case csv, tsv, json, jsonLines, yaml, toml, xml, plist, vcard, icalendar, srt, vtt
    case video, foreignVideo, audio, foreignAudio
    case archive, compressedFile, folder, other

    /// Works the kind out from the extension, and for text files with a vague extension from
    /// the content too, so a .txt holding JSON is offered JSON conversions.
    static func of(_ url: URL) -> FileKind {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
           !["rtfd", "pages", "key", "numbers"].contains(url.pathExtension.lowercased()) {
            return .folder
        }
        let ext = url.pathExtension.lowercased()
        if let known = byExtension[ext] {
            if known == .image, isAnimated(url) { return .animatedImage }
            if known == .plainText || known == .other { return sniff(url) ?? known }
            return known
        }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .rawImage) { return .rawImage }
            if type.conforms(to: .image) { return isAnimated(url) ? .animatedImage : .image }
            if type.conforms(to: .movie) { return .video }
            if type.conforms(to: .audio) { return .audio }
            if type.conforms(to: .text) { return sniff(url) ?? .plainText }
        }
        return sniff(url) ?? .other
    }

    private static let byExtension: [String: FileKind] = {
        var map: [String: FileKind] = [:]
        func add(_ kind: FileKind, _ exts: String) { for e in exts.split(separator: " ") { map[String(e)] = kind } }
        add(.image, "png jpg jpeg heic heif tif tiff bmp gif webp avif jxl ico icns psd tga exr jp2 j2k dds pbm")
        add(.rawImage, "dng cr2 cr3 nef arw raf orf rw2 pef srw")
        add(.svg, "svg")
        add(.pdf, "pdf")
        add(.wordDoc, "docx doc rtf rtfd odt wordml dotx")
        add(.pagesDoc, "pages")
        add(.html, "html htm xhtml")
        add(.webArchive, "webarchive")
        add(.markdown, "md markdown mdown mkd")
        add(.plainText, "txt text log")
        add(.epub, "epub")
        add(.presentation, "pptx ppt odp potx pps ppsx")
        add(.keynote, "key")
        add(.spreadsheet, "xlsx xlsm")
        add(.legacySpreadsheet, "xls ods")
        add(.numbers, "numbers")
        add(.csv, "csv")
        add(.tsv, "tsv tab")
        add(.json, "json json5 geojson")
        add(.jsonLines, "jsonl ndjson")
        add(.yaml, "yaml yml")
        add(.toml, "toml")
        add(.xml, "xml rss atom")
        add(.plist, "plist")
        add(.vcard, "vcf vcard")
        add(.icalendar, "ics ical")
        add(.srt, "srt")
        add(.vtt, "vtt")
        add(.video, "mp4 mov m4v 3gp mpg mpeg ts mts m2ts dv")
        add(.foreignVideo, "webm mkv avi wmv flv ogv vob rm rmvb asf")
        add(.audio, "mp3 m4a aac wav aiff aif caf flac opus ac3 amr m4r m4b alac")
        add(.foreignAudio, "ogg oga wma ape mka")
        add(.archive, "zip 7z tar tgz tbz tbz2 txz rar iso xar cpio dmg")
        add(.compressedFile, "gz bz2 xz")
        return map
    }()

    /// Looks inside text files whose extension doesn't say what they hold.
    private static func sniff(_ url: URL) -> FileKind? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 16_384), !data.isEmpty,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return TextSniffer.kind(of: text)
    }

    private static func isAnimated(_ url: URL) -> Bool {
        guard ["gif", "png", "webp", "apng", "heic", "heics"].contains(url.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    /// Kinds that hold text a person reads (documents), as opposed to data.
    var isDocument: Bool { [.wordDoc, .html, .webArchive, .markdown, .plainText, .epub, .pagesDoc].contains(self) }
    var isTable: Bool { [.csv, .tsv, .json, .jsonLines, .spreadsheet].contains(self) }
    var isTree: Bool { [.json, .yaml, .toml, .xml, .plist].contains(self) }
}

/// Guesses what a piece of text is: JSON, XML, CSV and so on.
enum TextSniffer {
    static func kind(of text: String) -> FileKind? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            if let data = trimmed.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil {
                return .json
            }
            let lines = trimmed.split(separator: "\n").prefix(20)
            if lines.count > 1, lines.allSatisfy({ ($0.hasPrefix("{") && $0.hasSuffix("}")) }) { return .jsonLines }
            if (try? JSONTolerant.parse(trimmed)) != nil { return .json }
        }
        if trimmed.hasPrefix("<?xml") || trimmed.hasPrefix("<plist") {
            return trimmed.contains("<plist") ? .plist : .xml
        }
        if trimmed.lowercased().hasPrefix("<!doctype html") || trimmed.lowercased().hasPrefix("<html") { return .html }
        if trimmed.hasPrefix("BEGIN:VCARD") { return .vcard }
        if trimmed.hasPrefix("BEGIN:VCALENDAR") { return .icalendar }
        if trimmed.hasPrefix("WEBVTT") { return .vtt }
        if trimmed.range(of: #"^\d+\s*\n\d\d:\d\d:\d\d,\d{3} --> "#, options: .regularExpression) != nil { return .srt }
        if trimmed.hasPrefix("---\n") || trimmed.range(of: #"^[A-Za-z_][\w-]*:\s.+\n[A-Za-z_][\w-]*:\s"#, options: .regularExpression) != nil,
           !trimmed.contains("\t") {
            return .yaml
        }
        if let delimiter = CSV.detectDelimiter(trimmed), CSV.looksTabular(trimmed, delimiter: delimiter) {
            return delimiter == "\t" ? .tsv : .csv
        }
        if trimmed.range(of: #"(?m)^(#{1,6} |\* |- \[|\d+\. |```)"#, options: .regularExpression) != nil { return .markdown }
        return nil
    }
}

// MARK: - Engines

enum ConvertEngine: String, Sendable {
    case builtIn, pages, keynote, numbers, libreOffice, ffmpeg

    var name: String {
        switch self {
        case .builtIn: return "macOS"
        case .pages: return "Pages"
        case .keynote: return "Keynote"
        case .numbers: return "Numbers"
        case .libreOffice: return "LibreOffice"
        case .ffmpeg: return "ffmpeg"
        }
    }

    var isAvailable: Bool {
        switch self {
        case .builtIn: return true
        case .pages, .keynote, .numbers:
            return AppSettings.shared.convertUseIWork && IWork.app(for: self) != nil
        case .libreOffice: return LibreOffice.executable != nil
        case .ffmpeg: return FFmpeg.executable != nil
        }
    }

    /// One line on how to get the engine.
    var getHint: String {
        switch self {
        case .builtIn: return ""
        case .pages, .keynote, .numbers:
            return AppSettings.shared.convertUseIWork
                ? "\(name) is free from Apple on the App Store."
                : "Using Pages, Keynote and Numbers is switched off in Settings › Convert."
        case .libreOffice: return "LibreOffice is free from libreoffice.org."
        case .ffmpeg: return "ffmpeg is free. With Homebrew, install it with: brew install ffmpeg"
        }
    }

    var getURL: URL? {
        switch self {
        case .pages: return URL(string: "macappstore://apps.apple.com/app/id409201541")
        case .keynote: return URL(string: "macappstore://apps.apple.com/app/id409183694")
        case .numbers: return URL(string: "macappstore://apps.apple.com/app/id409203825")
        case .libreOffice: return URL(string: "https://www.libreoffice.org/download/download-libreoffice/")
        case .ffmpeg: return URL(string: "https://ffmpeg.org/download.html")
        case .builtIn: return nil
        }
    }
}

// MARK: - Options

/// Settings a conversion can take. The shelf menu uses the defaults (asking only for what it
/// must, such as a password); the Convert tab shows the ones a conversion lists.
struct ConvertOptions: Sendable {
    var quality = 0.85
    var maxPixels: Int? = nil
    var scalePercent: Int? = nil
    var dpi = 150
    var videoHeight: Int? = nil
    var targetMB: Double? = nil
    var trimStart: Double? = nil
    var trimEnd: Double? = nil
    var speed = 1.0
    var everySeconds = 5.0
    var atSeconds = 0.0
    var audioBitrate = 192
    var sampleRate: Int? = nil
    var mono = false
    var indent = "  "
    var sortKeys = false
    var password = ""
    var pages = ""
    var shiftSeconds = 0.0
    var fadeSeconds = 2.0
    var voice: String? = nil

    enum Field: String, CaseIterable, Sendable {
        case quality, size, scale, dpi, videoHeight, targetMB, trim, speed, everySeconds, atSeconds, audioBitrate,
             sampleRate, mono, indent, sortKeys, password, pages, shiftSeconds, fadeSeconds, voice
    }
}

// MARK: - Conversions

enum ConvertGroup: String, CaseIterable, Sendable {
    case documents = "Documents", pdf = "PDF", images = "Images", video = "Video", audio = "Audio",
         data = "Data", text = "Text", archives = "Archives"
}

struct ConvertContext: Sendable {
    let files: [URL]
    let engine: ConvertEngine
    let options: ConvertOptions
    let progress: @Sendable (Double) -> Void

    var file: URL { files[0] }

    /// Where a result goes: beside the original when that folder can be written to, else the
    /// stash, never over an existing file.
    func output(_ source: URL? = nil, ext: String, suffix: String = "", name: String? = nil) -> URL {
        let source = source ?? file
        let base = name ?? source.deletingPathExtension().lastPathComponent
        return Paths.uniqueURL(in: Paths.outputDirectory(near: source), name: base + suffix + (ext.isEmpty ? "" : ".\(ext)"))
    }

    /// A fresh folder for multi-file results, such as one image per page.
    func outputFolder(_ source: URL? = nil, suffix: String) -> URL {
        let url = output(source, ext: "", suffix: suffix)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

struct Conversion: Identifiable, @unchecked Sendable {
    enum Kind: Sendable {
        /// A new format ("Convert to ▸").
        case format
        /// An operation on the file ("Tools ▸").
        case tool
    }

    let id: String
    let title: String
    let group: ConvertGroup
    var kind: Kind = .format
    var symbol: String = "arrow.triangle.2.circlepath"
    let inputs: Set<FileKind>
    /// Preferred engines, best first. The first available one runs.
    var engines: [ConvertEngine] = [.builtIn]
    /// Takes every selected file at once and makes one result (merge, archive).
    var combinesFiles = false
    /// Needs at least this many files (merging needs two).
    var minimumFiles = 1
    /// Options the Convert tab shows.
    var fields: [ConvertOptions.Field] = []
    /// Options the shelf menu has to ask for (it uses the defaults for the rest).
    var asks: [ConvertOptions.Field] = []
    /// One line on what to expect, shown in the Convert tab.
    var note: String? = nil
    /// The result is put on the clipboard, not saved as a file.
    var copiesResult = false
    /// Files with these extensions are left out (a .docx isn't offered "Word").
    var excludesExtensions: Set<String> = []
    /// Reads each file's bytes, so a package (a folder that looks like a file, such as .rtfd)
    /// can't be given.
    var needsPlainFiles = false
    /// The whole selection must pass this too (one video and one subtitle file, say).
    var selectionCheck: (@Sendable ([FileKind]) -> Bool)? = nil
    let perform: @Sendable (ConvertContext) async throws -> [URL]

    /// Office, OpenDocument and EPUB files are zip packages. One that isn't (damaged, or another
    /// kind of file renamed) would otherwise be read as plain text, by macOS and by LibreOffice
    /// alike, and come out as a document of its raw bytes.
    static func checkPackage(_ url: URL) throws {
        let zipped: Set<String> = ["docx", "dotx", "docm", "pptx", "potx", "ppsx", "xlsx", "xlsm", "odt", "ods", "odp", "epub"]
        let ext = url.pathExtension.lowercased()
        var isDirectory: ObjCBool = false
        guard zipped.contains(ext), FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let head = [UInt8]((try? handle.read(upToCount: 4)) ?? Data())
        guard head.count < 4 || head[0] != 0x50 || head[1] != 0x4B else { return } // "PK"
        throw ConvertError.failed(head.isEmpty ? "\(url.lastPathComponent) is empty"
                                  : "\(url.lastPathComponent) isn't a real .\(ext) file. It may be damaged, or be another kind of file renamed.")
    }

    /// Runs the conversion. If Pages, Keynote, Numbers or LibreOffice fails (not allowed to be
    /// controlled, stuck on a welcome screen, timed out) and the built-in path can do the job,
    /// that is used instead. When a sound or video file can't be opened at all, macOS's own
    /// errors ("Cannot Open", a bare error code) are replaced with one that names the file.
    func run(_ context: ConvertContext) async throws -> [URL] {
        if group == .documents { for file in context.files { try Self.checkPackage(file) } }
        do {
            return try await perform(context)
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            if case ConvertError.cancelled? = error as? ConvertError { throw error }
            if context.engine != .builtIn, engines.contains(.builtIn) {
                let builtIn = ConvertContext(files: context.files, engine: .builtIn, options: context.options, progress: context.progress)
                if let urls = try? await perform(builtIn), !urls.isEmpty || copiesResult { return urls }
            }
            for file in context.files where [.audio, .video].contains(FileKind.of(file)) {
                if await !Media.canOpen(file) {
                    throw ConvertError.failed("Couldn't read \(file.lastPathComponent). It may be damaged, or in a format macOS can't play.")
                }
            }
            throw error
        }
    }

    var engine: ConvertEngine? { engines.first(where: \.isAvailable) }
    /// The engine that's missing when none is available.
    var missingEngine: ConvertEngine? { engine == nil ? engines.first : nil }

    func accepts(_ files: [URL], kinds: [FileKind]? = nil) -> Bool {
        let kinds = kinds ?? files.map(FileKind.of)
        guard files.count >= minimumFiles, !kinds.isEmpty else { return false }
        if !excludesExtensions.isEmpty, files.contains(where: { excludesExtensions.contains($0.pathExtension.lowercased()) }) { return false }
        if needsPlainFiles, files.contains(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }) { return false }
        if let selectionCheck, !selectionCheck(kinds) { return false }
        return kinds.allSatisfy(inputs.contains)
    }
}

enum ConvertError: LocalizedError {
    case unreadable(String)
    case failed(String)
    case needsEngine(ConvertEngine)
    case cancelled
    case wrongPassword

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "Couldn't read \(name)"
        case .failed(let why): return why
        case .needsEngine(let engine): return "This needs \(engine.name). \(engine.getHint)"
        case .cancelled: return "Cancelled"
        case .wrongPassword: return "That password didn't open it"
        }
    }
}

// MARK: - Registry

enum ConvertRegistry {
    static let all: [Conversion] = DocumentConversions.all + PDFConversions.all + ImageConversions.all
        + VideoConversions.all + AudioConversions.all + DataConversions.all + ArchiveConversions.all

    static func conversion(id: String) -> Conversion? { all.first { $0.id == id } }

    /// Conversions that take every one of these files, in registry order.
    static func available(for files: [URL]) -> [Conversion] {
        guard !files.isEmpty else { return [] }
        let kinds = files.map(FileKind.of)
        return all.filter { $0.accepts(files, kinds: kinds) }
    }
}

// MARK: - Jobs

/// Runs conversions off the main thread, several files at a time, with progress in the notch
/// and a cancel. Results go on the shelf.
@MainActor
final class ConvertQueue: ObservableObject {
    static let shared = ConvertQueue()

    struct Job: Identifiable {
        enum State { case running, done([URL]), failed(String), cancelled }
        let id = UUID()
        let title: String
        let fileCount: Int
        var progress: Double = 0
        var state: State = .running
        var isRunning: Bool { if case .running = state { return true } else { return false } }
    }

    @Published private(set) var jobs: [Job] = []
    private var tasks: [UUID: Task<Void, Never>] = [:]

    var isBusy: Bool { jobs.contains(where: \.isRunning) }

    /// Starts a conversion. Missing options it has to ask for are asked for first.
    func start(_ conversion: Conversion, files: [URL], options: ConvertOptions = ConvertOptions(),
               store: ShelfStore? = nil, askForMissing: Bool = true) {
        guard let engine = conversion.engine else {
            if let missing = conversion.missingEngine { ConvertUI.explainMissing(missing, for: conversion) }
            return
        }
        var options = options
        if askForMissing {
            guard let filled = ConvertUI.ask(conversion.asks, for: conversion, options: options) else { return }
            options = filled
        }
        var job = Job(title: conversion.title, fileCount: files.count)
        job.progress = 0
        jobs.insert(job, at: 0)
        if jobs.count > 8 { jobs.removeLast(jobs.count - 8) }
        let id = job.id
        let store = store ?? AppModel.shared.shelf
        HUDCenter.shared.message("\(conversion.title)…", symbol: conversion.symbol, duration: 1.2)

        tasks[id] = Task { [weak self] in
            let batches: [[URL]] = conversion.combinesFiles ? [files] : files.map { [$0] }
            let shares = ProgressShares(count: batches.count)
            var results: [URL] = []
            var failures: [String] = []
            await withTaskGroup(of: Result<[URL], Error>.self) { group in
                var next = 0
                let limit = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
                func add(_ index: Int) {
                    let batch = batches[index]
                    group.addTask {
                        let context = ConvertContext(files: batch, engine: engine, options: options) { value in
                            Task { @MainActor in self?.update(id, shares.set(index, value)) }
                        }
                        do {
                            try Task.checkCancellation()
                            return .success(try await conversion.run(context))
                        } catch {
                            return .failure(error)
                        }
                    }
                }
                while next < min(limit, batches.count) { add(next); next += 1 }
                for await result in group {
                    switch result {
                    case .success(let urls): results += urls
                    case .failure(let error):
                        if error is CancellationError { break }
                        if case ConvertError.cancelled = error { break }
                        failures.append(error.localizedDescription)
                    }
                    if next < batches.count && !Task.isCancelled { add(next); next += 1 }
                }
            }
            await MainActor.run {
                self?.finish(id, conversion: conversion, results: results, failures: failures, store: store)
            }
        }
        updateNotch()
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        if let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].isRunning { jobs[index].state = .cancelled }
        tasks[id] = nil
        updateNotch()
    }

    func cancelAll() {
        for job in jobs where job.isRunning { cancel(job.id) }
        HUDCenter.shared.message("Conversion cancelled", symbol: "xmark.circle.fill")
    }

    func clearFinished() { jobs.removeAll { !$0.isRunning } }

    private func update(_ id: UUID, _ progress: Double) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].isRunning else { return }
        jobs[index].progress = progress
        updateNotch()
    }

    private func finish(_ id: UUID, conversion: Conversion, results: [URL], failures: [String], store: ShelfStore) {
        tasks[id] = nil
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].isRunning else { updateNotch(); return }
        if results.isEmpty && !(conversion.copiesResult && failures.isEmpty) {
            let why = failures.first ?? "That didn't work"
            jobs[index].state = .failed(why)
            HUDCenter.shared.message(why, symbol: "exclamationmark.triangle.fill", duration: 3)
        } else {
            jobs[index].state = .done(results)
            jobs[index].progress = 1
            if !conversion.copiesResult {
                store.add(results)
                store.selection = Set(store.items.filter { results.contains($0.url) }.map(\.id))
            }
            let made = results.count == 1 ? "1 file" : "\(results.count) files"
            let message = conversion.copiesResult ? "Copied" : failures.isEmpty ? "\(conversion.title): \(made)" : "\(made) done, \(failures.count) failed"
            HUDCenter.shared.message(message, symbol: failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        }
        updateNotch()
    }

    private func updateNotch() {
        let running = jobs.filter(\.isRunning)
        if running.isEmpty {
            ToolCenter.shared.setJobProgress(nil)
        } else {
            ToolCenter.shared.setJobProgress(running.map(\.progress).reduce(0, +) / Double(running.count),
                                             symbol: "arrow.triangle.2.circlepath", cancellable: true)
        }
    }
}

/// Splits a job's progress evenly over its files.
final class ProgressShares: @unchecked Sendable {
    private var values: [Double]
    private let lock = NSLock()
    init(count: Int) { values = Array(repeating: 0, count: max(1, count)) }
    func set(_ index: Int, _ value: Double) -> Double {
        lock.withLock {
            values[index] = min(1, max(0, value))
            return values.reduce(0, +) / Double(values.count)
        }
    }
}

// MARK: - Running other programs

enum ProcessRunner {
    struct Output: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: String
    }

    /// Runs a program, cancelling it with the task. `onLine` sees standard output a line at a time.
    static func run(_ executable: String, _ arguments: [String], cwd: URL? = nil, stdin: Data? = nil,
                    timeout: TimeInterval = 3600, onLine: (@Sendable (String) -> Void)? = nil) async throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = cwd }
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let input = stdin.map { _ in Pipe() }
        process.standardInput = input ?? FileHandle.nullDevice
        let collected = UncheckedBox(NSMutableData())
        let errors = UncheckedBox(NSMutableData())
        let lineBuffer = UncheckedBox(NSMutableString())
        // At the end of the output the handler keeps being called with nothing to read, using a
        // whole core, until it's removed: remove it there.
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            collected.value.append(data)
            if let onLine, let text = String(data: data, encoding: .utf8) {
                lineBuffer.value.append(text)
                var lines = (lineBuffer.value as String).components(separatedBy: "\n")
                let rest = lines.removeLast()
                lineBuffer.value.setString(rest)
                lines.forEach(onLine)
            }
        }
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            if errors.value.length < 200_000 { errors.value.append(data) }
        }
        // Holds the process only weakly, and is cancelled when it ends: a strong hold would keep
        // the process and its pipes open for the whole timeout (an hour), long after it's done.
        let stopper = DispatchWorkItem { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Output, Error>) in
                process.terminationHandler = { process in
                    stopper.cancel()
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    let rest = out.fileHandleForReading.readDataToEndOfFile()
                    collected.value.append(rest)
                    try? out.fileHandleForReading.close()
                    try? err.fileHandleForReading.close()
                    process.terminationHandler = nil
                    let errText = String(data: errors.value as Data, encoding: .utf8) ?? ""
                    continuation.resume(returning: Output(status: process.terminationStatus, stdout: collected.value as Data,
                                                          stderr: errText))
                }
                do {
                    try process.run()
                    if let input, let stdin {
                        input.fileHandleForWriting.write(stdin)
                        try? input.fileHandleForWriting.close()
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stopper)
                } catch {
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    /// Runs a program and throws its error output when it fails.
    @discardableResult
    static func check(_ executable: String, _ arguments: [String], cwd: URL? = nil, stdin: Data? = nil,
                      failure: String) async throws -> Output {
        let output = try await run(executable, arguments, cwd: cwd, stdin: stdin)
        try Task.checkCancellation()
        guard output.status == 0 else {
            let detail = output.stderr.split(separator: "\n").last.map(String.init) ?? ""
            throw ConvertError.failed(detail.isEmpty ? failure : "\(failure): \(detail)")
        }
        return output
    }

    /// Finds a program in the usual install places.
    static func find(_ name: String, extra: [String] = []) -> String? {
        let places = extra + ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)", "/opt/local/bin/\(name)"]
        return places.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
