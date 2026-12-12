import AVFoundation
import AppKit
import QuartzCore
import Speech
import UniformTypeIdentifiers

// Video and audio through AVFoundation and Core Audio (hardware encoders, nothing to install),
// and through ffmpeg for formats outside Apple's when it's installed.

// MARK: - Shared video helpers

enum Media {
    /// Cuts, speed, sound, rotation, flipping, cropping and size for a video job.
    struct Edit {
        var trimStart: Double? = nil
        var trimEnd: Double? = nil
        var speed = 1.0
        var sound = true
        /// Degrees clockwise: 0, 90, 180 or 270.
        var rotate = 0
        var flip = false
        /// Width over height to crop to, from the centre.
        var cropAspect: CGFloat? = nil
        var maxHeight: Int? = nil

        init() {}
        init(_ options: ConvertOptions) {
            trimStart = options.trimStart
            trimEnd = options.trimEnd
            speed = options.speed
            maxHeight = options.videoHeight
        }
    }

    static func videoTrack(_ asset: AVAsset) async throws -> AVAssetTrack {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ConvertError.failed("There's no video in this file, or macOS can't read its format")
        }
        return track
    }

    /// A composition of one or more clips with the edits applied, and the video composition
    /// that turns, crops and sizes each clip.
    static func build(_ urls: [URL], edit: Edit) async throws -> (AVMutableComposition, AVMutableVideoComposition) {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ConvertError.failed("The video couldn't be prepared")
        }
        let audio = edit.sound ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) : nil
        var cursor = CMTime.zero
        var segments: [(start: CMTime, fix: CGAffineTransform, size: CGSize)] = []
        var frameRate: Float = 0
        for url in urls {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: url)
            let source = try await videoTrack(asset)
            let duration = try await asset.load(.duration)
            var start = CMTime.zero, end = duration
            if let s = edit.trimStart, s > 0 { start = CMTime(seconds: min(s, duration.seconds), preferredTimescale: 600) }
            if let e = edit.trimEnd, e > 0 { end = CMTime(seconds: min(e, duration.seconds), preferredTimescale: 600) }
            guard end > start else { throw ConvertError.failed("The trim leaves nothing: the end must come after the start") }
            let range = CMTimeRange(start: start, end: end)
            try video.insertTimeRange(range, of: source, at: cursor)
            if let audio, let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first {
                try? audio.insertTimeRange(range, of: sourceAudio, at: cursor)
            }
            var length = range.duration
            if edit.speed != 1, edit.speed > 0 {
                let scaled = CMTimeMultiplyByFloat64(range.duration, multiplier: 1 / edit.speed)
                composition.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: scaled)
                length = scaled
            }
            let (natural, transform, rate) = try await source.load(.naturalSize, .preferredTransform, .nominalFrameRate)
            let shown = CGRect(origin: .zero, size: natural).applying(transform)
            let fix = transform.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
            segments.append((cursor, fix, CGSize(width: abs(shown.width), height: abs(shown.height))))
            frameRate = max(frameRate, rate)
            cursor = cursor + length
        }
        if let audio, audio.segments.isEmpty { composition.removeTrack(audio) }
        guard let first = segments.first else { throw ConvertError.failed("No video to convert") }

        func cropRect(_ size: CGSize) -> CGRect {
            guard let aspect = edit.cropAspect else { return CGRect(origin: .zero, size: size) }
            if size.width / size.height > aspect {
                let w = size.height * aspect
                return CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height)
            }
            let h = size.width / aspect
            return CGRect(x: 0, y: (size.height - h) / 2, width: size.width, height: h)
        }
        // The canvas is the first clip's size after cropping; later clips are fitted into it.
        let canvas = cropRect(first.size).size
        let turned = edit.rotate % 180 == 0 ? canvas : CGSize(width: canvas.height, height: canvas.width)
        var finalScale: CGFloat = 1
        if let maxHeight = edit.maxHeight, CGFloat(maxHeight) < min(turned.width, turned.height) {
            // "1080p" means the shorter side, so portrait videos come out 1080 wide.
            finalScale = CGFloat(maxHeight) / min(turned.width, turned.height)
        }
        func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2).rounded() * 2) }
        let renderSize = CGSize(width: even(turned.width * finalScale), height: even(turned.height * finalScale))

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        for segment in segments {
            var t = segment.fix
            let crop = cropRect(segment.size)
            t = t.concatenating(CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            let fit = min(canvas.width / crop.width, canvas.height / crop.height)
            t = t.concatenating(CGAffineTransform(scaleX: fit, y: fit))
            t = t.concatenating(CGAffineTransform(translationX: (canvas.width - crop.width * fit) / 2, y: (canvas.height - crop.height * fit) / 2))
            switch edit.rotate {
            case 90: t = t.concatenating(CGAffineTransform(rotationAngle: .pi / 2)).concatenating(CGAffineTransform(translationX: canvas.height, y: 0))
            case 180: t = t.concatenating(CGAffineTransform(rotationAngle: .pi)).concatenating(CGAffineTransform(translationX: canvas.width, y: canvas.height))
            case 270: t = t.concatenating(CGAffineTransform(rotationAngle: -.pi / 2)).concatenating(CGAffineTransform(translationX: 0, y: canvas.width))
            default: break
            }
            if edit.flip { t = t.concatenating(CGAffineTransform(scaleX: -1, y: 1)).concatenating(CGAffineTransform(translationX: turned.width, y: 0)) }
            t = t.concatenating(CGAffineTransform(scaleX: renderSize.width / turned.width, y: renderSize.height / turned.height))
            layer.setTransform(t, at: segment.start)
        }
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: cursor)
        instruction.layerInstructions = [layer]
        let videoComposition = AVMutableVideoComposition()
        videoComposition.instructions = [instruction]
        videoComposition.renderSize = renderSize
        let fps = frameRate > 1 ? min(frameRate, 120) : 30
        videoComposition.frameDuration = CMTime(value: 1000, timescale: CMTimeScale(fps * 1000))
        return (composition, videoComposition)
    }

    /// Runs an export session with progress, and cancels it with the task.
    /// Whether AVFoundation can read the file at all.
    static func canOpen(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isReadable)) == true, let tracks = try? await asset.load(.tracks) else { return false }
        return !tracks.isEmpty
    }

    static func export(_ asset: AVAsset, preset: String, type: AVFileType, to url: URL, videoComposition: AVVideoComposition? = nil,
                       audioMix: AVAudioMix? = nil, timeRange: CMTimeRange? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ConvertError.failed("This file can't be converted that way")
        }
        session.outputURL = url
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        session.audioTimePitchAlgorithm = .spectral
        if let videoComposition { session.videoComposition = videoComposition }
        if let audioMix { session.audioMix = audioMix }
        if let timeRange { session.timeRange = timeRange }
        let box = UncheckedBox(session)
        let watcher = Task.detached {
            while !Task.isCancelled {
                progress(Double(box.value.progress))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { watcher.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                box.value.exportAsynchronously { continuation.resume() }
            }
        } onCancel: {
            box.value.cancelExport()
        }
        if Task.isCancelled || session.status == .cancelled {
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw ConvertError.failed(session.error?.localizedDescription ?? "The conversion failed")
        }
    }

    /// Re-encodes at a chosen bitrate (export presets can't aim at a file size).
    static func transcode(_ asset: AVAsset, videoComposition: AVVideoComposition, to url: URL, videoBitrate: Int, audioBitrate: Int,
                          progress: @escaping @Sendable (Double) -> Void) async throws {
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let duration = try await asset.load(.duration).seconds
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOut.videoComposition = videoComposition
        reader.add(videoOut)
        let size = videoComposition.renderSize
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: videoBitrate, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput, Bool)] = [(videoOut, videoIn, true)]
        if !audioTracks.isEmpty {
            let audioOut = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            reader.add(audioOut)
            let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 44_100, AVEncoderBitRateKey: audioBitrate,
            ])
            audioIn.expectsMediaDataInRealTime = false
            writer.add(audioIn)
            pairs.append((audioOut, audioIn, false))
        }
        guard reader.startReading(), writer.startWriting() else {
            throw ConvertError.failed(reader.error?.localizedDescription ?? writer.error?.localizedDescription ?? "The video couldn't be read")
        }
        writer.startSession(atSourceTime: .zero)
        let readerBox = UncheckedBox(reader)
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for (output, input, reports) in pairs {
                    let pair = UncheckedBox((output, input))
                    group.addTask {
                        await pump(pair.value.0, into: pair.value.1, duration: duration, progress: reports ? progress : nil)
                    }
                }
            }
        } onCancel: {
            readerBox.value.cancelReading()
        }
        if Task.isCancelled || reader.status != .completed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            try Task.checkCancellation()
            throw ConvertError.failed(reader.error?.localizedDescription ?? "The video couldn't be read")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw ConvertError.failed(writer.error?.localizedDescription ?? "The video couldn't be saved")
        }
    }

    private static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, duration: Double,
                             progress: (@Sendable (Double) -> Void)?) async {
        let queue = DispatchQueue(label: "convert.pump")
        let box = UncheckedBox((output, input))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let finished = UncheckedBox(NSMutableArray())
            box.value.1.requestMediaDataWhenReady(on: queue) {
                let (output, input) = box.value
                while input.isReadyForMoreMediaData, finished.value.count == 0 {
                    if let sample = output.copyNextSampleBuffer() {
                        input.append(sample)
                        if let progress, duration > 0 {
                            progress(min(0.99, CMSampleBufferGetPresentationTimeStamp(sample).seconds / duration))
                        }
                    } else {
                        input.markAsFinished()
                        finished.value.add(true)
                        continuation.resume()
                    }
                }
            }
        }
    }

    /// Frames sampled from a video for animations.
    static func frames(_ url: URL, fps: Double, maxWidth: CGFloat, maxSeconds: Double, progress: (@Sendable (Double) -> Void)? = nil) async throws -> [(CGImage, Double)] {
        let asset = AVURLAsset(url: url)
        let seconds = min(try await asset.load(.duration).seconds, maxSeconds)
        guard seconds.isFinite, seconds > 0 else { throw ConvertError.unreadable(url.lastPathComponent) }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth * 4)
        let tolerance = CMTime(seconds: 0.5 / fps, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let count = max(1, Int(seconds * fps))
        var frames: [(CGImage, Double)] = []
        for index in 0..<count {
            try Task.checkCancellation()
            if let image = try? await generator.image(at: CMTime(seconds: Double(index) / fps, preferredTimescale: 600)).image {
                frames.append((image, 1 / fps))
            } else if let last = frames.last {
                frames.append((last.0, 1 / fps))
            }
            progress?(Double(index + 1) / Double(count) * 0.8)
        }
        guard !frames.isEmpty else { throw ConvertError.unreadable(url.lastPathComponent) }
        return frames
    }

    /// An MP4 from still frames, each shown for its duration.
    static func movie(from frames: [(CGImage, Double)], to url: URL, maxSide: Int = 1920, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        guard let first = frames.first?.0 else { throw ConvertError.failed("No pictures") }
        let scale = min(1, CGFloat(maxSide) / CGFloat(max(first.width, first.height)))
        let width = max(2, Int(CGFloat(first.width) * scale / 2) * 2), height = max(2, Int(CGFloat(first.height) * scale / 2) * 2)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                           AVVideoWidthKey: width, AVVideoHeightKey: height])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw ConvertError.failed("The video couldn't be started") }
        writer.startSession(atSourceTime: .zero)
        var time = 0.0
        for (index, (image, duration)) in frames.enumerated() {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { break }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                       bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                context.setFillColor(.black)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                let fit = min(CGFloat(width) / CGFloat(image.width), CGFloat(height) / CGFloat(image.height))
                let w = CGFloat(image.width) * fit, h = CGFloat(image.height) * fit
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: (CGFloat(width) - w) / 2, y: (CGFloat(height) - h) / 2, width: w, height: h))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600))
            time += max(0.02, duration)
            progress?(Double(index + 1) / Double(frames.count) * 0.95)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: time, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw ConvertError.failed(writer.error?.localizedDescription ?? "The video couldn't be saved")
        }
    }

    /// A video's soundtrack as a temporary M4A, for audio jobs and transcription.
    static func soundtrack(_ url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else { throw ConvertError.failed("This video has no sound") }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID().uuidString).m4a")
        try await export(asset, preset: AVAssetExportPresetAppleM4A, type: .m4a, to: temp) { _ in }
        return temp
    }

    static func isVideo(_ url: URL) -> Bool { [.video, .foreignVideo].contains(FileKind.of(url)) }
}

// MARK: - Subtitles burned into video

enum BurnedSubtitles {
    static func tool(cues: [Subtitles.Cue], size: CGSize, speed: Double = 1) -> AVVideoCompositionCoreAnimationTool {
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: size)
        let videoLayer = CALayer()
        videoLayer.frame = parent.frame
        parent.addSublayer(videoLayer)
        let fontSize = max(14, size.height * 0.045)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
        shadow.shadowBlurRadius = fontSize * 0.15
        shadow.shadowOffset = NSSize(width: 0, height: -fontSize * 0.05)
        for cue in cues where cue.end > cue.start {
            let text = NSAttributedString(string: cue.text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression), attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: NSColor.white,
                .paragraphStyle: style, .shadow: shadow, .strokeColor: NSColor.black, .strokeWidth: -2.0,
            ])
            let width = size.width * 0.9
            let bounds = text.boundingRect(with: NSSize(width: width, height: size.height), options: [.usesLineFragmentOrigin])
            let layer = CATextLayer()
            layer.string = text
            layer.isWrapped = true
            layer.alignmentMode = .center
            layer.contentsScale = 2
            layer.frame = CGRect(x: (size.width - width) / 2, y: size.height * 0.06, width: width, height: ceil(bounds.height) + 4)
            layer.opacity = 0
            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 1
            show.toValue = 1
            show.beginTime = cue.start <= 0 ? AVCoreAnimationBeginTimeAtZero : cue.start / speed
            show.duration = (cue.end - max(0, cue.start)) / speed
            show.isRemovedOnCompletion = false
            layer.add(show, forKey: "show")
            parent.addSublayer(layer)
        }
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
    }
}

// MARK: - Transcription

enum Transcriber {
    /// Speech in an audio or video file as timed cues, on-device.
    static func cues(_ url: URL, locale: Locale = .current, progress: (@Sendable (Double) -> Void)? = nil) async throws -> [Subtitles.Cue] {
        var source = url
        var temp: URL?
        if Media.isVideo(url) {
            source = try await Media.soundtrack(url)
            temp = source
        }
        defer { if let temp { try? FileManager.default.removeItem(at: temp) } }
        if #available(macOS 26.0, *) {
            do { return try await analyzerCues(source, locale: locale, progress: progress) } catch let error as ConvertError { throw error } catch {
                NSLog("NotchShelf: transcriber unavailable (\(error)); using the older recogniser")
            }
        }
        return try await legacyCues(source, locale: locale)
    }

    @available(macOS 26.0, *)
    private static func analyzerCues(_ url: URL, locale: Locale, progress: (@Sendable (Double) -> Void)?) async throws -> [Subtitles.Cue] {
        var match = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        if match == nil, let language = locale.language.languageCode?.identifier {
            match = await SpeechTranscriber.supportedLocales.first { $0.language.languageCode?.identifier == language }
        }
        guard let supported = match else { throw ConvertError.failed("Transcription doesn't support your language on this Mac") }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let file = try AVAudioFile(forReading: url)
        let total = Double(file.length) / file.fileFormat.sampleRate
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task { () -> [Subtitles.Cue] in
            var cues: [Subtitles.Cue] = []
            for try await result in transcriber.results {
                cues += split(result.text)
                if total > 0 { progress?(min(0.99, result.range.end.seconds / total)) }
            }
            return cues
        }
        try await withTaskCancellationHandler {
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
        let cues = try await collector.value
        try Task.checkCancellation()
        return cues
    }

    /// Breaks a result into subtitle-sized cues using each word's time.
    @available(macOS 26.0, *)
    private static func split(_ text: AttributedString) -> [Subtitles.Cue] {
        var cues: [Subtitles.Cue] = []
        var words = "", start: Double?, end = 0.0
        func flush() {
            let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
            if let start, !trimmed.isEmpty { cues.append(Subtitles.Cue(start: start, end: max(end, start + 0.5), text: trimmed)) }
            words = ""; start = nil
        }
        for run in text.runs {
            let piece = String(text[run.range].characters)
            guard let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] else { words += piece; continue }
            if start == nil { start = range.start.seconds }
            words += piece
            end = range.end.seconds
            let long = words.count > 70 || end - (start ?? end) > 6
            let sentence = piece.trimmingCharacters(in: .whitespaces).last.map { ".?!".contains($0) } ?? false
            if long || (sentence && words.count > 20) { flush() }
        }
        flush()
        return cues
    }

    private static func legacyCues(_ url: URL, locale: Locale) async throws -> [Subtitles.Cue] {
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            throw ConvertError.failed("Speech recognition isn't available")
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let result: SFSpeechRecognitionResult = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let error { resumed = true; continuation.resume(throwing: error); return }
                if let result, result.isFinal { resumed = true; continuation.resume(returning: result) }
            }
        }
        var cues: [Subtitles.Cue] = []
        var current: Subtitles.Cue?
        for segment in result.bestTranscription.segments {
            if var c = current, c.text.count + segment.substring.count < 70, segment.timestamp - c.start < 6 {
                c.text += " " + segment.substring
                c.end = segment.timestamp + segment.duration
                current = c
            } else {
                if let c = current { cues.append(c) }
                current = Subtitles.Cue(start: segment.timestamp, end: segment.timestamp + segment.duration, text: segment.substring)
            }
        }
        if let c = current { cues.append(c) }
        return cues
    }

    static func text(_ cues: [Subtitles.Cue]) -> String {
        var out = ""
        var last = 0.0
        for cue in cues {
            if !out.isEmpty { out += cue.start - last > 2 ? "\n\n" : " " }
            out += cue.text
            last = cue.end
        }
        return out + "\n"
    }
}

// MARK: - Video registry

enum VideoConversions {
    static let videos: Set<FileKind> = [.video]

    static func convert(_ context: ConvertContext, edit: Edit? = nil, preset: String, type: AVFileType, ext: String, suffix: String = "") async throws -> [URL] {
        let edit = edit ?? Media.Edit(context.options)
        let (composition, videoComposition) = try await Media.build([context.file], edit: edit)
        let url = context.output(ext: ext, suffix: suffix)
        try await Media.export(composition, preset: preset, type: type, to: url, videoComposition: videoComposition, progress: context.progress)
        return [url]
    }
    typealias Edit = Media.Edit

    static let all: [Conversion] = {
        var list: [Conversion] = []
        let fields: [ConvertOptions.Field] = [.videoHeight, .trim]
        func format(_ id: String, _ title: String, preset: String, type: AVFileType, ext: String, exclude: Set<String> = [], note: String? = nil) {
            list.append(Conversion(id: "video.\(id)", title: title, group: .video, symbol: "film", inputs: videos, fields: fields,
                                   note: note, excludesExtensions: exclude) { context in
                try await convert(context, preset: preset, type: type, ext: ext)
            })
        }
        format("mp4", "MP4 (H.264)", preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4", exclude: ["mp4"], note: "Plays everywhere.")
        format("hevc", "MP4 (HEVC, smaller)", preset: AVAssetExportPresetHEVCHighestQuality, type: .mp4, ext: "mp4", note: "About half the size of H.264 at the same quality.")
        format("mov", "MOV", preset: AVAssetExportPresetHighestQuality, type: .mov, ext: "mov", exclude: ["mov"])
        format("prores", "MOV (ProRes 422, for editing)", preset: AVAssetExportPresetAppleProRes422LPCM, type: .mov, ext: "mov", note: "Large files that edit smoothly.")
        list.append(Conversion(id: "video.gif", title: "GIF", group: .video, symbol: "photo.stack", inputs: videos,
                               note: "The first 15 seconds, 480 pixels wide.") { context in
            let url = context.output(ext: "gif")
            let ok = await MediaActions.writeGIF(from: context.file, to: url, fps: 12.5, maxWidth: 480, maxSeconds: 15, progress: context.progress)
            guard ok else { throw ConvertError.failed("The GIF couldn't be made") }
            return [url]
        })
        list.append(Conversion(id: "video.apng", title: "Animated PNG", group: .video, symbol: "photo.stack", inputs: videos,
                               note: "Sharper than a GIF, with full colour. The first 10 seconds.") { context in
            let frames = try await Media.frames(context.file, fps: 15, maxWidth: 480, maxSeconds: 10, progress: context.progress)
            let url = context.output(ext: "png")
            try ImageConversions.writeAnimation(frames, as: .png, to: url)
            return [url]
        })
        list.append(Conversion(id: "video.webp", title: "Animated WebP", group: .video, symbol: "photo.stack", inputs: videos,
                               note: "Much smaller than a GIF. The first 10 seconds.") { context in
            let frames = try await Media.frames(context.file, fps: 15, maxWidth: 480, maxSeconds: 10, progress: context.progress)
            let url = context.output(ext: "webp")
            try ImageConversions.animatedWebP(frames: frames, quality: 0.75).write(to: url)
            return [url]
        })
        list.append(Conversion(id: "video.m4a", title: "Audio only (M4A)", group: .video, symbol: "waveform", inputs: videos) { context in
            let asset = AVURLAsset(url: context.file)
            guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else { throw ConvertError.failed("This video has no sound") }
            let url = context.output(ext: "m4a")
            try await Media.export(asset, preset: AVAssetExportPresetAppleM4A, type: .m4a, to: url, progress: context.progress)
            return [url]
        })
        list.append(Conversion(id: "anim.mp4", title: "MP4 video", group: .video, symbol: "film", inputs: [.animatedImage],
                               note: "Far smaller than the GIF, and it plays everywhere.") { context in
            let frames = ImageConversions.frames(context.file)
            guard frames.count > 1 else { throw ConvertError.failed("This image isn't animated") }
            let url = context.output(ext: "mp4")
            try await Media.movie(from: frames, to: url, progress: context.progress)
            return [url]
        })

        // Tools
        func tool(_ id: String, _ title: String, symbol: String, inputs: Set<FileKind> = videos, combines: Bool = false, minimum: Int = 1,
                  fields: [ConvertOptions.Field] = [], asks: [ConvertOptions.Field] = [], note: String? = nil,
                  check: (@Sendable ([FileKind]) -> Bool)? = nil, _ run: @escaping @Sendable (ConvertContext) async throws -> [URL]) {
            list.append(Conversion(id: "video.\(id)", title: title, group: .video, kind: .tool, symbol: symbol, inputs: inputs,
                                   combinesFiles: combines, minimumFiles: minimum, fields: fields, asks: asks, note: note,
                                   selectionCheck: check, perform: run))
        }
        for (height, title) in [(2160, "4K"), (1080, "1080p"), (720, "720p"), (480, "480p")] {
            tool("size\(height)", "Resize to \(title)", symbol: "arrow.down.right.and.arrow.up.left", note: "Smaller videos are left at their size.") { context in
                var edit = Edit()
                edit.maxHeight = height
                return try await convert(context, edit: edit, preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4", suffix: " (\(title))")
            }
        }
        tool("target", "Make It Smaller Than…", symbol: "arrow.down.circle", fields: [.targetMB], asks: [.targetMB],
             note: "Picks the quality and size that fit, such as under 25 MB for email.") { context in
            guard let target = context.options.targetMB, target > 0 else { throw ConvertError.failed("Type a size in MB") }
            let asset = AVURLAsset(url: context.file)
            let duration = try await asset.load(.duration).seconds
            let track = try await Media.videoTrack(asset)
            let (natural, transform, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
            let shown = CGRect(origin: .zero, size: natural).applying(transform).size
            let shortSide = Int(min(abs(shown.width), abs(shown.height)))
            let audioBitrate = target < 8 ? 64_000 : 128_000
            let totalBits = target * 8_000_000 * 0.94
            let videoBitrate = Int(totalBits / max(duration, 0.1)) - audioBitrate
            guard videoBitrate > 80_000 else {
                throw ConvertError.failed("A \(Int(duration))-second video can't fit in \(target.formatted()) MB. Trim it first.")
            }
            // The largest size that still gets enough bits per pixel to look clean.
            let fps = Double(rate > 1 ? rate : 30)
            let aspect = max(abs(shown.width), abs(shown.height)) / CGFloat(max(1, shortSide))
            var height = shortSide
            for candidate in [2160, 1440, 1080, 720, 540, 480, 360, 240] where candidate <= shortSide {
                height = candidate
                let pixels = Double(candidate) * Double(candidate) * Double(aspect)
                if Double(videoBitrate) / (pixels * fps) >= 0.07 { break }
            }
            var edit = Edit()
            edit.maxHeight = height
            let (composition, videoComposition) = try await Media.build([context.file], edit: edit)
            let url = context.output(ext: "mp4", suffix: " (\(target.formatted()) MB)")
            try await Media.transcode(composition, videoComposition: videoComposition, to: url, videoBitrate: videoBitrate,
                                      audioBitrate: audioBitrate, progress: context.progress)
            return [url]
        }
        tool("trim", "Trim…", symbol: "timeline.selection", fields: [.trim], asks: [.trim]) { context in
            var edit = Edit()
            edit.trimStart = context.options.trimStart
            edit.trimEnd = context.options.trimEnd
            return try await convert(context, edit: edit, preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4", suffix: " (trimmed)")
        }
        tool("mute", "Remove the Sound", symbol: "speaker.slash") { context in
            var edit = Edit()
            edit.sound = false
            return try await convert(context, edit: edit, preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4", suffix: " (no sound)")
        }
        for (speed, title) in [(2.0, "Speed Up (2×)"), (1.5, "Speed Up (1.5×)"), (0.5, "Slow Down (0.5×)")] {
            tool("speed\(speed)", title, symbol: speed > 1 ? "hare" : "tortoise") { context in
                var edit = Edit()
                edit.speed = speed
                return try await convert(context, edit: edit, preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4", suffix: " (\(speed.formatted())×)")
            }
        }
        for (degrees, title, symbol) in [(90, "Rotate Right", "rotate.right"), (270, "Rotate Left", "rotate.left"), (180, "Turn Upside Down", "arrow.up.arrow.down")] {
            tool("rotate\(degrees)", title, symbol: symbol) { context in
                var edit = Edit()
                edit.rotate = degrees
                return try await convert(context, edit: edit, preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4", suffix: " (rotated)")
            }
        }
        tool("flip", "Flip Horizontally", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right") { context in
            var edit = Edit()
            edit.flip = true
            return try await convert(context, edit: edit, preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4", suffix: " (flipped)")
        }
        for (aspect, title, name) in [(1.0, "Crop to Square", "square"), (9.0 / 16, "Crop to Portrait (9:16)", "9x16"), (16.0 / 9, "Crop to Widescreen (16:9)", "16x9")] {
            tool("crop\(name)", title, symbol: "crop") { context in
                var edit = Edit()
                edit.cropAspect = aspect
                return try await convert(context, edit: edit, preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4", suffix: " (\(name.replacingOccurrences(of: "x", with: "×")))")
            }
        }
        tool("merge", "Join into One Video", symbol: "rectangle.stack.badge.plus", combines: true, minimum: 2,
             note: "In the order they're selected. Clips of other sizes are fitted to the first.") { context in
            let (composition, videoComposition) = try await Media.build(context.files, edit: Edit())
            let url = context.output(ext: "mp4", name: "Joined")
            try await Media.export(composition, preset: AVAssetExportPresetHighestQuality, type: .mp4, to: url, videoComposition: videoComposition, progress: context.progress)
            return [url]
        }
        tool("frames", "Save Frames Every…", symbol: "square.grid.3x3", fields: [.everySeconds], asks: [.everySeconds]) { context in
            let asset = AVURLAsset(url: context.file)
            let duration = try await asset.load(.duration).seconds
            let every = max(0.1, context.options.everySeconds)
            let times = stride(from: 0.0, to: duration, by: every).prefix(1000).map { $0 }
            let folder = context.outputFolder(suffix: " frames")
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let name = context.file.deletingPathExtension().lastPathComponent
            for (index, time) in times.enumerated() {
                try Task.checkCancellation()
                guard let image = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image else { continue }
                let stamp = Subtitles.stamp(time, comma: false).replacingOccurrences(of: ":", with: ".")
                try ImageConversions.write(image, as: .png, to: folder.appendingPathComponent("\(name) \(stamp).png"), quality: 1)
                context.progress(Double(index + 1) / Double(times.count))
            }
            return [folder]
        }
        tool("frame", "Save the Frame At…", symbol: "photo", fields: [.atSeconds], asks: [.atSeconds]) { context in
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: context.file))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let time = CMTime(seconds: context.options.atSeconds, preferredTimescale: 600)
            guard let image = try? await generator.image(at: time).image else { throw ConvertError.failed("There's no frame at that time") }
            let url = context.output(ext: "png", suffix: " at \(Subtitles.stamp(context.options.atSeconds, comma: false).replacingOccurrences(of: ":", with: "."))")
            try ImageConversions.write(image, as: .png, to: url, quality: 1)
            return [url]
        }
        tool("subtitles", "Burn In Subtitles", symbol: "captions.bubble.fill", inputs: [.video, .srt, .vtt], combines: true, minimum: 2,
             note: "Select a video and its .srt or .vtt file.",
             check: { kinds in kinds.count == 2 && kinds.filter { $0 == .video }.count == 1 }) { context in
            guard let video = context.files.first(where: { FileKind.of($0) == .video }),
                  let subtitles = context.files.first(where: { [.srt, .vtt].contains(FileKind.of($0)) }) else {
                throw ConvertError.failed("Select one video and one .srt or .vtt file")
            }
            let cues = Subtitles.parse(try DataFile.text(subtitles))
            guard !cues.isEmpty else { throw ConvertError.failed("No subtitles found in \(subtitles.lastPathComponent)") }
            let (composition, videoComposition) = try await Media.build([video], edit: Edit())
            videoComposition.animationTool = await MainActor.run { BurnedSubtitles.tool(cues: cues, size: videoComposition.renderSize) }
            let url = context.output(video, ext: "mp4", suffix: " (subtitled)")
            try await Media.export(composition, preset: AVAssetExportPresetHighestQuality, type: .mp4, to: url, videoComposition: videoComposition, progress: context.progress)
            return [url]
        }
        tool("slideshow", "Make a Slideshow Video", symbol: "play.rectangle.on.rectangle", inputs: [.image], combines: true, minimum: 2,
             note: "Three seconds per picture, in the order they're selected.") { context in
            var frames: [(CGImage, Double)] = []
            for file in context.files { frames.append((try await ImageConversions.image(file, maxPixels: 1920), 3)) }
            let url = context.output(ext: "mp4", name: "Slideshow")
            try await Media.movie(from: frames, to: url, progress: context.progress)
            return [url]
        }

        // ffmpeg
        func ffmpeg(_ id: String, _ title: String, inputs: Set<FileKind>, ext: String, args: [String], exclude: Set<String> = []) {
            list.append(Conversion(id: "ff.\(id)", title: title, group: .video, symbol: "film.stack", inputs: inputs, engines: [.ffmpeg],
                                   excludesExtensions: exclude) { context in
                let url = context.output(ext: ext)
                try await FFmpeg.run(context.file, arguments: args, output: url, progress: context.progress)
                return [url]
            })
        }
        let anyVideo: Set<FileKind> = [.video, .foreignVideo]
        ffmpeg("mp4", "MP4 (H.264)", inputs: [.foreignVideo], ext: "mp4", args: ["-c:v", "h264_videotoolbox", "-q:v", "65", "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart"])
        ffmpeg("webm", "WebM (VP9)", inputs: anyVideo, ext: "webm", args: ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1", "-c:a", "libopus", "-b:a", "128k"], exclude: ["webm"])
        ffmpeg("av1", "WebM (AV1, smallest)", inputs: anyVideo, ext: "webm", args: ["-c:v", "libsvtav1", "-crf", "35", "-preset", "8", "-c:a", "libopus", "-b:a", "128k"])
        ffmpeg("mkv", "MKV", inputs: anyVideo, ext: "mkv", args: ["-c", "copy"], exclude: ["mkv"])
        ffmpeg("avi", "AVI", inputs: anyVideo, ext: "avi", args: ["-c:v", "mpeg4", "-q:v", "4", "-c:a", "libmp3lame", "-q:a", "3"], exclude: ["avi"])
        list.append(Conversion(id: "ff.subs", title: "Subtitles track (SRT)", group: .video, symbol: "film.stack", inputs: [.foreignVideo],
                               engines: [.ffmpeg]) { context in
            if FFmpeg.probe != nil, await !FFmpeg.streamTypes(context.file).contains("subtitle") {
                throw ConvertError.failed("This video has no subtitle track")
            }
            let url = context.output(ext: "srt")
            try await FFmpeg.run(context.file, arguments: ["-map", "0:s:0", "-c:s", "srt"], output: url, progress: context.progress)
            return [url]
        })
        return list
    }()
}

// MARK: - Audio

enum AudioFiles {
    struct Target {
        let fileType: String
        let dataFormat: String
        var bitrate: Int? = nil
    }

    static let targets: [(id: String, title: String, ext: String, suffix: String, target: Target)] = [
        ("m4a", "M4A (AAC)", "m4a", "", Target(fileType: "m4af", dataFormat: "aac")),
        ("alac", "Apple Lossless (M4A)", "m4a", " (lossless)", Target(fileType: "m4af", dataFormat: "alac")),
        ("wav", "WAV", "wav", "", Target(fileType: "WAVE", dataFormat: "LEI16")),
        ("aiff", "AIFF", "aiff", "", Target(fileType: "AIFF", dataFormat: "BEI16")),
        ("flac", "FLAC", "flac", "", Target(fileType: "flac", dataFormat: "flac")),
        ("opus", "Opus (in .caf)", "caf", "", Target(fileType: "caff", dataFormat: "opus@48000", bitrate: 96_000)),
    ]

    /// Encodes with macOS's own afconvert.
    static func encode(_ input: URL, to output: URL, _ target: Target, bitrate: Int? = nil, mono: Bool = false, sampleRate: Int? = nil) async throws {
        if mono {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelf-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let mixed = folder.appendingPathComponent("mono.caf")
            try await ProcessRunner.check("/usr/bin/afconvert", ["-f", "caff", "-d", "LEF32", "-c", "1", input.path, mixed.path],
                                          failure: "The audio couldn't be made mono")
            return try await encode(mixed, to: output, target, bitrate: bitrate, mono: false, sampleRate: sampleRate)
        }
        var dataFormat = target.dataFormat
        if let sampleRate, !dataFormat.contains("@") { dataFormat += "@\(sampleRate)" }
        let args = ["-f", target.fileType, "-d", dataFormat]
        if let bits = target.bitrate ?? bitrate, ["aac", "opus@48000"].contains(target.dataFormat) {
            // Low sample rates can't take high bitrates; then the encoder picks its own.
            if (try? await ProcessRunner.check("/usr/bin/afconvert", args + ["-b", String(bits), input.path, output.path], failure: "")) != nil { return }
            try? FileManager.default.removeItem(at: output)
        }
        try await ProcessRunner.check("/usr/bin/afconvert", args + [input.path, output.path], failure: "The audio couldn't be converted")
    }

    /// Writes a processed copy (trimmed, faded, louder) as a temporary 32-bit WAV.
    static func render(_ input: URL, trimStart: Double? = nil, trimEnd: Double? = nil, fade: Double? = nil, normalize: Bool = false,
                       progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        var source = input
        var extracted: URL?
        if Media.isVideo(input) { source = try await Media.soundtrack(input); extracted = source }
        defer { if let extracted { try? FileManager.default.removeItem(at: extracted) } }
        let file = try AVAudioFile(forReading: source)
        let format = file.processingFormat
        let rate = format.sampleRate
        let startFrame = AVAudioFramePosition(max(0, (trimStart ?? 0) * rate))
        let endFrame = min(file.length, trimEnd.map { AVAudioFramePosition($0 * rate) } ?? file.length)
        guard endFrame > startFrame else { throw ConvertError.failed("The trim leaves nothing: the end must come after the start") }
        let frames = endFrame - startFrame
        let chunk: AVAudioFrameCount = 32_768
        // Pass 1: loudness, when evening it out.
        var gain: Float = 1
        if normalize {
            var peak: Float = 0, sum = 0.0, count = 0.0
            file.framePosition = startFrame
            while file.framePosition < endFrame {
                try Task.checkCancellation()
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
                try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(chunk), endFrame - file.framePosition)))
                if buffer.frameLength == 0 { break }
                for c in 0..<Int(format.channelCount) {
                    let data = buffer.floatChannelData![c]
                    for i in 0..<Int(buffer.frameLength) { let v = data[i]; peak = max(peak, abs(v)); sum += Double(v * v); count += 1 }
                }
                progress?(Double(file.framePosition - startFrame) / Double(frames) * 0.4)
            }
            guard peak > 0.0001 else { throw ConvertError.failed("This file is silent") }
            let rms = sqrt(sum / max(count, 1))
            // Aim for an even level of about -16 dB, never letting peaks clip.
            gain = Float(min(0.158 / rms, 0.89 / Double(peak)))
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("render-\(UUID().uuidString).caf")
        let out = try AVAudioFile(forWriting: temp, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 32,
                                                               AVLinearPCMIsFloatKey: true],
                                  commonFormat: .pcmFormatFloat32, interleaved: false)
        file.framePosition = startFrame
        let fadeFrames = fade.map { Float($0 * rate) } ?? 0
        while file.framePosition < endFrame {
            try Task.checkCancellation()
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
            let position = file.framePosition - startFrame
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(chunk), endFrame - file.framePosition)))
            if buffer.frameLength == 0 { break }
            if gain != 1 || fadeFrames > 0 {
                for c in 0..<Int(format.channelCount) {
                    let data = buffer.floatChannelData![c]
                    for i in 0..<Int(buffer.frameLength) {
                        var g = gain
                        if fadeFrames > 0 {
                            let n = Float(position + Int64(i))
                            g *= min(1, n / fadeFrames, (Float(frames) - n) / fadeFrames)
                        }
                        data[i] = min(1, max(-1, data[i] * g))
                    }
                }
            }
            try out.write(from: buffer)
            progress?((normalize ? 0.4 : 0) + Double(file.framePosition - startFrame) / Double(frames) * (normalize ? 0.5 : 0.9))
        }
        return temp
    }

    /// Joins audio files end to end through a composition.
    static func merge(_ urls: [URL], to output: URL, fileType: AVFileType, progress: @escaping @Sendable (Double) -> Void) async throws {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ConvertError.failed("The audio couldn't be prepared")
        }
        var cursor = CMTime.zero
        for url in urls {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let duration = try await asset.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: cursor)
            cursor = cursor + duration
        }
        guard cursor > .zero else { throw ConvertError.failed("None of these files has sound") }
        try await Media.export(composition, preset: AVAssetExportPresetAppleM4A, type: .m4a, to: output, progress: progress)
    }
}

/// When the voice last gave some sound.
private final class LastSound: @unchecked Sendable { var date = Date() }

/// Text read aloud into an audio file with a macOS voice.
@MainActor
final class SpeechFileWriter: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var finished: (() -> Void)?
    private var spoken: ((Int) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished?() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished?() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange,
                                       utterance: AVSpeechUtterance) {
        let end = characterRange.location + characterRange.length
        Task { @MainActor in self.spoken?(end) }
    }

    /// Voices for the user's language, best first. Novelty voices (Zarvox, Bubbles, Bad News…)
    /// and personal voices are left out.
    static func voices() -> [AVSpeechSynthesisVoice] {
        let code = AVSpeechSynthesisVoice.currentLanguageCode()
        let language = String(code.prefix { $0 != "-" })
        let system = AVSpeechSynthesisVoice(language: code)?.identifier
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice) }
            .sorted { a, b in
                let ra = rank(a, locale: code, system: system), rb = rank(b, locale: code, system: system)
                return ra != rb ? ra > rb : a.name < b.name
            }
    }

    /// Higher is better: Premium, then Enhanced, then standard voices; among those, the voice
    /// macOS itself uses for the language and region, then Apple's natural-sounding voices
    /// ahead of the older, more robotic ones (Eloquence's Eddy or Flo, MacinTalk's Fred or Ralph).
    private static func rank(_ voice: AVSpeechSynthesisVoice, locale: String, system: String?) -> Int {
        var score = voice.quality.rawValue * 100
        if voice.identifier == system { score += 30 }
        if voice.language == locale { score += 10 }
        if voice.identifier.hasPrefix("com.apple.voice.") { score += 20 } else if !voice.identifier.contains("eloquence") { score -= 10 }
        return score
    }

    /// A voice's name with its accent and quality, such as "Ava (United States, Premium)".
    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        var parts: [String] = []
        if let region = voice.language.split(separator: "-").last.map(String.init), voice.language.contains("-"),
           let name = Locale.current.localizedString(forRegionCode: region) { parts.append(name) }
        switch voice.quality {
        case .premium: parts.append("Premium")
        case .enhanced: parts.append("Enhanced")
        default: break
        }
        return parts.isEmpty ? voice.name : "\(voice.name) (\(parts.joined(separator: ", ")))"
    }

    /// Text as it should be heard: list bullets and table tabs aren't read out, and runs of
    /// spaces are tidied.
    static func speakable(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?m)^[ \t]*[•\-*+▪◦][ \t]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\t", with: ", ")
            .replacingOccurrences(of: #"[ ]{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func write(_ text: String, voice: String?, to url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let text = Self.speakable(text)
        let utterance = AVSpeechUtterance(string: text)
        if let voice, let chosen = AVSpeechSynthesisVoice(identifier: voice) { utterance.voice = chosen }
        else { utterance.voice = Self.voices().first ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode()) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("speech-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: temp) }
        let box = UncheckedBox(NSMutableArray()) // [AVAudioFile]
        let failed = UncheckedBox(NSMutableArray())
        let lastSound = LastSound()
        let length = max(1, (text as NSString).length)
        spoken = { end in progress?(min(0.95, Double(end) / Double(length))) }
        await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var done = false
            finished = {
                guard !done else { return }
                done = true
                continuation.resume()
            }
            synthesizer.write(utterance) { buffer in
                // A long text is spoken in chunks with an empty buffer between each, not only at
                // the end, so the delegate's didFinish says when it's done, not an empty buffer.
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { return }
                lastSound.date = Date()
                do {
                    if box.value.count == 0 {
                        box.value.add(try AVAudioFile(forWriting: temp, settings: pcm.format.settings, commonFormat: pcm.format.commonFormat,
                                                      interleaved: pcm.format.isInterleaved))
                    }
                    try (box.value[0] as! AVAudioFile).write(from: pcm)
                } catch {
                    failed.value.add(error)
                }
            }
            // If the voice stops answering, finish with what was recorded rather than wait forever.
            Task { @MainActor [weak self] in
                while !done {
                    try? await Task.sleep(for: .seconds(1))
                    if Date().timeIntervalSince(lastSound.date) > 60 {
                        self?.synthesizer.stopSpeaking(at: .immediate)
                        self?.finished?()
                    }
                }
            }
        }
        } onCancel: {
            Task { @MainActor in
                self.synthesizer.stopSpeaking(at: .immediate)
                self.finished?()
            }
        }
        finished = nil
        spoken = nil
        try Task.checkCancellation()
        guard box.value.count > 0, failed.value.count == 0 else { throw ConvertError.failed("The voice couldn't be recorded") }
        box.value.removeAllObjects() // closes the file
        try await AudioFiles.encode(temp, to: url, AudioFiles.Target(fileType: "m4af", dataFormat: "aac"), bitrate: 96_000)
    }
}

enum AudioConversions {
    static let audio: Set<FileKind> = [.audio]

    static let all: [Conversion] = {
        var list: [Conversion] = []
        for (id, title, ext, suffix, target) in AudioFiles.targets {
            list.append(Conversion(id: "audio.\(id)", title: title, group: .audio, symbol: "waveform", inputs: audio,
                                   fields: id == "m4a" ? [.audioBitrate, .sampleRate, .mono, .trim] : id == "opus" ? [.mono, .trim] : [.sampleRate, .mono, .trim],
                                   excludesExtensions: id == "m4a" || id == "alac" ? [] : [ext]) { context in
                let options = context.options
                var input = context.file
                var temp: URL?
                if options.trimStart != nil || options.trimEnd != nil {
                    input = try await AudioFiles.render(context.file, trimStart: options.trimStart, trimEnd: options.trimEnd, progress: context.progress)
                    temp = input
                }
                defer { if let temp { try? FileManager.default.removeItem(at: temp) } }
                let url = context.output(ext: ext, suffix: suffix)
                try await AudioFiles.encode(input, to: url, target, bitrate: options.audioBitrate * 1000, mono: options.mono, sampleRate: options.sampleRate)
                return [url]
            })
        }
        list.append(Conversion(id: "audio.m4r", title: "iPhone ringtone (M4R)", group: .audio, symbol: "bell", inputs: audio.union([.video]),
                               fields: [.trim], note: "The first 40 seconds, or the part you trim to.") { context in
            let start = context.options.trimStart ?? 0
            let end = min(context.options.trimEnd ?? (start + 40), start + 40)
            let temp = try await AudioFiles.render(context.file, trimStart: start, trimEnd: end, fade: 0.5, progress: context.progress)
            defer { try? FileManager.default.removeItem(at: temp) }
            let url = context.output(ext: "m4r")
            try await AudioFiles.encode(temp, to: url, AudioFiles.Target(fileType: "m4af", dataFormat: "aac"), bitrate: 256_000)
            return [url]
        })
        list.append(Conversion(id: "audio.m4b", title: "Audiobook (M4B)", group: .audio, symbol: "book", inputs: audio, combinesFiles: true,
                               note: "Several files are joined into one book, in the order they're selected.") { context in
            let url = context.output(ext: "m4b", name: context.files.count > 1 ? "Audiobook" : nil)
            if context.files.count == 1 {
                try await AudioFiles.encode(context.file, to: url, AudioFiles.Target(fileType: "m4bf", dataFormat: "aac"), bitrate: 96_000)
            } else {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("book-\(UUID().uuidString).m4a")
                defer { try? FileManager.default.removeItem(at: temp) }
                try await AudioFiles.merge(context.files, to: temp, fileType: .m4a, progress: context.progress)
                try FileManager.default.moveItem(at: temp, to: url)
            }
            return [url]
        })

        func tool(_ id: String, _ title: String, symbol: String, inputs: Set<FileKind> = audio, combines: Bool = false, minimum: Int = 1,
                  fields: [ConvertOptions.Field] = [], asks: [ConvertOptions.Field] = [], note: String? = nil, copies: Bool = false,
                  _ run: @escaping @Sendable (ConvertContext) async throws -> [URL]) {
            list.append(Conversion(id: "audio.\(id)", title: title, group: .audio, kind: .tool, symbol: symbol, inputs: inputs,
                                   combinesFiles: combines, minimumFiles: minimum, fields: fields, asks: asks, note: note, copiesResult: copies, perform: run))
        }
        @Sendable func keepFormat(_ url: URL) -> (String, AudioFiles.Target) {
            let ext = url.pathExtension.lowercased()
            if let match = AudioFiles.targets.first(where: { $0.ext == ext && $0.id != "alac" }) { return (ext, match.target) }
            return ("m4a", AudioFiles.targets[0].target)
        }
        tool("trim", "Trim…", symbol: "timeline.selection", fields: [.trim], asks: [.trim]) { context in
            let temp = try await AudioFiles.render(context.file, trimStart: context.options.trimStart, trimEnd: context.options.trimEnd, progress: context.progress)
            defer { try? FileManager.default.removeItem(at: temp) }
            let (ext, target) = keepFormat(context.file)
            let url = context.output(ext: ext, suffix: " (trimmed)")
            try await AudioFiles.encode(temp, to: url, target, bitrate: 256_000)
            return [url]
        }
        tool("fade", "Fade In and Out", symbol: "slider.horizontal.below.rectangle", fields: [.fadeSeconds]) { context in
            let temp = try await AudioFiles.render(context.file, fade: max(0.1, context.options.fadeSeconds), progress: context.progress)
            defer { try? FileManager.default.removeItem(at: temp) }
            let (ext, target) = keepFormat(context.file)
            let url = context.output(ext: ext, suffix: " (faded)")
            try await AudioFiles.encode(temp, to: url, target, bitrate: 256_000)
            return [url]
        }
        tool("normalize", "Even Out the Volume", symbol: "speaker.wave.2", note: "Brings quiet recordings up to a normal level without clipping.") { context in
            let temp = try await AudioFiles.render(context.file, normalize: true, progress: context.progress)
            defer { try? FileManager.default.removeItem(at: temp) }
            let (ext, target) = keepFormat(context.file)
            let url = context.output(ext: ext, suffix: " (levelled)")
            try await AudioFiles.encode(temp, to: url, target, bitrate: 256_000)
            return [url]
        }
        tool("mono", "Make Mono", symbol: "speaker") { context in
            let (ext, target) = keepFormat(context.file)
            let url = context.output(ext: ext, suffix: " (mono)")
            try await AudioFiles.encode(context.file, to: url, target, bitrate: 128_000, mono: true)
            return [url]
        }
        tool("merge", "Join into One File", symbol: "rectangle.stack.badge.plus", combines: true, minimum: 2,
             note: "In the order they're selected, saved as M4A.") { context in
            let url = context.output(ext: "m4a", name: "Joined")
            try await AudioFiles.merge(context.files, to: url, fileType: .m4a, progress: context.progress)
            return [url]
        }
        let speech: Set<FileKind> = [.audio, .video]
        tool("transcribe", "Transcribe to Text", symbol: "text.quote", inputs: speech, note: "On this Mac; nothing is uploaded.") { context in
            let cues = try await Transcriber.cues(context.file, progress: context.progress)
            guard !cues.isEmpty else { throw ConvertError.failed("No speech was found") }
            let url = context.output(ext: "txt", suffix: " (transcript)")
            try Transcriber.text(cues).write(to: url, atomically: true, encoding: .utf8)
            return [url]
        }
        tool("srt", "Transcribe to Subtitles (SRT)", symbol: "captions.bubble", inputs: speech, note: "On this Mac; nothing is uploaded.") { context in
            let cues = try await Transcriber.cues(context.file, progress: context.progress)
            guard !cues.isEmpty else { throw ConvertError.failed("No speech was found") }
            let url = context.output(ext: "srt")
            try Subtitles.srt(cues).write(to: url, atomically: true, encoding: .utf8)
            return [url]
        }
        list.append(Conversion(id: "text.speech", title: "Spoken audio (M4A)", group: .audio, symbol: "speaker.wave.3",
                               inputs: [.plainText, .markdown], fields: [.voice],
                               note: "The whole file, read aloud by the best voice installed for your language. Enhanced and Premium voices sound most natural: add them in System Settings › Accessibility › Spoken Content › System Voice › Manage Voices.") { context in
            var text = try DataFile.text(context.file)
            if FileKind.of(context.file) == .markdown { text = MarkdownHTML.plainText(fromMarkdown: text) }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ConvertError.failed("The file is empty") }
            let url = context.output(ext: "m4a", suffix: " (spoken)")
            let voice = context.options.voice
            let progress = context.progress
            try await MainActor.run { SpeechFileWriter() }.write(text, voice: voice, to: url, progress: progress)
            return [url]
        })

        // ffmpeg
        func ffmpeg(_ id: String, _ title: String, inputs: Set<FileKind>, ext: String, args: [String], exclude: Set<String> = []) {
            list.append(Conversion(id: "ff.\(id)", title: title, group: .audio, symbol: "waveform.badge.plus", inputs: inputs, engines: [.ffmpeg],
                                   excludesExtensions: exclude) { context in
                try await FFmpeg.requireSound(context.file)
                let url = context.output(ext: ext)
                try await FFmpeg.run(context.file, arguments: args, output: url, progress: context.progress)
                return [url]
            })
        }
        let anyAudio: Set<FileKind> = [.audio, .foreignAudio, .video, .foreignVideo]
        ffmpeg("mp3", "MP3", inputs: anyAudio, ext: "mp3", args: ["-vn", "-c:a", "libmp3lame", "-q:a", "2"], exclude: ["mp3"])
        list.append(Conversion(id: "ff.ogg", title: "Ogg Vorbis", group: .audio, symbol: "waveform.badge.plus", inputs: anyAudio, engines: [.ffmpeg],
                               excludesExtensions: ["ogg"]) { context in
            // ffmpeg's own Vorbis encoder (used when it's built without libvorbis, as Homebrew's
            // is) only writes stereo.
            try await FFmpeg.requireSound(context.file)
            let args = await FFmpeg.hasEncoder("libvorbis") ? ["-vn", "-c:a", "libvorbis", "-q:a", "5"]
                : ["-vn", "-c:a", "vorbis", "-strict", "-2", "-ac", "2", "-q:a", "5"]
            let url = context.output(ext: "ogg")
            try await FFmpeg.run(context.file, arguments: args, output: url, progress: context.progress)
            return [url]
        })
        ffmpeg("audiom4a", "M4A (AAC)", inputs: [.foreignAudio], ext: "m4a", args: ["-vn", "-c:a", "aac", "-b:a", "192k"])
        ffmpeg("audiowav", "WAV", inputs: [.foreignAudio], ext: "wav", args: ["-vn", "-c:a", "pcm_s16le"])
        return list
    }()
}
