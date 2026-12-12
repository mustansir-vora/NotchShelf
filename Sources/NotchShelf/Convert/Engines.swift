import AppKit

// Engines outside macOS's own frameworks: Pages, Keynote and Numbers (driven by AppleScript),
// LibreOffice and ffmpeg (used when installed).

enum IWork {
    static let bundleIDs: [ConvertEngine: [String]] = [
        .pages: ["com.apple.Pages", "com.apple.iWork.Pages"],
        .keynote: ["com.apple.Keynote", "com.apple.iWork.Keynote"],
        .numbers: ["com.apple.Numbers", "com.apple.iWork.Numbers"],
    ]

    static func app(for engine: ConvertEngine) -> (bundleID: String, url: URL)? {
        for id in bundleIDs[engine] ?? [] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return (id, url) }
        }
        return nil
    }

    /// Opens a file in Pages, Keynote or Numbers, exports it and closes it, quitting the app
    /// afterwards if it wasn't already running. `format` is the app's own export format name,
    /// such as "PDF" or "Microsoft Word".
    static func export(_ input: URL, with engine: ConvertEngine, format: String, to output: URL,
                       properties: String = "") async throws {
        guard let app = app(for: engine) else { throw ConvertError.needsEngine(engine) }
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty
        let withClause = properties.isEmpty ? "" : " with properties {\(properties)}"
        let script = """
        set inFile to POSIX file \(quote(input.path))
        set outFile to POSIX file \(quote(output.path))
        tell application id \(quote(app.bundleID))
            set theDoc to open inFile
            delay 0.3
            export theDoc to outFile as \(format)\(withClause)
            close theDoc saving no
        end tell
        """
        defer {
            if !wasRunning {
                let quit = "tell application id \(quote(app.bundleID)) to quit saving no"
                Task.detached { _ = try? await ProcessRunner.run("/usr/bin/osascript", ["-e", quit], timeout: 20) }
            }
        }
        let result = try await ProcessRunner.run("/usr/bin/osascript", ["-e", script], timeout: 600)
        try Task.checkCancellation()
        if result.status != 0 {
            if result.stderr.contains("-1743") || result.stderr.contains("Not authorized") {
                throw ConvertError.failed("NotchShelf isn't allowed to use \(engine.name). Allow it in System Settings › Privacy & Security › Automation.")
            }
            let reason = result.stderr.components(separatedBy: ": ").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ConvertError.failed("\(engine.name) couldn't convert it\(reason.isEmpty ? "" : ": \(reason)")")
        }
        guard FileManager.default.fileExists(atPath: output.path) else {
            throw ConvertError.failed("\(engine.name) didn't save the file")
        }
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Whether NotchShelf may already control the app, without asking.
    static func automationAllowed(_ engine: ConvertEngine) -> Bool? {
        guard let app = app(for: engine) else { return nil }
        var target = AEAddressDesc()
        let id = app.bundleID
        let status: OSStatus = id.withCString { pointer in
            AECreateDesc(typeApplicationBundleID, pointer, strlen(pointer), &target) == noErr
                ? AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false) : -1
        }
        AEDisposeDesc(&target)
        switch status {
        case noErr: return true
        case OSStatus(errAEEventNotPermitted): return false
        default: return nil
        }
    }
}

enum LibreOffice {
    static var executable: String? {
        let candidates = ["/Applications/LibreOffice.app/Contents/MacOS/soffice",
                          NSHomeDirectory() + "/Applications/LibreOffice.app/Contents/MacOS/soffice"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? ProcessRunner.find("soffice")
    }

    /// Converts with LibreOffice; `filter` is its target such as "pdf", "docx" or "xlsx".
    static func convert(_ input: URL, to filter: String, ext: String, output: URL) async throws {
        guard let soffice = executable else { throw ConvertError.needsEngine(.libreOffice) }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("lo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        // Its own profile folder, so it runs even while the user has LibreOffice open.
        let profile = "-env:UserInstallation=file://" + work.appendingPathComponent("profile").path
        try await ProcessRunner.check(soffice, [profile, "--headless", "--convert-to", filter, "--outdir", work.path, input.path],
                                      failure: "LibreOffice couldn't convert it")
        let made = (try? FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil))?
            .first { $0.pathExtension.lowercased() == ext.lowercased() }
        guard let made else { throw ConvertError.failed("LibreOffice didn't save the file") }
        try FileManager.default.moveItem(at: made, to: output)
    }
}

enum FFmpeg {
    static var executable: String? { ProcessRunner.find("ffmpeg") }
    static var probe: String? { ProcessRunner.find("ffprobe") }

    /// Whether this ffmpeg was built with an encoder (Homebrew's has no libvorbis, for one).
    static func hasEncoder(_ name: String) async -> Bool {
        guard let ffmpeg = executable,
              let out = try? await ProcessRunner.run(ffmpeg, ["-hide_banner", "-encoders"], timeout: 30) else { return false }
        return String(decoding: out.stdout, as: UTF8.self).split(separator: "\n")
            .contains { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst().first == Substring(name) }
    }

    /// Turns down a video with no sound before ffmpeg does, with its own "Invalid argument".
    static func requireSound(_ url: URL) async throws {
        guard probe != nil, [.video, .foreignVideo].contains(FileKind.of(url)) else { return }
        let types = await streamTypes(url)
        if !types.isEmpty, !types.contains("audio") { throw ConvertError.failed("This video has no sound") }
    }

    /// The kinds of stream a file has, such as ["video", "audio", "subtitle"].
    static func streamTypes(_ url: URL) async -> [String] {
        guard let probe else { return [] }
        let out = try? await ProcessRunner.run(probe, ["-v", "error", "-show_entries", "stream=codec_type", "-of", "csv=p=0", url.path], timeout: 30)
        return String(decoding: out?.stdout ?? Data(), as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func duration(_ url: URL) async -> Double? {
        guard let probe else { return nil }
        let out = try? await ProcessRunner.run(probe, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", url.path], timeout: 30)
        return out.flatMap { Double(String(decoding: $0.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Runs ffmpeg with progress from its -progress output.
    static func run(_ input: URL, arguments: [String], output: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let ffmpeg = executable else { throw ConvertError.needsEngine(.ffmpeg) }
        let total = await duration(input) ?? 0
        let args = ["-hide_banner", "-nostdin", "-y", "-i", input.path] + arguments + ["-progress", "pipe:1", "-nostats", output.path]
        let result = try await ProcessRunner.run(ffmpeg, args) { line in
            guard total > 0, line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
            progress(min(0.99, us / 1_000_000 / total))
        }
        try Task.checkCancellation()
        guard result.status == 0 else {
            try? FileManager.default.removeItem(at: output)
            let last = result.stderr.split(separator: "\n").last.map(String.init) ?? ""
            throw ConvertError.failed("ffmpeg couldn't convert it\(last.isEmpty ? "" : ": \(last)")")
        }
    }
}
