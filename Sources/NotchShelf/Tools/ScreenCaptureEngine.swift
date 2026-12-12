import AVFoundation
import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case noPermission
    case windowGone
    case noDisplay
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .noPermission: return "NotchShelf needs Screen Recording permission. Allow it in System Settings › Privacy & Security."
        case .windowGone: return "That window has closed."
        case .noDisplay: return "Couldn't find that screen."
        case .writerFailed(let reason): return "The recording couldn't be saved: \(reason)"
        }
    }
}

/// Takes still pictures of the screen with ScreenCaptureKit.
enum ScreenGrabber {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// A picture of the target. NotchShelf's own windows are always left out.
    static func image(of target: CaptureTarget, windowShadow: Bool) async throws -> CGImage {
        let (filter, config) = try await setup(for: target)
        config.showsCursor = false
        config.captureResolution = .best
        config.colorSpaceName = CGColorSpace.displayP3
        if case .window = target { config.ignoreShadowsSingleWindow = true }
        var image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        // The pixels come back in Display P3 but untagged; tag them so colours stay true.
        if image.colorSpace == nil || image.colorSpace?.name == nil,
           let p3 = CGColorSpace(name: CGColorSpace.displayP3), let tagged = image.copy(colorSpace: p3) {
            image = tagged
        }
        if case .window = target, windowShadow { return addShadow(to: image, scale: CGFloat(filter.pointPixelScale)) }
        return image
    }

    /// The filter and a configuration sized for the target, shared with screen recording.
    static func setup(for target: CaptureTarget) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let config = SCStreamConfiguration()
        switch target {
        case .window(let id, _):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.windowGone }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            config.width = even(filter.contentRect.width * scale)
            config.height = even(filter.contentRect.height * scale)
            return (filter, config)
        case .area(let rect), .display(_, let rect):
            let cgRect = ScreenGeometry.cg(fromCocoa: rect)
            let center = CGPoint(x: cgRect.midX, y: cgRect.midY)
            guard let display = content.displays.first(where: { $0.frame.contains(center) }) ?? content.displays.first
            else { throw CaptureError.noDisplay }
            let mine = content.applications.filter { $0.processID == getpid() }
            let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
            let scale = CGFloat(filter.pointPixelScale)
            let local = cgRect.intersection(display.frame).offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            if local.size != display.frame.size { config.sourceRect = local }
            config.width = even(local.width * scale)
            config.height = even(local.height * scale)
            return (filter, config)
        }
    }

    /// Video encoders want even dimensions; screenshots don't mind.
    private static func even(_ value: CGFloat) -> Int { max(2, Int(value.rounded()) / 2 * 2) }

    /// Draws the window on a transparent canvas with a soft shadow, like macOS's own window
    /// screenshots.
    static func addShadow(to image: CGImage, scale: CGFloat) -> CGImage {
        let pad = Int(36 * scale)
        let width = image.width + pad * 2
        let height = image.height + pad * 2
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 28 * scale,
                          color: CGColor(gray: 0, alpha: 0.45))
        context.draw(image, in: CGRect(x: pad, y: pad, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw CaptureError.writerFailed("couldn't create the file") }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.writerFailed("couldn't write the file") }
    }
}

/// Records the screen to a movie file: ScreenCaptureKit frames go straight into an
/// AVAssetWriter, which works the same on every supported macOS.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Options {
        var hevc = false
        var systemAudio = false
        var microphone = false
        var showsCursor = true
        var showsClicks = true
        var frameRate = 60
    }

    let url: URL
    private let options: Options
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    /// All writer work happens on this queue, which is also where frames arrive.
    private let queue = DispatchQueue(label: "notchshelf.recorder", qos: .userInitiated)
    private var sessionStarted = false
    private var lastVideoTime = CMTime.invalid
    private(set) var framesWritten = 0
    /// Why the last stop() returned nil.
    private(set) var failure: String?
    private var stopped = false
    /// Called when macOS stops the stream on its own (for example from the menu bar's
    /// recording indicator).
    var onUnexpectedStop: ((Error?) -> Void)?

    init(url: URL, options: Options) {
        self.url = url
        self.options = options
    }

    func start(_ target: CaptureTarget) async throws {
        let (filter, config) = try await ScreenGrabber.setup(for: target)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.frameRate))
        config.queueDepth = 6
        config.showsCursor = options.showsCursor
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        if #available(macOS 15.0, *) { config.showMouseClicks = options.showsCursor && options.showsClicks }
        if options.systemAudio {
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
        }
        if #available(macOS 15.0, *), options.microphone { config.captureMicrophone = true }

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let pixels = Double(config.width * config.height)
        let bitsPerPixel = options.hevc ? 0.05 : 0.08
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: options.hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: config.width,
            AVVideoHeightKey: config.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(pixels * Double(options.frameRate) * bitsPerPixel),
                AVVideoExpectedSourceFrameRateKey: options.frameRate,
                AVVideoMaxKeyFrameIntervalKey: options.frameRate * 2,
                AVVideoAllowFrameReorderingKey: false,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        writer.add(video)
        videoInput = video
        if options.systemAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.aacSettings(channels: 2))
            audio.expectsMediaDataInRealTime = true
            writer.add(audio)
            audioInput = audio
        }
        if #available(macOS 15.0, *), options.microphone {
            let mic = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.aacSettings(channels: 1))
            mic.expectsMediaDataInRealTime = true
            writer.add(mic)
            micInput = mic
        }
        guard writer.startWriting() else {
            throw CaptureError.writerFailed(writer.error?.localizedDescription ?? "unknown error")
        }
        self.writer = writer

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if options.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if #available(macOS 15.0, *), options.microphone {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        }
        try await stream.startCapture()
        self.stream = stream
    }

    private static func aacSettings(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
         AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000]
    }

    /// Stops capturing and finishes the file. Returns nil if no frame was ever recorded.
    func stop() async -> URL? {
        trace("stop: stream=\(stream != nil) frames=\(framesWritten)")
        if let stream { try? await stream.stopCapture() }
        trace("stop: capture stopped")
        stream = nil
        let result = await finish()
        trace("stop: finished \(result?.lastPathComponent ?? "nil") \(failure ?? "")")
        return result
    }

    private func trace(_ text: String) {
        if ProcessInfo.processInfo.environment["NOTCHSHELF_TRACE"] != nil { print("TRACE recorder \(text)"); fflush(stdout) }
    }

    private func finish() async -> URL? {
        let writer: AVAssetWriter? = queue.sync {
            guard !stopped, let writer = self.writer else { return nil }
            stopped = true
            if sessionStarted {
                let now = CMClockGetTime(CMClockGetHostTimeClock())
                writer.endSession(atSourceTime: CMTimeMaximum(now, lastVideoTime))
            }
            videoInput?.markAsFinished()
            audioInput?.markAsFinished()
            micInput?.markAsFinished()
            return writer
        }
        guard let writer else {
            failure = "already stopped"
            return nil
        }
        guard sessionStarted, framesWritten > 0 else {
            failure = writer.status == .failed ? (writer.error?.localizedDescription ?? "writer failed") : "no frames arrived"
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        await writer.finishWriting()
        if writer.status != .completed { failure = writer.error?.localizedDescription ?? "couldn't finish the file" }
        return writer.status == .completed ? url : nil
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopped, let writer, writer.status == .writing, sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard Self.isCompleteFrame(sampleBuffer), let videoInput else { return }
            let time = sampleBuffer.presentationTimeStamp
            if !sessionStarted {
                writer.startSession(atSourceTime: time)
                sessionStarted = true
            }
            if videoInput.isReadyForMoreMediaData, videoInput.append(sampleBuffer) {
                framesWritten += 1
                lastVideoTime = time
            }
        case .audio:
            guard sessionStarted, let audioInput, audioInput.isReadyForMoreMediaData else { return }
            audioInput.append(sampleBuffer)
        default:
            guard sessionStarted, let micInput, micInput.isReadyForMoreMediaData else { return }
            micInput.append(sampleBuffer)
        }
    }

    /// ScreenCaptureKit also sends "nothing changed" frames without pixels; only complete
    /// frames go in the file.
    private static func isCompleteFrame(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
        onUnexpectedStop?(error)
    }
}
