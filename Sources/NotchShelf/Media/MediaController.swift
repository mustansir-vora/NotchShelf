import AppKit
import SwiftUI

struct NowPlaying: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var duration: Double = 0
    var elapsed: Double = 0
    var timestamp = Date()
    var rate: Double = 0
    var isPlaying = false
    var bundleID = ""

    /// Playback position, extrapolated from the last report while playing.
    func position(at date: Date = Date()) -> Double {
        var value = elapsed
        if isPlaying {
            value += date.timeIntervalSince(timestamp) * (rate == 0 ? 1 : rate)
        }
        return duration > 0 ? min(max(0, value), duration) : max(0, value)
    }
}

/// Reads "Now Playing" information and sends transport commands through the media adapter
/// (see MediaAdapter/adapter.m), which runs inside the system perl so macOS allows it to
/// talk to MediaRemote.
@MainActor
final class MediaController: ObservableObject {
    @Published private(set) var info: NowPlaying?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var accent: Color = .white
    @Published private(set) var available = true

    var isPlaying: Bool { info?.isPlaying ?? false }

    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var failures = 0
    private var stopping = false
    /// Set by debugShow so late messages from the stopped adapter can't replace the test track.
    private var frozen = false

    // MARK: Lifecycle

    func start() {
        guard process == nil, !frozen else { return }
        stopping = false
        guard let script = resource("adapter", "pl"), let dylib = resource("NotchShelfMediaAdapter", "dylib") else {
            NSLog("NotchShelf: media adapter resources not found")
            available = false
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [script.path, dylib.path]
        let stdout = Pipe()
        let stdin = Pipe()
        process.standardOutput = stdout
        process.standardInput = stdin
        process.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async { self?.receive(data) }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.adapterExited() }
        }
        do {
            try process.run()
            self.process = process
            self.input = stdin.fileHandleForWriting
        } catch {
            NSLog("NotchShelf: failed to start media adapter: \(error)")
            available = false
        }
    }

    func stop() {
        stopping = true
        try? input?.close()
        process?.terminate()
        process = nil
        input = nil
        info = nil
        artwork = nil
    }

    private func adapterExited() {
        process = nil
        input = nil
        guard !stopping else { return }
        failures += 1
        if failures > 4 {
            available = false
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(failures)) { [weak self] in
            self?.start()
        }
    }

    private func resource(_ name: String, _ ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) { return url }
        // Development fallback (swift run): look next to the executable and in the repo.
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let candidates = [
            exe.appendingPathComponent("\(name).\(ext)"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("MediaAdapter/\(name).\(ext)"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build-adapter/\(name).\(ext)"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Parsing

    private func receive(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                handle(object)
            }
        }
    }

    private func handle(_ message: [String: Any]) {
        guard !frozen else { return }
        switch message["type"] as? String {
        case "ready":
            failures = 0
            available = true
        case "error":
            NSLog("NotchShelf: media adapter error: \(message["message"] ?? "")")
            available = false
        case "state":
            if let base64 = message["artwork"] as? String {
                if let data = Data(base64Encoded: base64), let image = NSImage(data: data) {
                    artwork = image
                    accent = image.averageColor.map(Color.init(nsColor:)) ?? .white
                } else {
                    artwork = nil
                    accent = .white
                }
            }
            if message["empty"] as? Bool == true {
                info = nil
                artwork = nil
                return
            }
            var next = NowPlaying()
            next.title = message["title"] as? String ?? ""
            next.artist = message["artist"] as? String ?? ""
            next.album = message["album"] as? String ?? ""
            next.duration = message["duration"] as? Double ?? 0
            next.elapsed = message["elapsed"] as? Double ?? 0
            next.rate = message["rate"] as? Double ?? 0
            if let stamp = message["timestamp"] as? Double {
                next.timestamp = Date(timeIntervalSince1970: stamp)
            }
            next.isPlaying = (message["playing"] as? Bool) ?? ((message["playing"] as? Int) == 1)
            next.bundleID = message["bundle"] as? String ?? ""
            if next.title.isEmpty && next.artist.isEmpty && next.duration == 0 {
                info = nil
            } else if next != info {
                info = next
            }
        default:
            break
        }
    }

    // MARK: Commands

    private func send(_ command: String) {
        guard let input, let data = (command + "\n").data(using: .utf8) else { return }
        try? input.write(contentsOf: data)
    }

    func togglePlayPause() {
        if var current = info {
            // Optimistic update so the UI responds instantly.
            current.elapsed = current.position()
            current.timestamp = Date()
            current.isPlaying.toggle()
            info = current
        }
        send("toggle")
    }

    /// Snapshot runs and self-tests only: show this track without the media adapter.
    func debugShow(_ value: NowPlaying?) {
        stop()
        frozen = true
        info = value
    }

    /// Ends debugShow and reconnects to the real Now Playing source.
    func debugResume() {
        frozen = false
        info = nil
        start()
    }

    func next() { send("next") }
    func previous() { send("prev") }

    func seek(to seconds: Double) {
        if var current = info {
            current.elapsed = seconds
            current.timestamp = Date()
            info = current
        }
        send("seek \(seconds)")
    }

    var appIcon: NSImage? {
        guard let bundle = info?.bundleID, !bundle.isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    // MARK: Opening the player

    /// Music players installed on this Mac, YouTube Music first.
    @Published private(set) var players: [MusicApp] = []

    /// The player the Open button launches (picked in Settings, or Automatic).
    var player: MusicApp? {
        MusicApps.preferred(choice: AppSettings.shared.musicPlayerApp, among: players)
    }

    /// Looks for installed players again (on launch, and when Settings or the Open button needs them).
    func refreshPlayers() {
        let found = MusicApps.installed()
        if found != players { players = found }
    }

    /// Opens the app that's playing; with nothing playing, or a player macOS doesn't name as
    /// an app (a browser tab's audio, say), opens the chosen music player instead.
    func openPlayerApp() {
        if let bundle = info?.bundleID, !bundle.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        refreshPlayers()
        guard let app = player else { return }
        NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration())
    }
}
