import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Self-tests for the Phase 1 file actions: BMP/GIF conversion, video presets, GIF making,
/// audio extraction and "Save to". Everything happens in a temporary folder.
extension SelfTest {
    static func mediaTests() async {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("NotchShelfMedia-\(UUID().uuidString.prefix(6))")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // Image conversions to BMP and GIF.
        let png = dir.appendingPathComponent("Picture.png")
        let picture = NSImage(size: NSSize(width: 320, height: 200), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 100, dy: 50)).fill()
            return true
        }
        if let tiff = picture.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: png)
        }
        func type(of url: URL?) -> String? {
            guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceGetType(source) as String?
        }
        let bmp = FileActions.convertImage(png, to: .bmp)
        let gif = FileActions.convertImage(png, to: .gif)
        report("convert PNG → BMP and GIF",
               type(of: bmp) == UTType.bmp.identifier && type(of: gif) == UTType.gif.identifier,
               [bmp, gif].compactMap { $0?.lastPathComponent }.joined(separator: ", "))
        let back = bmp.flatMap { FileActions.convertImage($0, to: .png, suffix: " (from BMP)") }
        report("and back again", type(of: back) == UTType.png.identifier)

        // A two-second test video, with and without sound.
        let video = dir.appendingPathComponent("Clip.mov")
        let made = await makeTestVideo(at: video, seconds: 2, fps: 30, withAudio: false)
        let soundVideo = dir.appendingPathComponent("Clip with sound.mov")
        let madeSound = await makeTestVideo(at: soundVideo, seconds: 2, fps: 30, withAudio: true)
        report("create test videos", made && madeSound)
        guard made && madeSound else { return }

        var sawProgress = false
        let watcher = ToolCenter.shared.$activities.sink { list in
            if list.contains(where: { $0.toolID == "fileJob" }) { sawProgress = true }
        }
        let small = await MediaActions.compressVideo(video, preset: .hd720)
        let smallInfo = await videoInfo(small)
        report("compress video (720p) gives a playable MP4 of the same length",
               small?.pathExtension == "mp4" && abs((smallInfo?.seconds ?? 0) - 2) < 0.15,
               smallInfo.map { String(format: "%.2f s, %.0f×%.0f", $0.seconds, $0.size.width, $0.size.height) } ?? "no output")
        let hevc = await MediaActions.compressVideo(video, preset: .hevc1080)
        let hevcInfo = await videoInfo(hevc)
        report("compress video (HEVC)", hevcInfo?.codec == kCMVideoCodecType_HEVC,
               hevcInfo.map { "codec \(fourCC($0.codec))" } ?? "no output")
        report("a running export shows progress beside the notch, and clears after",
               sawProgress && !ToolCenter.shared.activities.contains { $0.toolID == "fileJob" })
        watcher.cancel()

        let animated = await MediaActions.makeGIF(from: video)
        var frames = 0, loops = -1, delay = 0.0
        if let animated, let source = CGImageSourceCreateWithURL(animated as CFURL, nil) {
            frames = CGImageSourceGetCount(source)
            let props = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
            loops = (props?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int ?? -1
            let first = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            delay = (first?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0
        }
        let width = animated.flatMap { url -> Int? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
            return props[kCGImagePropertyPixelWidth] as? Int
        } ?? 0
        report("make GIF: 2 s at 12.5 frames a second (GIF timing is in hundredths), looping, at most 480 wide",
               frames == 25 && loops == 0 && abs(delay - 0.08) < 0.001 && width > 0 && width <= 480,
               "\(frames) frames, loop \(loops), \(String(format: "%.3f", delay)) s each, \(width) px wide")

        let audio = await MediaActions.extractAudio(soundVideo)
        var audioSeconds = 0.0
        if let audio, let duration = try? await AVURLAsset(url: audio).load(.duration) {
            audioSeconds = CMTimeGetSeconds(duration)
        }
        let silent = await MediaActions.extractAudio(video)
        let silentHasAudio = await MediaActions.hasAudio(video)
        report("extract audio gives an M4A; a silent video gives nothing",
               audio?.pathExtension == "m4a" && abs(audioSeconds - 2) < 0.2 && silent == nil && !silentHasAudio,
               String(format: "%.2f s of audio", audioSeconds))

        // Save to a folder: copies, and numbers names that are taken.
        let folder = dir.appendingPathComponent("Saved", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = MediaActions.save([png, video], to: folder)
        let again = MediaActions.save([png], to: folder)
        report("save to a folder copies the files and keeps both when a name is taken",
               first.count == 2 && again.first?.lastPathComponent == "Picture 2.png" && fm.fileExists(atPath: png.path),
               (first + again).map(\.lastPathComponent).joined(separator: ", "))
        let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        report("“Save to” uses Downloads unless another folder is chosen",
               !AppSettings.shared.saveFolderPath.isEmpty || MediaActions.saveFolder == downloads,
               MediaActions.saveFolderName)
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func videoInfo(_ url: URL?) async -> (seconds: Double, size: CGSize, codec: FourCharCode)? {
        guard let url else { return nil }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration),
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let formats = try? await track.load(.formatDescriptions), let format = formats.first else { return nil }
        return (CMTimeGetSeconds(duration), size, CMFormatDescriptionGetMediaSubType(format))
    }

    /// Writes an H.264 video whose frames fade from dark to light, optionally with a tone.
    static func makeTestVideo(at url: URL, seconds: Int, fps: Int, withAudio: Bool) async -> Bool {
        let made = await writeTestVideo(at: url, seconds: seconds, fps: fps, withAudio: withAudio)
        if let why = made { print("SELFTEST NOTE couldn't make \(url.lastPathComponent): \(why)") }
        return made == nil
    }

    /// Nil when the video was written, or why it wasn't.
    private static func writeTestVideo(at url: URL, seconds: Int, fps: Int, withAudio: Bool) async -> String? {
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mov) } catch { return "no writer: \(error.localizedDescription)" }
        let width = 1280, height = 720
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)
        let sampleRate = 44_100.0
        var audioInput: AVAssetWriterInput?
        if withAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioInput = input
        }
        guard writer.startWriting() else { return "didn't start: \(writer.error?.localizedDescription ?? "no reason")" }
        writer.startSession(atSourceTime: .zero)

        // A 440 Hz tone as 16-bit mono PCM, one second per sample buffer.
        var format: CMAudioFormatDescription?
        if audioInput != nil {
            var description = AudioStreamBasicDescription(
                mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
                mBitsPerChannel: 16, mReserved: 0)
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                                           magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        }
        let count = Int(sampleRate)
        var tone = [Int16](repeating: 0, count: count)
        for index in 0..<count { tone[index] = Int16(8000 * sin(2 * Double.pi * 440 * Double(index) / sampleRate)) }
        let toneData = tone.withUnsafeBytes { Data($0) }
        let audioFormat = format
        func audioChunk(_ second: Int) -> CMSampleBuffer? {
            guard let audioFormat else { return nil }
            var blockBuffer: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: toneData.count, blockAllocator: nil,
                                               customBlockSource: nil, offsetToData: 0, dataLength: toneData.count, flags: 0,
                                               blockBufferOut: &blockBuffer)
            guard let blockBuffer else { return nil }
            toneData.withUnsafeBytes { raw in
                _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: toneData.count)
            }
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: blockBuffer, formatDescription: audioFormat, sampleCount: count,
                presentationTimeStamp: CMTime(value: CMTimeValue(second * count), timescale: CMTimeScale(sampleRate)),
                packetDescriptions: nil, sampleBufferOut: &sample)
            return sample
        }

        // The writer asks each track for data when it can take it. Feeding them in turn instead
        // can deadlock: at the end of a chunk of sound the writer may wait for more sound before
        // it takes more video, while the feeder waits on the video.
        final class Progress: @unchecked Sendable {
            let lock = NSLock()
            var frame = 0, second = 0, problem: String?, finished = false
        }
        let state = Progress()
        let totalFrames = seconds * fps
        let videoQueue = DispatchQueue(label: "selftest.video"), audioQueue = DispatchQueue(label: "selftest.audio")
        let done: Bool = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let group = DispatchGroup()
            func finish(_ ok: Bool) {
                state.lock.lock(); defer { state.lock.unlock() }
                guard !state.finished else { return }
                state.finished = true
                continuation.resume(returning: ok)
            }
            group.enter()
            var videoLeft = false
            video.requestMediaDataWhenReady(on: videoQueue) {
                while video.isReadyForMoreMediaData && state.frame < totalFrames {
                    guard let pool = adaptor.pixelBufferPool else { state.problem = "no pixel buffer pool"; state.frame = totalFrames; break }
                    var buffer: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                    guard let buffer else { state.problem = "no pixel buffer"; state.frame = totalFrames; break }
                    CVPixelBufferLockBaseAddress(buffer, [])
                    if let base = CVPixelBufferGetBaseAddress(buffer) {
                        memset(base, Int32(30 + state.frame * 3), CVPixelBufferGetBytesPerRow(buffer) * height)
                    }
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(state.frame), timescale: CMTimeScale(fps)))
                    state.frame += 1
                }
                if state.frame >= totalFrames && !videoLeft {
                    videoLeft = true
                    video.markAsFinished()
                    group.leave()
                }
            }
            if let audioInput {
                group.enter()
                var audioLeft = false
                audioInput.requestMediaDataWhenReady(on: audioQueue) {
                    while audioInput.isReadyForMoreMediaData && state.second < seconds {
                        guard let sample = audioChunk(state.second) else { state.problem = "no audio sample"; state.second = seconds; break }
                        audioInput.append(sample)
                        state.second += 1
                    }
                    if state.second >= seconds && !audioLeft {
                        audioLeft = true
                        audioInput.markAsFinished()
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) { finish(true) }
            // A writer that fails stops asking for data: give up rather than wait forever.
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(30 + seconds * 2)) { finish(false) }
        }
        guard done else {
            writer.cancelWriting()
            return "timed out at frame \(state.frame) of \(totalFrames), second \(state.second) of sound (\(writer.status.rawValue), \(writer.error?.localizedDescription ?? "no error"))"
        }
        if let problem = state.problem { writer.cancelWriting(); return problem }
        await writer.finishWriting()
        return writer.status == .completed ? nil : "didn't finish: \(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")"
    }
}
