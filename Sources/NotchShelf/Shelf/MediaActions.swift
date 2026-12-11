import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Video sizes "Compress Video" offers.
enum VideoPreset: String, CaseIterable, Identifiable {
    case hd1080, hevc1080, hd720, small480

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hd1080: return "1080p"
        case .hevc1080: return "1080p HEVC (smaller)"
        case .hd720: return "720p"
        case .small480: return "480p (for messages)"
        }
    }

    var exportPreset: String {
        switch self {
        case .hd1080: return AVAssetExportPreset1920x1080
        case .hevc1080: return AVAssetExportPresetHEVC1920x1080
        case .hd720: return AVAssetExportPreset1280x720
        case .small480: return AVAssetExportPreset640x480
        }
    }

    var suffix: String {
        switch self {
        case .hd1080: return " (1080p)"
        case .hevc1080: return " (HEVC)"
        case .hd720: return " (720p)"
        case .small480: return " (480p)"
        }
    }
}

/// Video and audio jobs for shelf items. Long jobs show a progress ring beside the notch.
@MainActor
enum MediaActions {
    /// Re-encodes a video at a smaller size as MP4.
    static func compressVideo(_ url: URL, preset: VideoPreset = .hd1080) async -> URL? {
        let name = url.deletingPathExtension().lastPathComponent + preset.suffix + ".mp4"
        let destination = Paths.uniqueURL(in: Paths.outputDirectory(near: url), name: name)
        return await export(url, preset: preset.exportPreset, type: .mp4, to: destination, symbol: "film")
    }

    static func hasAudio(_ url: URL) async -> Bool {
        let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        return !(tracks ?? []).isEmpty
    }

    /// Saves a video's soundtrack as an M4A file.
    static func extractAudio(_ url: URL) async -> URL? {
        guard await hasAudio(url) else { return nil }
        let name = url.deletingPathExtension().lastPathComponent + ".m4a"
        let destination = Paths.uniqueURL(in: Paths.outputDirectory(near: url), name: name)
        return await export(url, preset: AVAssetExportPresetAppleM4A, type: .m4a, to: destination, symbol: "waveform")
    }

    private static func export(_ url: URL, preset: String, type: AVFileType, to destination: URL, symbol: String) async -> URL? {
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: url), presetName: preset) else { return nil }
        session.outputURL = destination
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        let box = UncheckedBox(session)
        let tools = ToolCenter.shared
        tools.setJobProgress(0, symbol: symbol)
        // The export reports progress only when asked, so ask a few times a second.
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                tools.setJobProgress(Double(box.value.progress), symbol: symbol)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            box.value.exportAsynchronously { continuation.resume() }
        }
        watcher.cancel()
        tools.setJobProgress(nil)
        if session.status == .completed { return destination }
        try? FileManager.default.removeItem(at: destination)
        return nil
    }

    /// Turns a video (its first `maxSeconds`) into a looping GIF at most `maxWidth` wide.
    static func makeGIF(from url: URL, fps: Double = 12.5, maxWidth: CGFloat = 480, maxSeconds: Double = 15) async -> URL? {
        let name = url.deletingPathExtension().lastPathComponent + ".gif"
        let destination = Paths.uniqueURL(in: Paths.outputDirectory(near: url), name: name)
        let tools = ToolCenter.shared
        tools.setJobProgress(0, symbol: "photo.stack")
        defer { tools.setJobProgress(nil) }
        let ok = await Task.detached(priority: .userInitiated) {
            await writeGIF(from: url, to: destination, fps: fps, maxWidth: maxWidth, maxSeconds: maxSeconds) { progress in
                Task { @MainActor in tools.setJobProgress(progress, symbol: "photo.stack") }
            }
        }.value
        if ok { return destination }
        try? FileManager.default.removeItem(at: destination)
        return nil
    }

    nonisolated static func writeGIF(from url: URL, to destination: URL, fps: Double, maxWidth: CGFloat,
                                     maxSeconds: Double, progress: @escaping @Sendable (Double) -> Void) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return false }
        let seconds = min(CMTimeGetSeconds(duration), maxSeconds)
        guard seconds.isFinite, seconds > 0 else { return false }
        let count = max(1, Int((seconds * fps).rounded(.down)))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth * 4)
        let tolerance = CMTime(seconds: 0.5 / fps, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        guard let gif = CGImageDestinationCreateWithURL(destination as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { return false }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let delay = 1 / fps
        let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                                     kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary
        var last: CGImage?
        var reported = -1
        for index in 0..<count {
            let time = CMTime(seconds: Double(index) / fps, preferredTimescale: 600)
            // A frame that can't be read repeats the one before, so the timing stays right.
            if let image = try? await generator.image(at: time).image { last = image }
            guard let image = last else { return false }
            CGImageDestinationAddImage(gif, image, frame)
            let percent = (index + 1) * 100 / count
            if percent != reported {
                reported = percent
                progress(Double(percent) / 100)
            }
        }
        return CGImageDestinationFinalize(gif)
    }

    // MARK: Saving

    /// Where "Save to…" puts files: the folder chosen in Settings, or Downloads.
    static var saveFolder: URL {
        let path = AppSettings.shared.saveFolderPath
        if !path.isEmpty {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue {
                return URL(fileURLWithPath: path)
            }
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    static var saveFolderName: String { FileManager.default.displayName(atPath: saveFolder.path) }

    /// Copies files into `folder`, numbering names that are taken. Returns the copies.
    static func save(_ urls: [URL], to folder: URL) -> [URL] {
        var saved: [URL] = []
        for url in urls {
            let destination = Paths.uniqueURL(in: folder, name: url.lastPathComponent)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
                saved.append(destination)
            } catch {
                FileActions.showError(error)
                break
            }
        }
        return saved
    }
}
