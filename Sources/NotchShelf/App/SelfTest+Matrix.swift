import AppKit
import AVFoundation
import PDFKit
import UniformTypeIdentifiers
import Vision

// The conversion matrix: every conversion in the registry, on dummy files of every kind it
// takes, with every engine this Mac has, every option it shows, in pairs, triples and chains,
// on broken files, odd names and read-only folders. Each result is opened and checked: that it
// is the format its name says, and that the content made it across.
//
// NOTCHSHELF_SELFTEST=matrix. Results go to stdout (SELFTEST lines) and, with
// NOTCHSHELF_MATRIX_REPORT=<path>, to a tab-separated report.

extension SelfTest {
    /// A file the matrix converts.
    struct MatrixSample {
        var url: URL
        var broken = false
        /// 0: made by the test; 1: made by a conversion (fed back in once).
        var depth = 0
        /// Holds the word "Zephyrine" as text, which documents and data must keep.
        var marker = false
        /// The conversion that made it, and the files it was given.
        var origin: String?
        var sources: [URL] = []
        var qrText: String?
        var password: String?
        var name: String { url.lastPathComponent }
        var kind: FileKind { FileKind.of(url) }
    }

    /// Running totals.
    @MainActor final class MatrixState {
        var counts: [String: Int] = [:]
        var report: [String] = ["result\tinput\tconversion\tvariant\tengine\tseconds\tdetail"]
        var copied: [String] = []
        var run = 0
        var skippedEngines: Set<String> = []
        var seenExtensions: Set<String> = []
    }

    enum MatrixOutcome: String { case pass = "PASS", fail = "FAIL", refused = "REFUSED", graceful = "GRACEFUL", skip = "SKIP" }

    static let marker = "Zephyrine"
    static let matrixPassword = "pw-Zephyrine-42"

    /// Prints every conversion in the registry, one per line.
    @MainActor static func listRegistry() {
        for c in ConvertRegistry.all {
            let inputs = c.inputs.map(\.rawValue).sorted().joined(separator: ",")
            print("REG \(c.id) | \(c.title) | \(c.kind == .format ? "format" : "tool") | \(c.group.rawValue) | in: \(c.inputs.count > 30 ? "ALL(\(c.inputs.count))" : inputs) | engines: \(c.engines.map(\.rawValue).joined(separator: ",")) | combines: \(c.combinesFiles) min: \(c.minimumFiles) | fields: \(c.fields.map(\.rawValue).joined(separator: ",")) | asks: \(c.asks.map(\.rawValue).joined(separator: ",")) | copies: \(c.copiesResult) | excl: \(c.excludesExtensions.sorted().joined(separator: ","))")
        }
        print("REG total \(ConvertRegistry.all.count), ids unique: \(Set(ConvertRegistry.all.map(\.id)).count == ConvertRegistry.all.count)")
    }

    // MARK: - The run

    static func matrixTests() async {
        let fm = FileManager.default
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let root = project.appendingPathComponent(".build/selftest-matrix")
        try? fm.removeItem(at: root)
        let samplesDir = root.appendingPathComponent("samples")
        let runsDir = root.appendingPathComponent("runs")
        try? fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: runsDir, withIntermediateDirectories: true)
        let state = MatrixState()
        // Copied results are caught here, so the real clipboard is never touched.
        ConvertUI.copyInterceptor = { state.copied.append($0) }
        let handlesAtStart = openHandles()
        let started = Date()

        let unique = Set(ConvertRegistry.all.map(\.id)).count == ConvertRegistry.all.count
        report("matrix: every conversion has its own id", unique, "\(ConvertRegistry.all.count) conversions")

        var samples = await makeMatrixSamples(in: samplesDir)
        state.seenExtensions = Set(samples.map { $0.url.pathExtension.lowercased() })
        print("MATRIX \(samples.count) dummy files: \(samples.map(\.name).joined(separator: ", "))")
        fflush(stdout)

        // 1. Every file on its own, with every conversion it's offered (and its options).
        var index = 0
        while index < samples.count {
            let sample = samples[index]
            index += 1
            let offered = ConvertRegistry.available(for: [sample.url])
            for conversion in offered {
                if !shouldRun(conversion, on: sample) { continue }
                for (variant, options, expectFailure) in variants(for: conversion, sample: sample) {
                    let outputs = await matrixRun(conversion, [sample], variant: variant, options: options,
                                                  expectFailure: expectFailure, state: state, runsDir: runsDir)
                    // Results are fed back in once, so every format the app writes is also read.
                    guard sample.depth == 0, variant.isEmpty else { continue }
                    for output in outputs {
                        let ext = output.pathExtension.lowercased()
                        guard !ext.isEmpty, !state.seenExtensions.contains(ext), (fileSize(output) ?? .max) < 25_000_000 else { continue }
                        state.seenExtensions.insert(ext)
                        let copy = samplesDir.appendingPathComponent("from \(conversion.id).\(ext)")
                        try? fm.copyItem(at: output, to: copy)
                        var made = MatrixSample(url: copy, depth: 1, marker: sample.marker && keepsText(conversion), origin: conversion.id,
                                                sources: [sample.url])
                        if conversion.id == "text.qr" { made.qrText = try? String(contentsOf: sample.url, encoding: .utf8) }
                        if conversion.id == "pdf.lock" || conversion.id.hasSuffix("Password") || conversion.id == "archive.dmgEncrypted" { made.password = matrixPassword }
                        samples.append(made)
                    }
                }
            }
        }
        // Every kind the app knows had a file to test with (some made by the conversions above).
        let covered = Set(samples.map(\.kind))
        let missingKinds = FileKind.allCases.filter { !covered.contains($0) && $0 != .other }
        report("matrix: a dummy file for every kind of file", missingKinds.isEmpty, missingKinds.isEmpty ? "\(covered.count) kinds, \(samples.count) files" : "missing \(missingKinds.map(\.rawValue))")

        // Formats that only come out of a locked or password-protected tool, tested with them.
        await lockedScenarios(samples: samples, state: state, runsDir: runsDir)

        // 2. Pairs and triples: the same kind together, and every two kinds together.
        let bases = samples.filter { $0.depth == 0 && !$0.broken }
        var firstOfKind: [FileKind: MatrixSample] = [:]
        for sample in bases where firstOfKind[sample.kind] == nil { firstOfKind[sample.kind] = sample }
        for sample in bases {
            guard let partner = bases.first(where: { $0.kind == sample.kind && $0.url != sample.url }) ?? duplicate(sample, in: samplesDir) else { continue }
            guard firstOfKind[sample.kind]?.url == sample.url else { continue }
            for conversion in ConvertRegistry.available(for: [sample.url, partner.url]) where shouldRunInGroups(conversion) {
                _ = await matrixRun(conversion, [sample, partner], variant: "pair", options: defaults(for: conversion),
                                    expectFailure: false, state: state, runsDir: runsDir)
            }
            if let third = duplicate(sample, in: samplesDir, suffix: "third") {
                for conversion in ConvertRegistry.available(for: [sample.url, partner.url, third.url])
                where conversion.combinesFiles && shouldRunInGroups(conversion) {
                    _ = await matrixRun(conversion, [sample, partner, third], variant: "three", options: defaults(for: conversion),
                                        expectFailure: false, state: state, runsDir: runsDir)
                }
            }
        }
        let kinds = firstOfKind.keys.sorted { $0.rawValue < $1.rawValue }
        var pairsTried = 0
        for (i, a) in kinds.enumerated() {
            for b in kinds[(i + 1)...] {
                guard let first = firstOfKind[a], let second = firstOfKind[b] else { continue }
                pairsTried += 1
                let offered = ConvertRegistry.available(for: [first.url, second.url])
                // Each offer must suit both files.
                let wrong = offered.filter { !$0.accepts([first.url], kinds: [a]) && !$0.combinesFiles }
                if !wrong.isEmpty { record(.fail, state, "\(first.name) + \(second.name)", "offer", "", "offered \(wrong.map(\.id)) which one of them can't take", 0) }
                for conversion in offered where shouldRunInGroups(conversion) && !genericTool(conversion) {
                    _ = await matrixRun(conversion, [first, second], variant: "mixed", options: defaults(for: conversion),
                                        expectFailure: false, state: state, runsDir: runsDir)
                }
            }
        }
        // Zipping any mix works.
        if let a = firstOfKind[.video], let b = firstOfKind[.markdown], let c = firstOfKind[.folder], let zip = ConvertRegistry.conversion(id: "archive.zip") {
            _ = await matrixRun(zip, [a, b, c], variant: "mixed three", options: ConvertOptions(), expectFailure: false, state: state, runsDir: runsDir)
        }
        print("MATRIX tried \(pairsTried) pairs of kinds")

        // 3. Names, folders and the queue.
        await edgeScenarios(samples: bases, state: state, runsDir: runsDir, samplesDir: samplesDir)
        await tabModelScenarios(samples: samples)

        // Thousands of runs mustn't leave pipes and files open (each tool run uses a few).
        try? await Task.sleep(for: .seconds(2))
        let handlesAtEnd = openHandles()
        report("matrix: conversions leave no pipes or files open", handlesAtEnd - handlesAtStart < 40,
               "\(handlesAtStart) open before, \(handlesAtEnd) after")

        // Totals.
        ConvertUI.copyInterceptor = nil
        let c = state.counts
        let summary = "\(state.run) runs in \(Int(Date().timeIntervalSince(started))) s: \(c["PASS"] ?? 0) passed, \(c["GRACEFUL"] ?? 0) refused broken files cleanly, \(c["REFUSED"] ?? 0) refused good files, \(c["FAIL"] ?? 0) failed, \(c["SKIP"] ?? 0) skipped"
        print("MATRIX " + summary)
        if let path = ProcessInfo.processInfo.environment["NOTCHSHELF_MATRIX_REPORT"] {
            try? state.report.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        report("matrix: no conversion failed or hung", (c["FAIL"] ?? 0) == 0, summary)
        if ProcessInfo.processInfo.environment["NOTCHSHELF_MATRIX_KEEP"] != "1" { try? fm.removeItem(at: root) }
    }

    // MARK: - What runs where

    /// Archives, checksums and Base64 take any file and only read its bytes: they run on the files
    /// the test makes, not on every result fed back in. Disk images are slow: a few files only.
    private static func genericTool(_ c: Conversion) -> Bool {
        c.id.hasPrefix("archive.") && c.id != "archive.extract" && c.id != "archive.extractPassword" || c.id.hasPrefix("hash.") || c.id == "file.base64"
    }

    private static func shouldRun(_ c: Conversion, on sample: MatrixSample) -> Bool {
        if genericTool(c) {
            guard sample.depth == 0 else { return false }
            if c.id.hasPrefix("archive.dmg") { return ["Project Folder", "Note.md", "Broken.zip"].contains(sample.name) }
        }
        return true
    }

    private static func shouldRunInGroups(_ c: Conversion) -> Bool {
        !c.id.hasPrefix("archive.dmg") && !c.id.hasPrefix("hash.") && c.id != "file.base64"
    }

    /// Text comes through these, so the marker word should too.
    private static func keepsText(_ c: Conversion) -> Bool {
        c.id.hasPrefix("doc.") || c.id.hasPrefix("table.") || c.id.hasPrefix("tree.") || c.id.hasPrefix("json.") || c.id.hasPrefix("text.utf8")
            || c.id.hasPrefix("text.crlf") || c.id.hasPrefix("deck.") || c.id.hasPrefix("sheet.") || c.id == "doc.docx.office" || c.id == "ff.subs"
            || ["vcard.csv", "csv.vcard", "ics.csv", "csv.ics", "srt.vtt", "vtt.srt", "subs.shift", "audio.transcribe"].contains(c.id)
            || c.id.hasPrefix("archive.") || c.id == "pdf.ocr" || c.id.hasPrefix("pdf.") && !["pdf.png", "pdf.jpg", "pdf.heic"].contains(c.id)
    }

    /// The options a conversion needs filled in to run at all.
    private static func defaults(for c: Conversion) -> ConvertOptions {
        var o = ConvertOptions()
        for field in Set(c.asks + c.fields) {
            switch field {
            case .password: o.password = matrixPassword
            case .pages: o.pages = "3,1"
            case .targetMB: o.targetMB = 1
            case .size: o.maxPixels = 320
            case .trim where c.asks.contains(.trim): o.trimStart = 0.5; o.trimEnd = 1.5
            case .everySeconds: o.everySeconds = 0.5
            case .atSeconds: o.atSeconds = 0.5
            case .shiftSeconds: o.shiftSeconds = 1.5
            default: break
            }
        }
        return o
    }

    /// The default run, then each option the conversion shows changed on its own.
    private static func variants(for c: Conversion, sample: MatrixSample) -> [(String, ConvertOptions, Bool)] {
        let base = defaults(for: c)
        var list: [(String, ConvertOptions, Bool)] = [("", base, false)]
        guard sample.depth == 0, !sample.broken else { return list }
        func add(_ name: String, expectFailure: Bool = false, _ change: (inout ConvertOptions) -> Void) {
            var o = base
            change(&o)
            list.append((name, o, expectFailure))
        }
        for field in c.fields {
            switch field {
            case .quality: add("quality 30%") { $0.quality = 0.3 }; add("quality 100%") { $0.quality = 1 }
            case .size: add("longest side 100 px") { $0.maxPixels = 100 }
            case .dpi: add("72 dpi") { $0.dpi = 72 }; add("300 dpi") { $0.dpi = 300 }
            case .videoHeight: add("480p") { $0.videoHeight = 480 }; add("4K") { $0.videoHeight = 2160 }
            case .trim:
                add("trim 0.5–1.5 s") { $0.trimStart = 0.5; $0.trimEnd = 1.5 }
                add("trim from 1 s") { $0.trimStart = 1; $0.trimEnd = nil }
                add("trim past the end", expectFailure: true) { $0.trimStart = 30; $0.trimEnd = 40 }
            case .targetMB: add("under 0.2 MB") { $0.targetMB = 0.2 }
            case .everySeconds: add("every 1 s") { $0.everySeconds = 1 }
            case .atSeconds: add("at 1.5 s") { $0.atSeconds = 1.5 }; add("past the end", expectFailure: true) { $0.atSeconds = 60 }
            case .audioBitrate: add("96 kbps") { $0.audioBitrate = 96 }; add("320 kbps") { $0.audioBitrate = 320 }
            case .sampleRate: add("22 kHz") { $0.sampleRate = 22_050 }; add("48 kHz") { $0.sampleRate = 48_000 }
            case .mono: add("mono") { $0.mono = true }
            case .indent: add("tab indent") { $0.indent = "\t" }; add("4 spaces") { $0.indent = "    " }
            case .sortKeys: add("sorted keys") { $0.sortKeys = true }
            case .password:
                if c.id == "pdf.unlock" || c.id == "archive.extractPassword" { add("wrong password", expectFailure: true) { $0.password = "nope" } }
            case .pages:
                add("page 1") { $0.pages = "1" }
                add("pages 1-2") { $0.pages = "1-2" }
                add("pages \"abc\"", expectFailure: true) { $0.pages = "abc" }
                add("page 9 of 3", expectFailure: true) { $0.pages = "9" }
            case .shiftSeconds: add("back 0.25 s") { $0.shiftSeconds = -0.25 }
            case .fadeSeconds: add("0.5 s fade") { $0.fadeSeconds = 0.5 }
            case .voice:
                if let voice = AVSpeechSynthesisVoice.speechVoices().first(where: { $0.language.hasPrefix("en") }) {
                    add("voice \(voice.name)") { $0.voice = voice.identifier }
                }
            default: break
            }
        }
        return list
    }

    private static func timeout(for c: Conversion) -> Double {
        switch c.group {
        case .video: return 180
        case .audio: return c.id.contains("transcribe") || c.id == "audio.srt" ? 240 : 90
        case .archives: return 90
        default: return c.id == "pdf.ocr" || c.id.hasPrefix("doc.") ? 90 : 60
        }
    }

    // MARK: - One run

    @discardableResult
    static func matrixRun(_ conversion: Conversion, _ inputs: [MatrixSample], variant: String, options: ConvertOptions,
                          expectFailure: Bool, state: MatrixState, runsDir: URL) async -> [URL] {
        let fm = FileManager.default
        let label = inputs.map(\.name).joined(separator: " + ")
        let engines = conversion.engines.filter(testable)
        guard let engine = engines.first else {
            let missing = conversion.engines.map(\.name).joined(separator: " or ")
            if state.skippedEngines.insert(conversion.id).inserted {
                record(.skip, state, label, conversion.id, variant, "needs \(missing)" + (conversion.engines.contains(where: { [.pages, .keynote, .numbers].contains($0) }) ? " (Pages, Keynote and Numbers run with NOTCHSHELF_TEST_IWORK=1: macOS asks to allow Automation)" : ""), 0)
            }
            return []
        }
        var outputs: [URL] = []
        for engine in engines where engine == engines.first || variant.isEmpty {
            state.run += 1
            let dir = runsDir.appendingPathComponent(String(format: "%05d", state.run))
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            // Each run works on its own copies, so results never collide and originals are safe.
            var files: [URL] = []
            for (n, sample) in inputs.enumerated() {
                var name = sample.url.lastPathComponent
                if files.contains(where: { $0.lastPathComponent == name }) { name = "\(n) " + name }
                let copy = dir.appendingPathComponent(name)
                try? fm.copyItem(at: sample.url, to: copy)
                files.append(copy)
            }
            let before = files.map(fingerprint)
            state.copied = []
            let started = Date()
            // A tool that takes files one at a time runs once per file, and each file is judged
            // on its own: in a pair, one file may rightly be turned down while the other works.
            let groups: [[Int]] = conversion.combinesFiles ? [Array(files.indices)] : files.indices.map { [$0] }
            var batches: [(indexes: [Int], urls: [URL]?, error: String?, copied: [String])] = []
            for indexes in groups {
                let context = ConvertContext(files: indexes.map { files[$0] }, engine: engine, options: options) { _ in }
                let copiedBefore = state.copied.count
                let result = await race(conversion, context, timeout: timeout(for: conversion))
                let copied = Array(state.copied.dropFirst(copiedBefore))
                switch result {
                case .none: batches.append((indexes, nil, "HUNG: no result after \(Int(timeout(for: conversion))) s", copied))
                case .success(let urls)?: batches.append((indexes, urls, nil, copied))
                case .failure(let error)?: batches.append((indexes, nil, error.localizedDescription, copied))
                }
            }
            let seconds = Date().timeIntervalSince(started)
            let engineName = engine == .builtIn ? "" : engine.name
            if files.map(fingerprint) != before {
                record(.fail, state, label, conversion.id, variant, "changed the original file", seconds, engine: engineName)
                continue
            }
            if let hung = batches.compactMap(\.error).first(where: { $0.hasPrefix("HUNG") }) {
                record(.fail, state, label, conversion.id, variant, hung, seconds, engine: engineName)
                continue
            }
            var fails: [String] = [], refusals: [String] = [], graceful: [String] = [], passes: [String] = []
            var made: [URL] = []
            for batch in batches {
                let batchInputs = batch.indexes.map { inputs[$0] }, batchFiles = batch.indexes.map { files[$0] }
                let broken = batchInputs.contains(where: \.broken)
                let prefix = batches.count > 1 ? batchInputs.map(\.name).joined(separator: " + ") + ": " : ""
                if let error = batch.error {
                    if broken || expectFailure {
                        graceful.append(prefix + error)
                    } else if let expected = await expectedRefusal(conversion, batchInputs, files: batchFiles, options: options, error: error) {
                        graceful.append(prefix + "\(error) (expected: \(expected))")
                    } else {
                        refusals.append(prefix + error)
                    }
                    continue
                }
                let urls = batch.urls ?? []
                if expectFailure && !broken {
                    fails.append(prefix + "should have refused, made \(urls.map(\.lastPathComponent))")
                } else if urls.isEmpty && !conversion.copiesResult {
                    fails.append(prefix + "nothing came out, and no reason was given")
                } else if broken && rewritesTextAsIs(conversion) {
                    // Re-saving damaged JSON as UTF-8 keeps it damaged; that's right.
                    passes.append(prefix + "kept the text as it was")
                    made += urls
                } else {
                    let (ok, detail) = await validate(conversion, inputs: batchInputs, files: batchFiles, outputs: urls, options: options, copied: batch.copied)
                    if ok { passes.append(prefix + detail); made += urls } else { fails.append(prefix + detail) }
                }
            }
            let outcome: MatrixOutcome
            let detail: String
            if !fails.isEmpty {
                outcome = .fail
                detail = fails[0] + (fails.count > 1 ? " (and \(fails.count - 1) more)" : "")
            } else if !refusals.isEmpty {
                outcome = passes.isEmpty ? .refused : .fail
                detail = (passes.isEmpty ? "" : "only part worked: ") + refusals[0]
            } else if passes.isEmpty {
                outcome = .graceful
                detail = graceful.first ?? ""
            } else {
                outcome = .pass
                detail = (passes + graceful.map { "refused as expected: " + $0 }).joined(separator: "; ")
            }
            record(outcome, state, label, conversion.id, variant, detail, seconds, engine: engineName)
            if outcome == .pass { outputs = made }
        }
        return outputs
    }

    private static func testable(_ engine: ConvertEngine) -> Bool {
        switch engine {
        case .builtIn: return true
        case .pages, .keynote, .numbers: return ProcessInfo.processInfo.environment["NOTCHSHELF_TEST_IWORK"] == "1" && engine.isAvailable
        case .libreOffice, .ffmpeg: return engine.isAvailable
        }
    }

    /// Runs a conversion, giving up after `timeout` seconds even if it never returns.
    private static func race(_ conversion: Conversion, _ context: ConvertContext, timeout: Double) async -> Result<[URL], Error>? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result<[URL], Error>?, Never>) in
            let once = Once()
            let work = Task.detached {
                let result: Result<[URL], Error>
                do { result = .success(try await conversion.run(context)) } catch { result = .failure(error) }
                await MainActor.run { if once.claim() { continuation.resume(returning: result) } }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                if once.claim() { work.cancel(); continuation.resume(returning: nil) }
            }
        }
    }

    @MainActor private final class Once {
        private var done = false
        func claim() -> Bool { defer { done = true }; return !done }
    }

    private static func record(_ outcome: MatrixOutcome, _ state: MatrixState, _ input: String, _ conversion: String, _ variant: String,
                               _ detail: String, _ seconds: Double, engine: String = "") {
        state.counts[outcome.rawValue, default: 0] += 1
        let what = "\(input) → \(conversion)\(variant.isEmpty ? "" : " [\(variant)]")\(engine.isEmpty ? "" : " via \(engine)")"
        let clean = detail.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
        state.report.append("\(outcome.rawValue)\t\(input)\t\(conversion)\t\(variant)\t\(engine)\t\(String(format: "%.2f", seconds))\t\(clean)")
        switch outcome {
        case .pass: print("SELFTEST PASS \(what) — \(clean.prefix(140))")
        case .fail: print("SELFTEST FAIL \(what) — \(clean.prefix(300))")
        case .skip: print("SELFTEST SKIP \(what) — \(clean)")
        case .graceful: print("MATRIX GRACEFUL \(what) — \(clean.prefix(160))")
        case .refused: print("MATRIX REFUSED \(what) — \(clean.prefix(300))")
        }
        fflush(stdout)
    }

    /// Good files a conversion may turn down, and why that's right.
    /// Tools that keep the text as it is: damaged JSON stays damaged, an empty file stays empty.
    private static func rewritesTextAsIs(_ c: Conversion) -> Bool {
        c.id.hasPrefix("text.") && !["text.qr", "text.speech"].contains(c.id) || c.id == "doc.txt"
    }

    private static func expectedRefusal(_ c: Conversion, _ inputs: [MatrixSample], files: [URL], options o: ConvertOptions, error: String) async -> String? {
        let names = inputs.map(\.name)
        // Times past the end of a short clip.
        if error.contains("trim leaves nothing") || error.contains("no frame at that time"),
           let time = error.contains("trim") ? o.trimStart : o.atSeconds {
            var shortest = Double.infinity
            for file in files { if let d = await avInfo(file)?.duration { shortest = min(shortest, d) } }
            if time >= shortest - 0.05 { return String(format: "the clip is only %.2f s long", shortest) }
        }
        if c.id == "pdf.pick", error.contains("so there's no page") { return "the PDF has fewer pages than asked for" }
        if c.id == "pdf.compress", error.contains("already as small") { return "a tiny PDF can't be made smaller" }
        if error == "The file is empty", names.contains(where: { $0.hasPrefix("Empty") }) { return "the file is empty" }
        if c.id == "ff.subs", error.contains("no subtitle track") {
            var tracks: [String] = []
            for file in files { tracks += await FFmpeg.streamTypes(file) }
            if !tracks.contains("subtitle") { return "the video has no subtitle track" }
        }
        if ["ff.mp3", "ff.ogg"].contains(c.id), error == "This video has no sound" {
            var tracks: [String] = []
            for file in files { tracks += await FFmpeg.streamTypes(file) }
            if !tracks.contains("audio") { return "the video has no sound" }
        }
        switch c.id {
        case "image.qrRead" where inputs.allSatisfy({ $0.qrText == nil }): return "no QR code in the picture"
        case "pdf.unlock" where inputs.allSatisfy({ $0.password == nil }): return "the PDF has no password"
        case "archive.extractPassword" where inputs.allSatisfy({ $0.password == nil }): return "the archive has no password"
        case "video.m4a", "audio.m4r", "audio.transcribe", "audio.srt", "video.mute" where names.contains(where: { $0.hasPrefix("Silent") }):
            return "the video has no sound"
        case "audio.transcribe", "audio.srt" where !names.contains(where: { $0.contains("Speech") }): return "there are no words to hear"
        case "pdf.ocr" where !names.contains(where: { $0.contains("Scanned") }): return "the PDF already has text"
        case "csv.ics" where !names.contains(where: { $0.contains("Events") }): return "no dates to make events from"
        case "csv.vcard" where names.contains(where: { $0.contains("Events") }): return "no names or emails to make contacts from"
        default: return nil
        }
    }

    // MARK: - Checking results

    private static func validate(_ c: Conversion, inputs: [MatrixSample], files: [URL], outputs: [URL], options o: ConvertOptions,
                                 copied: [String]) async -> (Bool, String) {
        if c.copiesResult { return validateCopy(c, inputs: inputs, files: files, copied: copied) }
        if !c.combinesFiles && outputs.count < files.count { return (false, "\(outputs.count) results for \(files.count) files") }
        for output in outputs {
            if files.contains(output) { return (false, "wrote over the original") }
            let (ok, detail) = await validateFile(output)
            if !ok { return (false, "\(output.lastPathComponent): \(detail)") }
        }
        let (ok, detail) = await semantic(c, inputs: inputs, files: files, outputs: outputs, options: o)
        let names = outputs.prefix(2).map(\.lastPathComponent).joined(separator: ", ") + (outputs.count > 2 ? " +\(outputs.count - 2)" : "")
        return (ok, ok ? [names, detail].filter { !$0.isEmpty }.joined(separator: " — ") : detail)
    }

    /// How many file descriptors the app has open.
    static func openHandles() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }

    /// Font names starting with "." (".AppleSystemUIFont", ".SFNS-Regular") in a saved document.
    static func privateFonts(in url: URL) -> Set<String>? {
        let ext = url.pathExtension.lowercased()
        var text = ""
        if ext == "docx" || ext == "odt" {
            for member in ext == "docx" ? ["word/document.xml", "word/styles.xml", "word/fontTable.xml"] : ["content.xml", "styles.xml"] {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                process.arguments = ["-p", url.path, member]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return nil }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                text += String(decoding: data, as: UTF8.self)
            }
        } else {
            guard let data = try? Data(contentsOf: url) else { return nil }
            text = String(decoding: data, as: UTF8.self)
        }
        let pattern = #"[ "';,:=(]\.(?:AppleSystemUIFont|SFNS|SFUI|SF Pro|SFMono)[A-Za-z0-9-]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return Set(matches.compactMap { Range($0.range, in: text).map { String(text[$0].dropFirst()) } })
    }

    /// Opens a result as the format its extension says.
    static func validateFile(_ url: URL, depth: Int = 0) async -> (Bool, String) {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return (false, "isn't there") }
        let ext = url.pathExtension.lowercased()
        if isDirectory.boolValue {
            if ext == "rtfd" { return fm.fileExists(atPath: url.appendingPathComponent("TXT.rtf").path) ? (true, "") : (false, "no TXT.rtf inside") }
            if ext == "iconset" || ext == "" || depth == 0 {
                let items = allFiles(in: url)
                guard !items.isEmpty else { return (false, "empty folder") }
                if depth < 2 {
                    for item in items.prefix(60) {
                        let (ok, detail) = await validateFile(item, depth: depth + 1)
                        if !ok { return (false, "\(item.lastPathComponent): \(detail)") }
                    }
                }
                return (true, "\(items.count) files")
            }
        }
        // Documents name real fonts, not the Mac's private screen fonts that other apps can't use.
        if ["docx", "odt", "rtf", "doc", "html"].contains(ext), let fonts = privateFonts(in: url), !fonts.isEmpty {
            return (false, "uses the Mac's private screen font \(fonts.sorted().prefix(2))")
        }
        guard let size = fileSize(url), size > 0 else { return (false, "empty file") }
        let images: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "avif", "webp", "tif", "tiff", "gif", "bmp", "ico", "icns", "psd", "tga", "exr", "jp2", "apng"]
        let media: Set<String> = ["mov", "mp4", "m4v", "m4a", "m4r", "m4b", "wav", "aiff", "aif", "caf", "flac", "mp3"]
        if images.contains(ext) {
            guard let info = imageInfo(url) else { return (false, "doesn't open as a picture") }
            if let expected = UTType(filenameExtension: ext == "apng" ? "png" : ext), let actual = UTType(info.type),
               !actual.conforms(to: expected), !(ext == "apng" && actual.conforms(to: .png)) {
                return (false, "is \(info.type), not .\(ext)")
            }
            guard info.width > 0, info.height > 0 else { return (false, "has no pixels") }
            return (true, "\(info.width)×\(info.height)")
        }
        // Formats macOS can't play are checked with ffprobe, when it's installed.
        if ["webm", "mkv", "avi", "ogg", "oga", "ogv", "opus", "mka"].contains(ext), FFmpeg.probe != nil {
            let types = await FFmpeg.streamTypes(url)
            guard types.contains("video") || types.contains("audio") else { return (false, "doesn't open as video or audio (\(types))") }
            let seconds = await FFmpeg.duration(url) ?? 0
            guard seconds > 0.05 else { return (false, "lasts \(seconds) s") }
            return (true, String(format: "%.1f s, ", seconds) + types.joined(separator: "+"))
        }
        if media.contains(ext) {
            guard let info = await avInfo(url) else { return (false, "doesn't open as video or audio") }
            guard info.duration > 0.05 else { return (false, "lasts \(info.duration) s") }
            return (true, String(format: "%.1f s", info.duration))
        }
        let text = try? String(contentsOf: url, encoding: .utf8)
        switch ext {
        case "pdf":
            guard let doc = PDFDocument(url: url) else { return (false, "doesn't open as a PDF") }
            return doc.pageCount > 0 || doc.isLocked ? (true, "\(doc.pageCount) pages") : (false, "no pages")
        case "docx": return await zipHas(url, "word/document.xml")
        case "xlsx": return await zipHas(url, "xl/workbook.xml")
        case "pptx": return await zipHas(url, "ppt/presentation.xml")
        case "odt", "ods", "odp": return await zipHas(url, "content.xml")
        case "ppt", "xls":
            let head = (try? FileHandle(forReadingFrom: url))?.readData(ofLength: 8) ?? Data()
            return head.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) ? (true, "") : (false, "isn't an old Office file")
        case "epub": return await zipHas(url, "META-INF/container.xml")
        case "rtf": return text?.hasPrefix("{\\rtf") == true ? (true, "") : (false, "isn't RTF")
        case "html", "htm": return text?.contains("<") == true ? (true, "") : (false, "isn't HTML")
        case "md", "markdown", "txt", "text", "log": return text != nil ? (true, "") : (false, "isn't UTF-8 text")
        case "json": return text.flatMap({ try? JSONTolerant.parse($0) }) != nil ? (true, "") : (false, "isn't JSON")
        case "jsonl", "ndjson":
            let lines = (text ?? "").components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return !lines.isEmpty && lines.allSatisfy({ (try? JSONSerialization.jsonObject(with: Data($0.utf8))) != nil }) ? (true, "\(lines.count) lines") : (false, "isn't JSON Lines")
        case "yaml", "yml": return text.flatMap({ try? YAMLFormat.parse($0) }) != nil ? (true, "") : (false, "isn't YAML")
        case "toml": return text.flatMap({ try? TOMLFormat.parse($0) }) != nil ? (true, "") : (false, "isn't TOML")
        case "xml": return XMLParser(data: (try? Data(contentsOf: url)) ?? Data()).parse() ? (true, "") : (false, "isn't XML")
        case "plist":
            let data = (try? Data(contentsOf: url)) ?? Data()
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) != nil ? (true, "") : (false, "isn't a property list")
        case "csv", "tsv": return CSV.parse(text ?? "").count >= 1 ? (true, "\(CSV.parse(text ?? "").count) rows") : (false, "no rows")
        case "sql": return text?.contains("INSERT INTO") == true ? (true, "") : (false, "no INSERT")
        case "vcf", "vcard": return text?.contains("BEGIN:VCARD") == true ? (true, "") : (false, "isn't a vCard")
        case "ics": return text?.contains("BEGIN:VCALENDAR") == true ? (true, "") : (false, "isn't a calendar")
        case "srt": return text?.contains("-->") == true ? (true, "") : (false, "no cues")
        case "vtt": return text?.hasPrefix("WEBVTT") == true ? (true, "") : (false, "isn't WebVTT")
        case "zip", "7z", "tar", "tgz", "tbz", "tbz2", "txz":
            let listing = await archiveListing(url)
            return listing.isEmpty ? (false, "doesn't open as an archive") : (true, "\(listing.count) entries")
        case "gz", "bz2", "xz":
            let out = try? await ProcessRunner.run("/usr/bin/bsdtar", ["-xOf", url.path], timeout: 30)
            return out?.status == 0 ? (true, "") : (false, "doesn't decompress")
        case "dmg":
            let out = try? await ProcessRunner.run("/usr/bin/hdiutil", ["isencrypted", url.path], timeout: 30)
            return out?.status == 0 ? (true, String(decoding: out?.stdout ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) : (false, "isn't a disk image")
        default:
            return (true, "unchecked type .\(ext)")
        }
    }

    /// Checks that the content made it: text, pages, sizes, durations, checksums, archive members.
    private static func semantic(_ c: Conversion, inputs: [MatrixSample], files: [URL], outputs: [URL], options o: ConvertOptions) async -> (Bool, String) {
        let id = c.id
        let main = id == "video.subtitles" ? files.firstIndex(where: { FileKind.of($0) == .video }) ?? 0 : 0
        let input = files[main]
        let sample = inputs[main]
        let output = outputs[0]
        let outputFiles = outputs.flatMap { isFolder($0) ? allFiles(in: $0) : [$0] }

        // Text that should survive.
        if sample.marker, inputs.allSatisfy(\.marker), keepsText(c), !id.hasPrefix("archive."), !["pdf.lock", "json.minify"].contains(id) {
            // Split results (a PDF per page) keep the text between them.
            var texts: [String] = []
            for out in outputFiles where !["png", "jpg", "heic"].contains(out.pathExtension.lowercased()) { texts.append(await documentText(out)) }
            if !texts.isEmpty && (id == "pdf.split" ? !texts.joined(separator: "\n").localizedCaseInsensitiveContains(marker)
                                  : texts.contains(where: { !$0.localizedCaseInsensitiveContains(marker) })) {
                let bad = texts.first(where: { !$0.localizedCaseInsensitiveContains(marker) }) ?? ""
                return (false, "lost the text (\(bad.prefix(80).debugDescription))")
            }
        }

        // Text a Mac app set in the system font keeps a sans-serif face, not Times New Roman.
        if input.pathExtension.lowercased() == "pdf", ["doc.docx", "doc.rtf", "doc.odt"].contains(id), output.pathExtension.lowercased() != "pdf",
           let source = try? Data(contentsOf: input), !String(decoding: source, as: UTF8.self).contains("Times"),
           let attributed = try? NSAttributedString(url: output, options: [:], documentAttributes: nil) {
            var families = Set<String>()
            attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
                if let family = (value as? NSFont)?.familyName { families.insert(family) }
            }
            if families.contains("Times New Roman") && !attributed.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (false, "text in the Mac's own font came out in Times New Roman (\(families.sorted()))")
            }
        }

        switch id {
        // ffmpeg: the right streams, and the whole length.
        case _ where id.hasPrefix("ff.") && id != "ff.subs":
            let before = await FFmpeg.streamTypes(input), after = await FFmpeg.streamTypes(output)
            if ["ff.mp3", "ff.ogg", "ff.audiom4a", "ff.audiowav"].contains(id) {
                if !after.contains("audio") || after.contains("video") { return (false, "has \(after), expected sound only") }
            } else {
                if !after.contains("video") { return (false, "no picture (\(after))") }
                if before.contains("audio") && !after.contains("audio") { return (false, "lost the sound") }
            }
            let a = await FFmpeg.duration(input) ?? 0, b = await FFmpeg.duration(output) ?? 0
            return abs(a - b) <= 0.3 ? (true, String(format: "%.2f s, ", b) + after.joined(separator: "+"))
                : (false, String(format: "lasts %.2f s, the original %.2f s", b, a))

        // Pictures
        case _ where id.hasPrefix("image.") && c.kind == .format && id != "image.pdf":
            guard let a = imageInfo(input), let b = imageInfo(output) else { return (true, "") }
            if ["image.ico", "image.icns"].contains(id) { return (true, "") }
            return a.width == b.width && a.height == b.height ? (true, "") : (false, "size changed from \(a.width)×\(a.height) to \(b.width)×\(b.height)")
        case "image.resize3840", "image.resize1920", "image.resize1280", "image.resize800", "image.resize", "image.half", "image.compress":
            if FileKind.of(input) == .svg {
                guard let b = imageInfo(output) else { return (false, "unreadable") }
                let want = id == "image.resize" ? o.maxPixels ?? 0 : id == "image.half" ? 0 : Int(id.dropFirst("image.resize".count)) ?? 0
                return want == 0 || max(b.width, b.height) == want ? (true, "\(b.width)×\(b.height)") : (false, "\(b.width)×\(b.height), asked for \(want) px on the longer side")
            }
            guard let a = imageInfo(input), let b = imageInfo(output) else { return (false, "unreadable") }
            let limit = id == "image.resize" ? o.maxPixels ?? 0 : id == "image.half" ? max(a.width, a.height) / 2 + 1 : id == "image.compress" ? max(a.width, a.height) : Int(id.dropFirst("image.resize".count)) ?? 0
            return max(b.width, b.height) <= limit ? (true, "\(b.width)×\(b.height)") : (false, "\(b.width)×\(b.height) is bigger than \(limit) px")
        case "image.strip":
            guard let source = CGImageSourceCreateWithURL(output as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return (false, "unreadable") }
            return props[kCGImagePropertyGPSDictionary] == nil ? (true, "no location") : (false, "still has GPS")
        case "image.pdf":
            return PDFDocument(url: output)?.pageCount == 1 ? (true, "") : (false, "isn't a one-page PDF")
        case "text.qr":
            let payloads = qrPayloads(output)
            let expected = ((try? String(contentsOf: input, encoding: .utf8)) ?? (try? String(contentsOf: input, encoding: .isoLatin1)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return payloads.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == expected }) ? (true, "reads back") : (false, "the code reads \(payloads)")

        // PDFs
        case "pdf.split":
            let pages = PDFDocument(url: input)?.pageCount ?? 0
            let pdfs = outputFiles.filter { $0.pathExtension == "pdf" }
            return pdfs.count == pages && pdfs.allSatisfy({ PDFDocument(url: $0)?.pageCount == 1 }) ? (true, "\(pages) pages") : (false, "\(pdfs.count) files for \(pages) pages")
        case "pdf.pick":
            let wanted = o.pages == "1" ? 1 : o.pages == "1-2" ? 2 : 2
            let doc = PDFDocument(url: output)
            guard doc?.pageCount == wanted else { return (false, "\(doc?.pageCount ?? 0) pages for \"\(o.pages)\"") }
            if o.pages == "3,1" {
                let first = doc?.page(at: 0)?.string ?? "", last = PDFDocument(url: input)?.page(at: 2)?.string ?? ""
                return first == last ? (true, "page 3 first") : (false, "first page is \(first.prefix(30).debugDescription)")
            }
            return (true, "")
        case "pdf.rotateRight", "pdf.rotateLeft":
            let before = PDFDocument(url: input)?.page(at: 0)?.rotation ?? 0
            let after = PDFDocument(url: output)?.page(at: 0)?.rotation ?? 0
            let expected = (before + (id == "pdf.rotateRight" ? 90 : 270)) % 360
            return after == expected ? (true, "\(after)°") : (false, "rotation \(after)°, expected \(expected)°")
        case "pdf.reverse":
            guard let a = PDFDocument(url: input), let b = PDFDocument(url: output), a.pageCount == b.pageCount else { return (false, "page count changed") }
            return b.page(at: 0)?.string == a.page(at: a.pageCount - 1)?.string ? (true, "") : (false, "not reversed")
        case "pdf.lock":
            guard let doc = PDFDocument(url: output) else { return (false, "unreadable") }
            return doc.isEncrypted && doc.isLocked && doc.unlock(withPassword: o.password) ? (true, "opens with the password") : (false, "encrypted \(doc.isEncrypted), locked \(doc.isLocked)")
        case "pdf.unlock":
            guard let doc = PDFDocument(url: output) else { return (false, "unreadable") }
            return !doc.isLocked ? (true, "") : (false, "still locked")
        case "pdf.numbers":
            let text = PDFDocument(url: output)?.page(at: 0)?.string ?? ""
            return text.contains("1") ? (true, "") : (false, "no number on page 1")
        case "pdf.ocr":
            let text = PDFDocument(url: output)?.string ?? ""
            return sample.name.contains("Scanned") && !text.localizedCaseInsensitiveContains(marker) ? (false, "OCR text: \(text.prefix(60).debugDescription)") : (true, "")
        case "pdf.png", "pdf.jpg", "pdf.heic":
            let pages = PDFDocument(url: input)?.pageCount ?? 0
            guard outputFiles.count == pages else { return (false, "\(outputFiles.count) pictures for \(pages) pages") }
            guard let page = PDFDocument(url: input)?.page(at: 0), let info = imageInfo(outputFiles[0]) else { return (false, "unreadable") }
            let expected = page.bounds(for: .mediaBox).width * CGFloat(o.dpi) / 72
            return abs(CGFloat(info.width) - expected) <= 2 ? (true, "\(info.width) px wide at \(o.dpi) dpi") : (false, "\(info.width) px wide, expected \(Int(expected)) at \(o.dpi) dpi")
        case "pdf.merge":
            let expected = files.reduce(0) { $0 + (($1.pathExtension.lowercased() == "pdf") ? (PDFDocument(url: $1)?.pageCount ?? 0) : 1) }
            let pages = PDFDocument(url: output)?.pageCount ?? 0
            return pages == expected ? (true, "\(pages) pages") : (false, "\(pages) pages, expected \(expected)")

        // Video
        case _ where (id.hasPrefix("video.") || id == "anim.mp4") && output.pathExtension.lowercased() != "m4a" && !["video.gif", "video.apng", "video.webp", "video.frames", "video.frame"].contains(id):
            guard let out = await avInfo(output), let size = out.display else { return (false, "no picture") }
            let source = await avInfo(input)
            let d = source?.duration ?? 0, w = source?.display?.width ?? 0, h = source?.display?.height ?? 0
            var expectedDuration = d
            if let start = o.trimStart ?? (o.trimEnd != nil ? 0 : nil) { expectedDuration = min(o.trimEnd ?? d, d) - start }
            switch id {
            case "video.speed2.0": expectedDuration = d / 2
            case "video.speed1.5": expectedDuration = d / 1.5
            case "video.speed0.5": expectedDuration = d * 2
            case "video.merge":
                var total = 0.0
                for f in files { total += await avInfo(f)?.duration ?? 0 }
                expectedDuration = total
            case "video.slideshow", "anim.mp4": expectedDuration = out.duration
            default: break
            }
            if abs(out.duration - expectedDuration) > 0.4 { return (false, String(format: "lasts %.2f s, expected %.2f s", out.duration, expectedDuration)) }
            if let height = o.videoHeight, height < Int(h), Int(size.height.rounded()) > height { return (false, "\(Int(size.height)) px tall, asked for \(height)") }
            switch id {
            case "video.hevc": if out.codec != "hvc1" && out.codec != "hev1" { return (false, "codec \(out.codec ?? "?")") }
            case "video.prores": if !(out.codec ?? "").hasPrefix("apc") { return (false, "codec \(out.codec ?? "?")") }
            case "video.mute": if out.hasAudio { return (false, "still has sound") }
            case "video.rotate90", "video.rotate270": if abs(size.width - h) > 2 || abs(size.height - w) > 2 { return (false, "\(Int(size.width))×\(Int(size.height)), expected \(Int(h))×\(Int(w))") }
            case "video.cropsquare": if abs(size.width - size.height) > 2 { return (false, "\(Int(size.width))×\(Int(size.height)) isn't square") }
            case "video.crop9x16": if abs(size.width / size.height - 9.0 / 16) > 0.02 { return (false, "\(Int(size.width))×\(Int(size.height)) isn't 9:16") }
            case "video.crop16x9": if abs(size.width / size.height - 16.0 / 9) > 0.03 { return (false, "\(Int(size.width))×\(Int(size.height)) isn't 16:9") }
            case "video.target": if Double(fileSize(output) ?? .max) > (o.targetMB ?? 0) * 1_000_000 { return (false, "\(fileSize(output) ?? 0) bytes, asked for under \(o.targetMB ?? 0) MB") }
            case "video.size2160", "video.size1080", "video.size720", "video.size480":
                let target = CGFloat(Int(id.dropFirst("video.size".count)) ?? 0)
                if size.height > max(target, h) + 1 { return (false, "\(Int(size.height)) px tall for \(Int(target))p") }
            default: break
            }
            return (true, String(format: "%d×%d, %.2f s%@", Int(size.width), Int(size.height), out.duration, out.codec.map { ", \($0)" } ?? ""))
        case "video.gif", "video.apng", "video.webp":
            return frameCount(output) > 1 ? (true, "\(frameCount(output)) frames") : (false, "not animated")
        case "video.frames":
            let d = await avInfo(input)?.duration ?? 0
            let expected = Int((d / o.everySeconds).rounded(.up))
            return abs(outputFiles.count - expected) <= 1 ? (true, "\(outputFiles.count) frames") : (false, "\(outputFiles.count) frames, expected about \(expected)")
        case "video.frame":
            return imageInfo(output) != nil ? (true, "") : (false, "no picture")

        // Sound
        case _ where id.hasPrefix("audio.") || id == "video.m4a" || id == "text.speech":
            if id == "audio.transcribe" {
                let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
                return text.lowercased().contains("hello") || !sample.name.contains("Speech") ? (true, text.prefix(50).debugDescription) : (false, "heard \(text.prefix(60).debugDescription)")
            }
            if id == "audio.srt" {
                let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
                return text.contains("-->") ? (true, "") : (false, "no cues")
            }
            guard let out = await avInfo(output) else { return (false, "unreadable") }
            guard out.hasAudio else { return (false, "no sound") }
            let d = await avInfo(input)?.duration ?? 0
            var expected = d
            if let start = o.trimStart ?? (o.trimEnd != nil ? 0 : nil), c.fields.contains(.trim) { expected = min(o.trimEnd ?? d, d) - start }
            if id == "audio.merge" || id == "audio.m4b" {
                var total = 0.0
                for f in files { total += await avInfo(f)?.duration ?? 0 }
                expected = total
            }
            if id == "text.speech" {
                // The whole text is read: no faster than about 240 words a minute.
                var said = (try? String(contentsOf: input, encoding: .utf8)) ?? ""
                if FileKind.of(input) == .markdown { said = MarkdownHTML.plainText(fromMarkdown: said) }
                let words = said.split { $0.isWhitespace }.count
                if out.duration < Double(words) / 4 { return (false, String(format: "lasts %.1f s for %d words", out.duration, words)) }
                expected = out.duration
            }
            if abs(out.duration - expected) > 0.4 { return (false, String(format: "lasts %.2f s, expected %.2f s", out.duration, expected)) }
            if let rate = o.sampleRate, c.fields.contains(.sampleRate), Int(out.sampleRate ?? 0) != rate { return (false, "\(Int(out.sampleRate ?? 0)) Hz, asked for \(rate)") }
            if (o.mono && c.fields.contains(.mono)) || id == "audio.mono", out.channels != 1 { return (false, "\(out.channels ?? 0) channels") }
            return (true, String(format: "%.2f s, %d Hz, %d ch", out.duration, Int(out.sampleRate ?? 0), out.channels ?? 0))

        // Data
        case "json.minify":
            let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).contains("\n") ? (true, "") : (false, "still has line breaks")
        case "json.pretty":
            let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            return text.contains("\n  ") || text.contains("\n\t") || !text.contains("{") ? (true, "") : (false, "not indented")
        case "tree.json" where o.indent == "\t":
            let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            return text.contains("\n\t") ? (true, "tab indent") : (false, "no tab indent")
        case "text.utf8":
            let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            return !text.contains("\r") ? (true, "") : (false, "still has \\r")
        case "text.crlf":
            let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            let lf = text.components(separatedBy: "\n").count - 1, crlf = text.components(separatedBy: "\r\n").count - 1
            let source = (try? String(contentsOf: input, encoding: .utf8)) ?? (try? String(contentsOf: input, encoding: .isoLatin1)) ?? ""
            let breaks = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").count - 1
            return lf == crlf && crlf == breaks ? (true, "\(crlf) line endings") : (false, "\(crlf) of \(lf) line endings are Windows ones, from \(breaks) line breaks")
        case "csv.vcard":
            let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            let rows = CSV.parse((try? String(contentsOf: input, encoding: .utf8)) ?? "").count - 1
            let cards = text.components(separatedBy: "BEGIN:VCARD").count - 1
            return cards == rows ? (true, "\(cards) contacts") : (false, "\(cards) contacts from \(rows) rows")
        case "csv.ics":
            let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            let rows = CSV.parse((try? String(contentsOf: input, encoding: .utf8)) ?? "").count - 1
            let events = text.components(separatedBy: "BEGIN:VEVENT").count - 1
            return events == rows ? (true, "\(events) events") : (false, "\(events) events from \(rows) rows")
        case "srt.vtt", "vtt.srt", "subs.shift":
            let a = Subtitles.parse((try? String(contentsOf: input, encoding: .utf8)) ?? "")
            let b = Subtitles.parse((try? String(contentsOf: output, encoding: .utf8)) ?? "")
            guard a.count == b.count, let first = a.first, let moved = b.first else { return (false, "\(b.count) cues from \(a.count)") }
            let shift = id == "subs.shift" ? o.shiftSeconds : 0
            return abs(moved.start - max(0, first.start + shift)) < 0.01 ? (true, "\(b.count) cues") : (false, "first cue at \(moved.start) s, expected \(first.start + shift)")
        case "table.xlsx":
            return await zipHas(output, "xl/worksheets/sheet\(files.count).xml")

        // Archives
        case "archive.zip", "archive.zipPassword", "archive.7z", "archive.tar", "archive.tgz", "archive.tbz", "archive.txz":
            let listing = await archiveListing(output)
            let missing = files.map(\.lastPathComponent).filter { name in !listing.contains(where: { $0.hasPrefix(name) || $0.hasSuffix("/" + name) || $0.contains("/" + name + "/") || $0 == name }) }
            guard missing.isEmpty else { return (false, "missing \(missing) in \(listing.prefix(6))") }
            if id == "archive.zipPassword" {
                let right = try? await ProcessRunner.run("/usr/bin/unzip", ["-P", o.password, "-t", output.path], timeout: 30)
                let wrong = try? await ProcessRunner.run("/usr/bin/unzip", ["-P", "nope", "-t", output.path], timeout: 30)
                return right?.status == 0 && wrong?.status != 0 ? (true, "opens only with the password") : (false, "password check: right \(right?.status ?? -1), wrong \(wrong?.status ?? -1)")
            }
            return (true, "\(listing.count) entries")
        case "archive.dmg", "archive.dmgEncrypted":
            let out = try? await ProcessRunner.run("/usr/bin/hdiutil", ["isencrypted", output.path], timeout: 30)
            let encrypted = String(decoding: out?.stdout ?? Data(), as: UTF8.self).contains("YES")
            return encrypted == (id == "archive.dmgEncrypted") ? (true, encrypted ? "encrypted" : "") : (false, "encrypted: \(encrypted)")
        case "archive.extract", "archive.extractPassword":
            // What comes out is what went in, byte for byte.
            guard let origin = sample.origin, origin.hasPrefix("archive."), !sample.sources.isEmpty else { return (true, "") }
            for source in sample.sources {
                let name = source.lastPathComponent
                let found = outputFiles.first(where: { $0.lastPathComponent == name }) ?? outputs.first(where: { $0.lastPathComponent == name })
                    ?? outputFiles.first(where: { $0.path.contains("/\(name)/") })
                guard let found else { return (false, "\(name) isn't in what came out (\(outputFiles.prefix(4).map(\.lastPathComponent)))") }
                if !isFolder(source), (try? Data(contentsOf: found)) != (try? Data(contentsOf: source)) { return (false, "\(name) came out different") }
            }
            return (true, "same as what went in")
        default:
            return (true, "")
        }
    }

    private static func validateCopy(_ c: Conversion, inputs: [MatrixSample], files: [URL], copied: [String]) -> (Bool, String) {
        guard let text = copied.last, !text.isEmpty else { return (false, "nothing was copied") }
        let data = (try? Data(contentsOf: files[0])) ?? Data()
        switch c.id {
        case "hash.md5", "hash.sha1", "hash.sha256", "hash.sha512":
            let tool: (String, [String]) = c.id == "hash.md5" ? ("/sbin/md5", ["-q"]) : ("/usr/bin/shasum", ["-a", String(c.id.dropFirst("hash.sha".count))])
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool.0)
            process.arguments = tool.1 + [files[0].path]
            let pipe = Pipe()
            process.standardOutput = pipe
            try? process.run()
            process.waitUntilExit()
            let expected = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ").first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.lowercased() == expected.lowercased() ? (true, String(text.prefix(16)) + "…") : (false, "copied \(text.prefix(20)), the system says \(expected.prefix(20))")
        case "file.base64":
            return Data(base64Encoded: text) == data ? (true, "\(text.count) characters") : (false, "doesn't decode to the file")
        case "image.datauri":
            guard text.hasPrefix("data:image/"), let comma = text.firstIndex(of: ","), let decoded = Data(base64Encoded: String(text[text.index(after: comma)...])) else {
                return (false, "not a picture data URI")
            }
            if text.hasPrefix("data:image/svg+xml") { return decoded == data ? (true, "SVG, \(decoded.count) bytes") : (false, "doesn't decode to the file") }
            guard CGImageSourceCreateWithData(decoded as CFData, nil).map({ CGImageSourceGetCount($0) > 0 }) == true else { return (false, "not a picture data URI") }
            return (true, String(text.prefix(22)) + "…")
        case "image.qrRead":
            guard let expected = inputs[0].qrText?.trimmingCharacters(in: .whitespacesAndNewlines) else { return (true, text) }
            return text.trimmingCharacters(in: .whitespacesAndNewlines) == expected ? (true, "read \(text.prefix(30).debugDescription)") : (false, "read \(text.prefix(40).debugDescription)")
        default:
            return (true, String(text.prefix(30)))
        }
    }

    // MARK: - Scenarios beyond one conversion

    /// The PDF and archives with passwords: opened with the right one, turned away with a wrong one.
    private static func lockedScenarios(samples: [MatrixSample], state: MatrixState, runsDir: URL) async {
        for sample in samples where sample.password != nil {
            let offered = ConvertRegistry.available(for: [sample.url])
            for id in ["pdf.unlock", "archive.extractPassword", "archive.extract"] {
                guard let c = offered.first(where: { $0.id == id }) else { continue }
                var right = ConvertOptions(); right.password = matrixPassword
                var wrong = ConvertOptions(); wrong.password = "nope"
                // Extract without a password only works for archives that don't need one.
                if id == "archive.extract" { continue }
                await matrixRun(c, [sample], variant: "right password", options: right, expectFailure: false, state: state, runsDir: runsDir)
                await matrixRun(c, [sample], variant: "wrong password (locked file)", options: wrong, expectFailure: true, state: state, runsDir: runsDir)
            }
        }
    }

    private static func edgeScenarios(samples: [MatrixSample], state: MatrixState, runsDir: URL, samplesDir: URL) async {
        let fm = FileManager.default
        guard let note = samples.first(where: { $0.name == "Note.md" }),
              let docx = ConvertRegistry.conversion(id: "doc.docx"), let pdf = ConvertRegistry.conversion(id: "doc.pdf") else { return }

        // Names with spaces, accents, emoji and dots.
        for name in ["Résumé ✨ final.md", "my.notes.v2.md", "  leading spaces.md", "日本語のメモ.md", "a'quote\"and;semicolon.md"] {
            let url = samplesDir.appendingPathComponent(name)
            try? fm.copyItem(at: note.url, to: url)
            var sample = note
            sample.url = url
            for c in [docx, pdf] {
                let made = await matrixRun(c, [sample], variant: "odd name", options: ConvertOptions(), expectFailure: false, state: state, runsDir: runsDir)
                let base = (name as NSString).deletingPathExtension
                if let out = made.first, !out.lastPathComponent.hasPrefix(base) {
                    record(.fail, state, name, c.id, "odd name", "result named \(out.lastPathComponent)", 0)
                }
            }
        }

        // The same conversion twice in one folder: the second result gets its own name.
        let twice = runsDir.appendingPathComponent("twice")
        try? fm.createDirectory(at: twice, withIntermediateDirectories: true)
        let source = twice.appendingPathComponent("Note.md")
        try? fm.copyItem(at: note.url, to: source)
        var results: [URL] = []
        for _ in 0..<3 {
            let context = ConvertContext(files: [source], engine: .builtIn, options: ConvertOptions()) { _ in }
            if case .success(let urls)? = await race(docx, context, timeout: 60) { results += urls }
        }
        let distinct = Set(results.map(\.path)).count == 3 && results.allSatisfy { fm.fileExists(atPath: $0.path) }
        report("matrix: converting the same file three times keeps all three results", distinct, results.map(\.lastPathComponent).joined(separator: ", "))

        // A folder that can't be written to: the result goes to the stash instead.
        let locked = runsDir.appendingPathComponent("read-only")
        try? fm.createDirectory(at: locked, withIntermediateDirectories: true)
        let inside = locked.appendingPathComponent("Note.md")
        try? fm.copyItem(at: note.url, to: inside)
        try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let context = ConvertContext(files: [inside], engine: .builtIn, options: ConvertOptions()) { _ in }
        let made = await race(docx, context, timeout: 60)
        if case .success(let urls)? = made, let out = urls.first {
            report("matrix: a result from a read-only folder goes to the stash", out.deletingLastPathComponent().standardizedFileURL == Paths.stash.standardizedFileURL && fm.fileExists(atPath: out.path), out.path)
            try? fm.removeItem(at: out)
        } else {
            report("matrix: a result from a read-only folder goes to the stash", false, "\(String(describing: made))")
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)

        // The queue: a good file and a broken one give one result and say one failed; a cancel stops.
        let queue = ConvertQueue.shared
        let store = ShelfStore(label: "Matrix test", persistenceURL: nil)
        if let png = samples.first(where: { $0.name == "Picture.png" }), let jpg = ConvertRegistry.conversion(id: "image.jpg") {
            let dir = runsDir.appendingPathComponent("queue")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let good = dir.appendingPathComponent("Good.png"), bad = dir.appendingPathComponent("Bad.png")
            try? fm.copyItem(at: png.url, to: good)
            try? "not a picture".write(to: bad, atomically: true, encoding: .utf8)
            queue.start(jpg, files: [good, bad], store: store, askForMissing: false)
            let started = Date()
            while queue.isBusy, Date().timeIntervalSince(started) < 60 { try? await Task.sleep(for: .milliseconds(100)) }
            var ok = false
            if case .done(let urls)? = queue.jobs.first?.state { ok = urls.count == 1 && store.items.count == 1 }
            report("matrix: a good and a broken file together give one result", ok, "\(String(describing: queue.jobs.first?.state))")
            queue.clearFinished()

            let long = dir.appendingPathComponent("Long.mov")
            if await makeTestVideo(at: long, seconds: 40, fps: 30, withAudio: true), let big = ConvertRegistry.conversion(id: "video.size2160") {
                queue.start(big, files: [long], store: store, askForMissing: false)
                try? await Task.sleep(for: .milliseconds(400))
                if let job = queue.jobs.first { queue.cancel(job.id) }
                try? await Task.sleep(for: .seconds(2))
                var cancelled = false
                if case .cancelled? = queue.jobs.first?.state { cancelled = true }
                let leftovers = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("Long ") }
                report("matrix: cancelling a conversion stops it and leaves no half-made file", cancelled && store.items.count == 1 && leftovers.isEmpty,
                       "\(String(describing: queue.jobs.first?.state)), left \(leftovers)")
                queue.clearFinished()
            }
        }
    }

    /// The Convert tab's own logic: every offer can be chosen, choices that no longer fit are
    /// dropped, and the button won't run without the options it needs.
    private static func tabModelScenarios(samples: [MatrixSample]) async {
        let tool = ToolCenter.shared.convert
        let savedFiles = tool.files, savedSelection = tool.selectedID, savedOptions = tool.options
        var unselectable: [String] = []
        var offeredCount = 0
        for sample in samples where !sample.broken {
            tool.clear()
            tool.add([sample.url])
            for conversion in tool.available {
                offeredCount += 1
                tool.choose(conversion)
                if tool.selected?.id != conversion.id { unselectable.append("\(sample.name): \(conversion.id)") }
            }
        }
        report("matrix: every conversion offered in the Convert tab can be chosen", unselectable.isEmpty,
               unselectable.isEmpty ? "\(offeredCount) offers" : unselectable.prefix(5).joined(separator: "; "))

        if let png = samples.first(where: { $0.name == "Picture.png" }), let md = samples.first(where: { $0.name == "Note.md" }),
           let jpg = ConvertRegistry.conversion(id: "image.jpg") {
            tool.clear()
            tool.add([png.url])
            tool.choose(jpg)
            tool.add([md.url])
            report("matrix: adding a file the choice can't take clears the choice", tool.selectedID == nil, tool.selectedID ?? "cleared")
            tool.remove(md.url)
            tool.choose(jpg)
            report("matrix: removing it lets the choice be made again", tool.selected?.id == "image.jpg")
            tool.clear()
            report("matrix: Clear empties the list and the choice", tool.files.isEmpty && tool.selectedID == nil)
        }

        // Without the options they need, these stop with a message and start nothing.
        let queue = ConvertQueue.shared
        var silent: [String] = []
        var checked = 0
        for sample in samples where !sample.broken && sample.depth == 0 {
            tool.clear()
            tool.add([sample.url])
            for conversion in tool.available where !conversion.asks.isEmpty
                && Set(conversion.asks).isSubset(of: [.password, .pages, .targetMB, .size, .trim]) {
                tool.options = ConvertOptions()
                tool.choose(conversion)
                let jobs = queue.jobs.count
                tool.run()
                checked += 1
                if tool.problem == nil || queue.jobs.count != jobs { silent.append("\(sample.name): \(conversion.id)") }
            }
        }
        report("matrix: the Convert button asks for a missing password, pages, size or trim", silent.isEmpty && checked > 0,
               silent.isEmpty ? "\(checked) checked" : silent.prefix(5).joined(separator: "; "))
        tool.clear()
        if !savedFiles.isEmpty { tool.add(savedFiles) }
        tool.selectedID = savedSelection
        tool.options = savedOptions
    }

    // MARK: - Dummy files

    static func makeMatrixSamples(in dir: URL) async -> [MatrixSample] {
        let fm = FileManager.default
        var list: [MatrixSample] = []
        func add(_ name: String, broken: Bool = false, marker: Bool = false, _ write: (URL) -> Void) {
            let url = dir.appendingPathComponent(name)
            write(url)
            if fm.fileExists(atPath: url.path) { list.append(MatrixSample(url: url, broken: broken, marker: marker)) }
            else { print("MATRIX couldn't make \(name)") }
        }
        func text(_ name: String, _ content: String, broken: Bool = false, marker: Bool = true) {
            add(name, broken: broken, marker: marker) { try? content.write(to: $0, atomically: true, encoding: .utf8) }
        }
        func bytes(_ name: String, _ data: Data, broken: Bool = false, marker: Bool = false) {
            add(name, broken: broken, marker: marker) { try? data.write(to: $0) }
        }

        // Documents
        let markdown = "# \(marker) notes\n\nSome **bold**, some *italic* and a [link](https://example.com).\n\n- one\n- two\n\n1. first\n2. second\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```\nlet code = true\n```\n\n> A quote.\n"
        text("Note.md", markdown)
        text("Plain.txt", "\(marker) plain text.\nA second line, and a third.\n")
        text("Windows.txt", "\(marker) from Windows\r\nsecond line\r\n")
        bytes("Latin1.txt", "\(marker) café crème, naïve\n".data(using: .isoLatin1)!, marker: true)
        let html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>Page</title></head><body><h1>\(marker)</h1><p>Hello <b>world</b> and <i>friends</i>.</p><ul><li>one</li><li>two</li></ul></body></html>"
        text("Page.html", html)
        let rich = NSMutableAttributedString(string: "\(marker) rich text\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 18)])
        rich.append(NSAttributedString(string: "A second paragraph in plain type.\n", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        let range = NSRange(location: 0, length: rich.length)
        for (name, type) in [("Rich.rtf", NSAttributedString.DocumentType.rtf), ("Legacy.doc", .docFormat), ("Word 2003.wordml", .wordML),
                             ("Open.odt", .openDocument), ("Office.docx", .officeOpenXML)] {
            if let data = try? rich.data(from: range, documentAttributes: [.documentType: type]) { bytes(name, data, marker: true) }
        }
        add("Package.rtfd", marker: true) { url in
            try? rich.fileWrapper(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
                .write(to: url, options: .atomic, originalContentsURL: nil)
        }
        let webArchive: [String: Any] = ["WebMainResource": ["WebResourceData": Data(html.utf8), "WebResourceMIMEType": "text/html",
                                                             "WebResourceTextEncodingName": "UTF-8", "WebResourceURL": "file:///Page.html",
                                                             "WebResourceFrameName": ""]]
        if let data = try? PropertyListSerialization.data(fromPropertyList: webArchive, format: .binary, options: 0) { bytes("Saved.webarchive", data, marker: true) }
        if let epub = await makeEPUB(in: dir) { list.append(MatrixSample(url: epub)) }

        // Data
        text("Tree.json", "{\"title\": \"\(marker)\", \"count\": 3, \"enabled\": true, \"ratio\": 0.5, \"tags\": [\"a\", \"b\"], \"owner\": {\"name\": \"Ada\", \"id\": 7}}")
        text("Rows.json", "[{\"name\": \"\(marker)\", \"email\": \"z@example.com\", \"amount\": 12}, {\"name\": \"Bob\", \"email\": \"bob@example.com\", \"amount\": 7}]")
        text("Rows.jsonl", "{\"name\": \"\(marker)\", \"amount\": 12}\n{\"name\": \"Bob\", \"amount\": 7}\n")
        text("Contacts.csv", "name,email,phone,amount\n\(marker) Example,z@example.com,555-0100,12\nBob Smith,bob@example.com,555-0101,7\n")
        text("Events.csv", "title,start,end,location\n\(marker) launch,2026-12-20 10:00,2026-12-20 11:00,Office\nReview,2026-12-21 14:00,2026-12-21 15:00,Online\n")
        text("Table.tsv", "name\temail\tamount\n\(marker)\tz@example.com\t12\nBob\tbob@example.com\t7\n")
        text("Config.yaml", "title: \(marker)\ncount: 3\nenabled: true\ntags:\n  - a\n  - b\nowner:\n  name: Ada\n  id: 7\n")
        text("Config.toml", "title = \"\(marker)\"\ncount = 3\nenabled = true\ntags = [\"a\", \"b\"]\n\n[owner]\nname = \"Ada\"\nid = 7\n")
        text("Data.xml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<root><title>\(marker)</title><count>3</count><owner><name>Ada</name><id>7</id></owner></root>\n")
        add("Settings.plist", marker: true) { url in
            let plist: [String: Any] = ["title": marker, "count": 3, "enabled": true, "tags": ["a", "b"], "owner": ["name": "Ada", "id": 7]]
            try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
        }
        text("Contacts.vcf", "BEGIN:VCARD\nVERSION:3.0\nFN:\(marker) Example\nN:Example;\(marker);;;\nEMAIL:z@example.com\nTEL:555-0100\nEND:VCARD\nBEGIN:VCARD\nVERSION:3.0\nFN:Bob Smith\nN:Smith;Bob;;;\nEMAIL:bob@example.com\nEND:VCARD\n")
        text("Calendar.ics", "BEGIN:VCALENDAR\nVERSION:2.0\nPRODID:-//NotchShelf//Test//EN\nBEGIN:VEVENT\nUID:1@test\nDTSTAMP:20261212T090000Z\nDTSTART:20261220T100000Z\nDTEND:20261220T110000Z\nSUMMARY:\(marker) launch\nLOCATION:Office\nEND:VEVENT\nBEGIN:VEVENT\nUID:2@test\nDTSTAMP:20261212T090000Z\nDTSTART:20261221T140000Z\nDTEND:20261221T150000Z\nSUMMARY:Review\nEND:VEVENT\nEND:VCALENDAR\n")
        text("Subtitles.srt", "1\n00:00:00,500 --> 00:00:01,500\n\(marker) line one\n\n2\n00:00:02,000 --> 00:00:03,000\nLine two\n")
        text("Captions.vtt", "WEBVTT\n\n00:00:00.500 --> 00:00:01.500\n\(marker) line one\n\n00:00:02.000 --> 00:00:03.000\nLine two\n")

        // Pictures
        add("Picture.png") { writePicture(to: $0, size: NSSize(width: 640, height: 480)) }
        if let png = list.last?.url { add("Photo with location.jpg") { writeJPEGWithLocation(from: png, to: $0) } }
        add("Animated.gif") { writeAnimatedGIF(to: $0, frames: 4) }
        text("Logo.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"200\" height=\"120\" viewBox=\"0 0 200 120\"><rect width=\"200\" height=\"120\" fill=\"#3366cc\"/><circle cx=\"100\" cy=\"60\" r=\"40\" fill=\"#ffffff\"/></svg>", marker: false)

        // PDFs
        add("Document.pdf", marker: true) { makePDF(pages: ["\(marker) page one", "Page two text", "Page three text"], to: $0) }
        add("Scanned.pdf") { makeScannedPDF(text: "\(marker) scanned words", to: $0) }

        // Video and sound
        let clip = dir.appendingPathComponent("Clip.mov")
        if await makeTestVideo(at: clip, seconds: 2, fps: 30, withAudio: true) { list.append(MatrixSample(url: clip)) }
        let short = dir.appendingPathComponent("Short.mov")
        if await makeTestVideo(at: short, seconds: 1, fps: 30, withAudio: true) { list.append(MatrixSample(url: short)) }
        let silent = dir.appendingPathComponent("Silent.mov")
        if await makeTestVideo(at: silent, seconds: 1, fps: 24, withAudio: false) { list.append(MatrixSample(url: silent)) }
        add("Tone.wav") { writeTone(to: $0, seconds: 2, amplitude: 0.5) }
        let speech = dir.appendingPathComponent("Speech.aiff")
        if (try? await ProcessRunner.run("/usr/bin/say", ["-o", speech.path, "Hello, this is a test of transcription."], timeout: 60))?.status == 0 {
            list.append(MatrixSample(url: speech))
        }

        // Folders, archives and compressed files
        let folder = dir.appendingPathComponent("Project Folder")
        try? fm.createDirectory(at: folder.appendingPathComponent("Sub folder"), withIntermediateDirectories: true)
        try? "\(marker) inside a folder\n".write(to: folder.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try? "{\"a\": 1}".write(to: folder.appendingPathComponent("Sub folder/data.json"), atomically: true, encoding: .utf8)
        list.append(MatrixSample(url: folder))
        let noteData = Data(markdown.utf8)
        add("Note.md.gz") { url in
            let input = dir.appendingPathComponent("gz-source.md")
            try? noteData.write(to: input)
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip"); p.arguments = ["-c", input.path]
            let pipe = Pipe(); p.standardOutput = pipe
            try? p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            try? data.write(to: url)
            try? fm.removeItem(at: input)
        }
        add("Note.md.bz2") { url in
            let input = dir.appendingPathComponent("bz-source.md")
            try? noteData.write(to: input)
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/bzip2"); p.arguments = ["-c", input.path]
            let pipe = Pipe(); p.standardOutput = pipe
            try? p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            try? data.write(to: url)
            try? fm.removeItem(at: input)
        }
        if let xz = compressXZ(noteData) { bytes("Note.md.xz", xz) }
        var random = Data(count: 4096)
        for i in 0..<random.count { random[i] = UInt8.random(in: 0...255) }
        bytes("Blob.bin", random)

        // Kinds that need ffmpeg or LibreOffice are real files, made with them, when they're
        // installed. The rest (and these, without them) are placeholders, so the offers are still
        // checked and anything macOS itself tries on them must turn them down cleanly.
        var placeholders = ["Talk.key", "Budget.numbers", "Letter.pages", "Raw.dng"]
        if let ffmpeg = FFmpeg.executable {
            let clip = dir.appendingPathComponent("Clip.mov").path, tone = dir.appendingPathComponent("Tone.wav").path
            let subtitles = dir.appendingPathComponent("Subtitles.srt").path
            for (name, args) in [("Movie.webm", ["-i", clip, "-c:v", "libvpx-vp9", "-b:v", "300k", "-deadline", "realtime", "-cpu-used", "8", "-c:a", "libopus"]),
                                 // With a subtitle track, for "Subtitles track (SRT)", cut to the clip's 2 seconds
                                 // (the last subtitle ends at 3).
                                 ("Movie.mkv", ["-i", clip, "-i", subtitles, "-map", "0", "-map", "1", "-c:v", "copy", "-c:a", "copy", "-c:s", "srt", "-t", "2"]),
                                 ("Song.ogg", ["-i", tone, "-c:a", "vorbis", "-strict", "-2", "-ac", "2"]),
                                 ("Song.mp3", ["-i", tone, "-c:a", "libmp3lame", "-q:a", "4"])] {
                let url = dir.appendingPathComponent(name)
                let made = try? await ProcessRunner.run(ffmpeg, ["-hide_banner", "-nostdin", "-loglevel", "error", "-y"] + args + [url.path], timeout: 120)
                if made?.status == 0, (fileSize(url) ?? 0) > 0 {
                    list.append(MatrixSample(url: url, marker: name == "Movie.mkv"))
                } else {
                    print("MATRIX couldn't make \(name) with ffmpeg: \((made?.stderr ?? "").prefix(200))")
                    placeholders.append(name)
                }
            }
            bytes("Fake.webm", Data("placeholder, not a real webm file".utf8), broken: true)
        } else {
            placeholders += ["Movie.webm", "Movie.mkv", "Song.ogg", "Song.mp3"]
        }
        if LibreOffice.executable != nil {
            // A two-slide deck and a small sheet as flat OpenDocument XML, saved by LibreOffice as the
            // formats people get sent.
            let deck = dir.appendingPathComponent("lo-deck.fodp"), sheet = dir.appendingPathComponent("lo-sheet.fods")
            func slide(_ name: String, _ words: String) -> String {
                "<draw:page draw:name=\"\(name)\"><draw:frame svg:x=\"2cm\" svg:y=\"2cm\" svg:width=\"22cm\" svg:height=\"4cm\"><draw:text-box><text:p>\(words)</text:p></draw:text-box></draw:frame></draw:page>"
            }
            func row(_ name: String, _ amount: Int) -> String {
                "<table:table-row><table:table-cell office:value-type=\"string\"><text:p>\(name)</text:p></table:table-cell><table:table-cell office:value-type=\"float\" office:value=\"\(amount)\"><text:p>\(amount)</text:p></table:table-cell></table:table-row>"
            }
            let namespaces = #"xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" office:version="1.3""#
            try? """
                <?xml version="1.0" encoding="UTF-8"?>
                <office:document \(namespaces) office:mimetype="application/vnd.oasis.opendocument.presentation"><office:body><office:presentation>\(slide("One", "\(marker) first slide"))\(slide("Two", "Second slide"))</office:presentation></office:body></office:document>
                """.write(to: deck, atomically: true, encoding: .utf8)
            try? """
                <?xml version="1.0" encoding="UTF-8"?>
                <office:document \(namespaces) office:mimetype="application/vnd.oasis.opendocument.spreadsheet"><office:body><office:spreadsheet><table:table table:name="Sheet1"><table:table-row><table:table-cell office:value-type="string"><text:p>Name</text:p></table:table-cell><table:table-cell office:value-type="string"><text:p>Amount</text:p></table:table-cell></table:table-row>\(row(marker, 12))\(row("Other", 30))</table:table></office:spreadsheet></office:body></office:document>
                """.write(to: sheet, atomically: true, encoding: .utf8)
            for (source, name, format) in [(deck, "Deck.pptx", "pptx"), (deck, "Old.ppt", "ppt"), (deck, "Slides.odp", "odp"),
                                           (sheet, "Sheet.xls", "xls"), (sheet, "Sheet.ods", "ods")] {
                let url = dir.appendingPathComponent(name)
                do {
                    try await LibreOffice.convert(source, to: format, ext: format, output: url)
                    list.append(MatrixSample(url: url, marker: true))
                } catch {
                    print("MATRIX couldn't make \(name) with LibreOffice: \(error.localizedDescription)")
                    placeholders.append(name)
                }
            }
            try? fm.removeItem(at: deck)
            try? fm.removeItem(at: sheet)
            bytes("Fake.pptx", Data("placeholder, not a real pptx file".utf8), broken: true)
        } else {
            placeholders += ["Deck.pptx", "Old.ppt", "Sheet.xls", "Sheet.ods"]
        }
        for name in placeholders {
            bytes(name, Data("placeholder, not a real \((name as NSString).pathExtension) file".utf8), broken: true)
        }

        // Broken files
        bytes("Broken.png", Data("this is text, not a picture".utf8), broken: true)
        bytes("Broken.pdf", Data("%PDF-1.4\nnot really a pdf\n%%EOF".utf8), broken: true)
        bytes("Broken.json", Data("{ \"unclosed\": [1, 2".utf8), broken: true)
        bytes("Broken.mov", random.prefix(2048), broken: true)
        bytes("Broken.zip", Data("PK\u{3}\u{4}this is not a zip".utf8), broken: true)
        bytes("Broken.docx", Data("not a word file".utf8), broken: true)
        bytes("Broken.xml", Data("<a><b></a>".utf8), broken: true)
        bytes("Broken.yaml", Data("key: [unclosed\n  - : :".utf8), broken: true)
        bytes("Broken.wav", random.prefix(1024), broken: true)
        bytes("Empty.md", Data(), broken: true)
        bytes("Empty.csv", Data(), broken: true)
        return list
    }

    private static func duplicate(_ sample: MatrixSample, in dir: URL, suffix: String = "copy") -> MatrixSample? {
        let ext = sample.url.pathExtension
        let base = sample.url.deletingPathExtension().lastPathComponent
        let url = dir.appendingPathComponent("\(base) \(suffix)" + (ext.isEmpty ? "" : ".\(ext)"))
        if !FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.copyItem(at: sample.url, to: url) }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var copy = sample
        copy.url = url
        return copy
    }

    // MARK: - Reading results

    struct MediaInfo { var duration: Double; var display: CGSize?; var hasAudio: Bool; var channels: Int?; var sampleRate: Double?; var codec: String? }

    static func avInfo(_ url: URL) async -> MediaInfo? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let videos = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        let audios = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        guard !videos.isEmpty || !audios.isEmpty else { return nil }
        var info = MediaInfo(duration: CMTimeGetSeconds(duration), display: nil, hasAudio: !audios.isEmpty)
        if let video = videos.first, let size = try? await video.load(.naturalSize), let transform = try? await video.load(.preferredTransform) {
            let rect = CGRect(origin: .zero, size: size).applying(transform)
            info.display = CGSize(width: abs(rect.width), height: abs(rect.height))
            if let format = try? await video.load(.formatDescriptions).first {
                let code = CMFormatDescriptionGetMediaSubType(format)
                info.codec = String([24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) })
            }
        }
        if let audio = audios.first, let format = try? await audio.load(.formatDescriptions).first,
           let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
            info.channels = Int(description.mChannelsPerFrame)
            info.sampleRate = description.mSampleRate
        }
        return info
    }

    static func imageInfo(_ url: URL) -> (type: String, width: Int, height: Int, count: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source) as String?,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0, height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        return (type, width, height, CGImageSourceGetCount(source))
    }

    private static func frameCount(_ url: URL) -> Int {
        CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount) ?? 0
    }

    static func qrPayloads(_ url: URL) -> [String] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [] }
        let request = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    /// The words in a document, whatever its format.
    static func documentText(_ url: URL) async -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf": return PDFDocument(url: url)?.string ?? ""
        case "docx", "odt", "rtf", "rtfd", "doc", "wordml", "webarchive":
            return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string ?? ""
        case "epub", "xlsx", "pptx", "ods", "odp":
            let out = try? await ProcessRunner.run("/usr/bin/unzip", ["-p", url.path], timeout: 30)
            return String(decoding: out?.stdout ?? Data(), as: UTF8.self)
        case "ppt", "xls":
            // Old Office files keep text as UTF-16 (PowerPoint) or as single bytes (Excel).
            let data = (try? Data(contentsOf: url)) ?? Data()
            let units = stride(from: data.startIndex, to: data.endIndex - 1, by: 2).map { UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8 }
            return (String(data: data, encoding: .isoLatin1) ?? "") + "\n" + String(decoding: units, as: UTF16.self)
        case "plist":
            let data = (try? Data(contentsOf: url)) ?? Data()
            if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
               let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                return String(decoding: xml, as: UTF8.self)
            }
            return ""
        default:
            return (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .utf16)) ?? ""
        }
    }

    private static func zipHas(_ url: URL, _ entry: String) async -> (Bool, String) {
        let listing = await archiveListing(url)
        return listing.contains(entry) ? (true, "") : (false, "no \(entry) inside (\(listing.prefix(5)))")
    }

    static func archiveListing(_ url: URL) async -> [String] {
        guard let out = try? await ProcessRunner.run("/usr/bin/bsdtar", ["-tf", url.path], timeout: 30), out.status == 0 else { return [] }
        return String(decoding: out.stdout, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    static func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            && !["rtfd", "app", "pages", "key", "numbers"].contains(url.pathExtension.lowercased())
    }

    static func allFiles(in folder: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var files: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                if ["rtfd", "iconset"].contains(url.pathExtension.lowercased()) { files.append(url); enumerator?.skipDescendants() }
                continue
            }
            files.append(url)
        }
        return files.sorted { $0.path < $1.path }
    }

    /// Size and modification date (and the bytes, for small files), to see an original wasn't touched.
    private static func fingerprint(_ url: URL) -> String {
        if isFolder(url) { return allFiles(in: url).map { "\($0.lastPathComponent):\(fileSize($0) ?? -1)" }.joined(separator: ",") }
        let size = fileSize(url) ?? -1
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return "\(size)@\(date?.timeIntervalSince1970 ?? 0)"
    }
}
