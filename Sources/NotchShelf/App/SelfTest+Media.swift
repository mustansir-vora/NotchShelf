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
    private static func makeTestVideo(at url: URL, seconds: Int, fps: Int, withAudio: Bool) async -> Bool {
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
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
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        /// Waits (up to 3 s) for an input to take more data.
        func ready(_ input: AVAssetWriterInput) async -> Bool {
            for _ in 0..<1500 where !input.isReadyForMoreMediaData { try? await Task.sleep(for: .milliseconds(2)) }
            return input.isReadyForMoreMediaData
        }

        // A 440 Hz tone as 16-bit mono PCM.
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

        // One second at a time: its sound, then its frames, so the writer can interleave them.
        for second in 0..<seconds {
            if let audioInput, let format {
                let count = Int(sampleRate)
                var samples = [Int16](repeating: 0, count: count)
                for index in 0..<count {
                    samples[index] = Int16(8000 * sin(2 * Double.pi * 440 * Double(index) / sampleRate))
                }
                let bytes = count * 2
                var blockBuffer: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                   customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0,
                                                   blockBufferOut: &blockBuffer)
                guard let blockBuffer else { return false }
                samples.withUnsafeBytes { raw in
                    _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: blockBuffer,
                                                      offsetIntoDestination: 0, dataLength: bytes)
                }
                var sample: CMSampleBuffer?
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                    allocator: nil, dataBuffer: blockBuffer, formatDescription: format, sampleCount: count,
                    presentationTimeStamp: CMTime(value: CMTimeValue(second * count), timescale: CMTimeScale(sampleRate)),
                    packetDescriptions: nil, sampleBufferOut: &sample)
                guard let sample, await ready(audioInput) else { return false }
                audioInput.append(sample)
            }
            for frame in (second * fps)..<((second + 1) * fps) {
                guard await ready(video), let pool = adaptor.pixelBufferPool else { return false }
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                guard let buffer else { return false }
                CVPixelBufferLockBaseAddress(buffer, [])
                if let base = CVPixelBufferGetBaseAddress(buffer) {
                    memset(base, Int32(30 + frame * 3), CVPixelBufferGetBytesPerRow(buffer) * height)
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
            }
        }
        video.markAsFinished()
        audioInput?.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed
    }
}
