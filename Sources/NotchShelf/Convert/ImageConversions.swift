import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision
import libwebp

/// Images: every format ImageIO can write, WebP through libwebp, SVG through WebKit, plus
/// resizing, metadata, icon sets, data URIs and QR codes.
enum ImageConversions {
    static let inputs: Set<FileKind> = [.image, .rawImage, .svg, .animatedImage]
    static let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])

    // MARK: Reading

    /// The first frame of any image, SVGs drawn by WebKit, upright.
    static func image(_ url: URL, maxPixels: Int? = nil) async throws -> CGImage {
        if FileKind.of(url) == .svg { return try await svg(url, width: maxPixels.map(CGFloat.init)) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ConvertError.unreadable(url.lastPathComponent) }
        var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true]
        if let maxPixels { options[kCGImageSourceThumbnailMaxPixelSize] = maxPixels } else {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let w = properties?[kCGImagePropertyPixelWidth] as? Int ?? 4096, h = properties?[kCGImagePropertyPixelHeight] as? Int ?? 4096
            options[kCGImageSourceThumbnailMaxPixelSize] = max(w, h)
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ConvertError.unreadable(url.lastPathComponent) }
        return image
    }

    @MainActor
    static func svg(_ url: URL, width: CGFloat? = nil) async throws -> CGImage {
        let text = try DataFile.text(url)
        var size = CGSize(width: 1024, height: 1024)
        if let document = try? XMLDocument(xmlString: text, options: []), let root = document.rootElement() {
            func number(_ name: String) -> CGFloat? {
                root.attribute(forName: name)?.stringValue.flatMap { Double($0.replacingOccurrences(of: "px", with: "")) }.map { CGFloat($0) }
            }
            if let w = number("width"), let h = number("height") { size = CGSize(width: w, height: h) }
            else if let box = root.attribute(forName: "viewBox")?.stringValue?.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap({ Double($0) }), box.count == 4 {
                size = CGSize(width: box[2], height: box[3])
            }
        }
        let longest = max(size.width, size.height, 1)
        let target = width ?? max(longest, 1024)
        let scale = target / longest
        let pixels = (width: max(1, Int((size.width * scale).rounded())), height: max(1, Int((size.height * scale).rounded())))
        let renderer = WebRenderer(size: NSSize(width: size.width, height: size.height))
        let html = "<html><body style=\"margin:0;background:transparent\"><img src=\"\(url.lastPathComponent)\" style=\"display:block;width:\(size.width)px;height:\(size.height)px\"></body></html>"
        renderer.webView.setValue(false, forKey: "drawsBackground")
        try await renderer.load(html: html, base: url.deletingLastPathComponent())
        let image = try await renderer.snapshot(width: size.width * scale)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw ConvertError.failed("The SVG couldn't be drawn") }
        if cg.width == pixels.width && cg.height == pixels.height { return cg }
        // Snapshots come at the screen's scale (2x on Retina); redraw at the size asked for.
        guard let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cg }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        return context.makeImage() ?? cg
    }

    // MARK: Writing

    static func write(_ image: CGImage, as type: UTType, to url: URL, quality: Double, dpi: Double? = nil) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ConvertError.failed("macOS can't write \(type.localizedDescription ?? type.identifier)")
        }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: type.identifier == "public.avif" ? min(quality, 0.99) : quality]
        var dpi = dpi
        if type.identifier == "com.apple.icns", dpi == nil, [1024, 64].contains(image.width) { dpi = 144 }
        if let dpi { properties[kCGImagePropertyDPIWidth] = dpi; properties[kCGImagePropertyDPIHeight] = dpi }
        CGImageDestinationAddImage(destination, flattenedIfNeeded(image, for: type), properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConvertError.failed("The image couldn't be saved") }
    }

    /// Formats without transparency get a white background instead of black.
    static func flattenedIfNeeded(_ image: CGImage, for type: UTType) -> CGImage {
        guard [UTType.jpeg, .bmp].contains(type) || type.identifier == "public.jpeg-2000",
              image.alphaInfo != .none, image.alphaInfo != .noneSkipLast, image.alphaInfo != .noneSkipFirst,
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    static func rgba(_ image: CGImage) -> (data: [UInt8], width: Int, height: Int)? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        // libwebp wants straight (not premultiplied) alpha.
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[i + 3]
            if a > 0 && a < 255 {
                for c in 0..<3 { pixels[i + c] = UInt8(min(255, Int(pixels[i + c]) * 255 / Int(a))) }
            }
        }
        return (pixels, width, height)
    }

    static func webp(_ image: CGImage, quality: Double, lossless: Bool = false) throws -> Data {
        guard let (pixels, width, height) = rgba(image) else { throw ConvertError.failed("The image couldn't be read") }
        var output: UnsafeMutablePointer<UInt8>?
        let size = pixels.withUnsafeBufferPointer { buffer -> Int in
            lossless ? WebPEncodeLosslessRGBA(buffer.baseAddress, Int32(width), Int32(height), Int32(width * 4), &output)
                : WebPEncodeRGBA(buffer.baseAddress, Int32(width), Int32(height), Int32(width * 4), Float(quality * 100), &output)
        }
        guard size > 0, let output else { throw ConvertError.failed("WebP encoding failed") }
        defer { WebPFree(output) }
        return Data(bytes: output, count: size)
    }

    /// An animated WebP from frames and their durations.
    static func animatedWebP(frames: [(CGImage, Double)], quality: Double) throws -> Data {
        guard let first = frames.first?.0 else { throw ConvertError.failed("No frames") }
        var options = WebPAnimEncoderOptions()
        guard WebPAnimEncoderOptionsInitInternal(&options, WEBP_MUX_ABI_VERSION) != 0,
              let encoder = WebPAnimEncoderNewInternal(Int32(first.width), Int32(first.height), &options, WEBP_MUX_ABI_VERSION) else {
            throw ConvertError.failed("WebP encoding failed")
        }
        defer { WebPAnimEncoderDelete(encoder) }
        var config = WebPConfig()
        guard WebPConfigInitInternal(&config, WEBP_PRESET_DEFAULT, Float(quality * 100), WEBP_ENCODER_ABI_VERSION) != 0 else {
            throw ConvertError.failed("WebP encoding failed")
        }
        var timestamp: Int32 = 0
        for (frame, duration) in frames {
            guard let (pixels, width, height) = rgba(frame), width == first.width, height == first.height else { continue }
            var picture = WebPPicture()
            guard WebPPictureInitInternal(&picture, WEBP_ENCODER_ABI_VERSION) != 0 else { continue }
            picture.width = Int32(width)
            picture.height = Int32(height)
            picture.use_argb = 1
            let imported = pixels.withUnsafeBufferPointer { WebPPictureImportRGBA(&picture, $0.baseAddress, Int32(width * 4)) }
            if imported != 0 { WebPAnimEncoderAdd(encoder, &picture, timestamp, &config) }
            WebPPictureFree(&picture)
            timestamp += Int32(max(20, duration * 1000))
        }
        WebPAnimEncoderAdd(encoder, nil, timestamp, nil)
        var data = WebPData()
        guard WebPAnimEncoderAssemble(encoder, &data) != 0, let bytes = data.bytes else { throw ConvertError.failed("WebP encoding failed") }
        defer { WebPFree(UnsafeMutableRawPointer(mutating: bytes)) }
        return Data(bytes: bytes, count: data.size)
    }

    /// The frames of an animated image and how long each shows.
    static func frames(_ url: URL, maxPixels: Int? = nil) -> [(CGImage, Double)] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        var frames: [(CGImage, Double)] = []
        for index in 0..<CGImageSourceGetCount(source) {
            var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true]
            options[kCGImageSourceThumbnailMaxPixelSize] = maxPixels ?? 4096
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { continue }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let delay: Double = {
                for key in [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyWebPDictionary, kCGImagePropertyHEICSDictionary] {
                    if let dict = properties?[key] as? [CFString: Any] {
                        let value = (dict[kCGImagePropertyGIFUnclampedDelayTime] ?? dict[kCGImagePropertyGIFDelayTime]
                                     ?? dict[kCGImagePropertyAPNGUnclampedDelayTime] ?? dict[kCGImagePropertyAPNGDelayTime]
                                     ?? dict[kCGImagePropertyWebPUnclampedDelayTime] ?? dict[kCGImagePropertyWebPDelayTime]) as? Double
                        if let value, value > 0.01 { return value }
                    }
                }
                return 0.1
            }()
            frames.append((image, delay))
        }
        return frames
    }

    /// An animated PNG or GIF from frames.
    static func writeAnimation(_ frames: [(CGImage, Double)], as type: UTType, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames.count, nil) else {
            throw ConvertError.failed("The animation couldn't be saved")
        }
        let loop: [CFString: Any] = type == .gif ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
            : [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]]
        CGImageDestinationSetProperties(destination, loop as CFDictionary)
        for (frame, delay) in frames {
            let properties: [CFString: Any] = type == .gif ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
                : [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delay]]
            CGImageDestinationAddImage(destination, frame, properties as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw ConvertError.failed("The animation couldn't be saved") }
    }

    static func resized(_ image: CGImage, longestSide: Int) -> CGImage {
        let scale = CGFloat(longestSide) / CGFloat(max(image.width, image.height))
        guard scale < 1 else { return image }
        return scaled(image, by: scale)
    }

    static func scaled(_ image: CGImage, by scale: CGFloat) -> CGImage {
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// A square canvas with the image fitted in the middle, for icons.
    static func square(_ image: CGImage, size: Int) -> CGImage {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        let scale = CGFloat(size) / CGFloat(max(image.width, image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        context.draw(image, in: CGRect(x: (CGFloat(size) - w) / 2, y: (CGFloat(size) - h) / 2, width: w, height: h))
        return context.makeImage() ?? image
    }

    static func qrCode(_ text: String, size: Int = 1024) throws -> CGImage {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { throw ConvertError.failed("QR codes aren't available") }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { throw ConvertError.failed("That's too long for a QR code") }
        let scale = CGFloat(size) / output.extent.width
        let scaledImage = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaledImage, from: scaledImage.extent) else { throw ConvertError.failed("The QR code couldn't be drawn") }
        return cg
    }

    static func readCodes(_ image: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    // MARK: Registry

    static let all: [Conversion] = {
        var list: [Conversion] = []
        let formats: [(String, String, String)] = [
            ("png", "PNG", "public.png"), ("jpg", "JPEG", "public.jpeg"), ("heic", "HEIC", "public.heic"), ("avif", "AVIF", "public.avif"),
            ("webp", "WebP", "org.webmproject.webp"), ("tiff", "TIFF", "public.tiff"), ("gif", "GIF", "com.compuserve.gif"),
            ("bmp", "BMP", "com.microsoft.bmp"), ("ico", "Windows icon (ICO)", "com.microsoft.ico"), ("icns", "Mac icon (ICNS)", "com.apple.icns"),
            ("psd", "Photoshop (PSD)", "com.adobe.photoshop-image"), ("tga", "TGA", "com.truevision.tga-image"),
            ("exr", "OpenEXR", "com.ilm.openexr-image"), ("jp2", "JPEG 2000", "public.jpeg-2000"),
        ]
        for (ext, title, identifier) in formats where ext == "webp" || writable.contains(identifier) {
            let type = UTType(identifier) ?? .png
            list.append(Conversion(id: "image.\(ext)", title: title, group: .images, symbol: "photo", inputs: inputs,
                                   fields: ["jpg", "heic", "avif", "webp", "jp2"].contains(ext) ? [.quality] : [],
                                   excludesExtensions: ext == "jpg" ? ["jpg", "jpeg"] : ext == "tiff" ? ["tif", "tiff"] : [ext]) { context in
                let url = context.output(ext: ext)
                let kind = FileKind.of(context.file)
                if kind == .animatedImage, ext == "webp" || ext == "gif" || ext == "png" {
                    let frames = frames(context.file)
                    if frames.count > 1 {
                        if ext == "webp" { try animatedWebP(frames: frames, quality: context.options.quality).write(to: url) }
                        else { try writeAnimation(frames, as: ext == "gif" ? .gif : .png, to: url) }
                        return [url]
                    }
                }
                var image = try await image(context.file)
                if ext == "ico" {
                    // Windows icons come in fixed sizes; use the largest the picture fills.
                    let side = max(image.width, image.height)
                    image = square(image, size: [256, 128, 64, 48, 32, 16].first { $0 <= side } ?? 16)
                }
                if ext == "icns" {
                    // Mac icons come in fixed sizes; use the largest the picture fills.
                    let side = max(image.width, image.height)
                    image = square(image, size: [1024, 512, 256, 128, 64, 32, 16].first { $0 <= side } ?? 16)
                }
                if ext == "webp" {
                    try webp(image, quality: context.options.quality).write(to: url)
                } else {
                    try write(image, as: type, to: url, quality: context.options.quality)
                }
                return [url]
            })
        }
        list.append(Conversion(id: "image.pdf", title: "PDF", group: .images, symbol: "doc.richtext", inputs: inputs) { context in
            let image = try await image(context.file)
            let url = context.output(ext: "pdf")
            var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) * 72 / 144, height: CGFloat(image.height) * 72 / 144)
            guard let pdf = CGContext(url as CFURL, mediaBox: &box, nil) else { throw ConvertError.failed("The PDF couldn't be made") }
            pdf.beginPDFPage(nil)
            pdf.draw(image, in: box)
            pdf.endPDFPage()
            pdf.closePDF()
            return [url]
        })

        // Tools
        func tool(_ id: String, _ title: String, symbol: String, fields: [ConvertOptions.Field] = [], asks: [ConvertOptions.Field] = [],
                  copies: Bool = false, note: String? = nil, inputs: Set<FileKind> = inputs, _ run: @escaping @Sendable (ConvertContext) async throws -> [URL]) {
            list.append(Conversion(id: "image.\(id)", title: title, group: .images, kind: .tool, symbol: symbol, inputs: inputs,
                                   fields: fields, asks: asks, note: note, copiesResult: copies, perform: run))
        }
        @Sendable func saveLike(_ context: ConvertContext, _ image: CGImage, suffix: String) throws -> URL {
            var ext = context.file.pathExtension.lowercased()
            var type = UTType(filenameExtension: ext) ?? .png
            if !writable.contains(type.identifier) || FileKind.of(context.file) == .svg || FileKind.of(context.file) == .rawImage
                || ["ico", "icns"].contains(ext) { type = .png; ext = "png" }
            let url = context.output(ext: ext, suffix: suffix)
            if ext == "webp" { try webp(image, quality: context.options.quality).write(to: url) } else { try write(image, as: type, to: url, quality: 0.92) }
            return url
        }
        for (side, title) in [(3840, "4K (3840 px)"), (1920, "1920 px"), (1280, "1280 px"), (800, "800 px")] {
            tool("resize\(side)", "Resize to \(title)", symbol: "arrow.down.right.and.arrow.up.left", note: "The longer side; smaller images are left as they are.") { context in
                [try saveLike(context, try await image(context.file, maxPixels: side), suffix: " (\(side) px)")]
            }
        }
        tool("compress", "Compress Image", symbol: "arrow.down.right.and.arrow.up.left", note: "A JPEG at most 2560 pixels on its longer side.",
             inputs: inputs.subtracting([.svg])) { context in
            let file = context.file
            guard CGImageSourceCreateWithURL(file as CFURL, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) != nil else {
                throw ConvertError.unreadable(file.lastPathComponent)
            }
            guard let url = await MainActor.run(body: { FileActions.compressImage(file) }) else { throw ConvertError.failed("The image couldn't be compressed") }
            return [url]
        }
        tool("half", "Resize to Half Size", symbol: "arrow.down.right.and.arrow.up.left") { context in
            [try saveLike(context, scaled(try await image(context.file), by: 0.5), suffix: " (half)")]
        }
        tool("resize", "Resize…", symbol: "arrow.down.right.and.arrow.up.left", fields: [.size], asks: [.size]) { context in
            guard let side = context.options.maxPixels, side > 0 else { throw ConvertError.failed("Type a size in pixels") }
            let source = try await image(context.file)
            let resized = max(source.width, source.height) > side ? resized(source, longestSide: side) : scaled(source, by: CGFloat(side) / CGFloat(max(source.width, source.height)))
            return [try saveLike(context, resized, suffix: " (\(side) px)")]
        }
        tool("strip", "Remove Location and Camera Details", symbol: "location.slash",
             note: "Copies the image without its location, camera, date and other details. The picture itself isn't re-compressed.",
             inputs: inputs.subtracting([.svg])) { context in
            guard let source = CGImageSourceCreateWithURL(context.file as CFURL, nil), let type = CGImageSourceGetType(source) else {
                throw ConvertError.unreadable(context.file.lastPathComponent)
            }
            let url = context.output(ext: context.file.pathExtension, suffix: " (no details)")
            if context.file.pathExtension.lowercased() == "webp" {
                guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ConvertError.unreadable(context.file.lastPathComponent) }
                try webp(image, quality: 1, lossless: true).write(to: url)
                return [url]
            }
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else { throw ConvertError.failed("This format can't be re-saved") }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            var options: [CFString: Any] = [kCGImageDestinationMetadata: CGImageMetadataCreateMutable(), kCGImageDestinationMergeMetadata: false,
                                            kCGImageMetadataShouldExcludeGPS: true, kCGImageMetadataShouldExcludeXMP: true]
            if let orientation = properties?[kCGImagePropertyOrientation] { options[kCGImageDestinationOrientation] = orientation }
            var error: Unmanaged<CFError>?
            if !CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) {
                // Formats that can't be copied that way are re-encoded with no metadata.
                guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                      let fresh = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else { throw ConvertError.failed("The details couldn't be removed") }
                CGImageDestinationAddImage(fresh, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
                guard CGImageDestinationFinalize(fresh) else { throw ConvertError.failed("The details couldn't be removed") }
            }
            return [url]
        }
        tool("appicon", "Make an App Icon Set", symbol: "app.dashed", note: "An .icns file and every PNG size, 16 to 1024 pixels.") { context in
            let source = try await image(context.file)
            let folder = context.outputFolder(suffix: " app icon")
            let iconset = folder.appendingPathComponent("AppIcon.iconset")
            try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
            for base in [16, 32, 128, 256, 512] {
                try write(square(source, size: base), as: .png, to: iconset.appendingPathComponent("icon_\(base)x\(base).png"), quality: 1)
                try write(square(source, size: base * 2), as: .png, to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"), quality: 1)
            }
            try await ProcessRunner.check("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", folder.appendingPathComponent("AppIcon.icns").path],
                                          failure: "The .icns couldn't be made")
            return [folder]
        }
        tool("favicon", "Make a Website Icon Set", symbol: "globe", note: "favicon.ico plus the PNG sizes browsers and phones ask for.") { context in
            let source = try await image(context.file)
            let folder = context.outputFolder(suffix: " favicons")
            let ico = folder.appendingPathComponent("favicon.ico")
            if let destination = CGImageDestinationCreateWithURL(ico as CFURL, "com.microsoft.ico" as CFString, 3, nil) {
                for size in [16, 32, 48] { CGImageDestinationAddImage(destination, square(source, size: size), nil) }
                CGImageDestinationFinalize(destination)
            }
            for (size, name) in [(16, "favicon-16x16.png"), (32, "favicon-32x32.png"), (180, "apple-touch-icon.png"),
                                 (192, "android-chrome-192x192.png"), (512, "android-chrome-512x512.png")] {
                try write(square(source, size: size), as: .png, to: folder.appendingPathComponent(name), quality: 1)
            }
            return [folder]
        }
        tool("datauri", "Copy as Data URI", symbol: "chevron.left.forwardslash.chevron.right", copies: true) { context in
            let data = try Data(contentsOf: context.file)
            guard data.count < 20_000_000 else { throw ConvertError.failed("That image is too big for a data URI") }
            let isPicture = FileKind.of(context.file) == .svg ? (try? XMLDocument(data: data)) != nil
                : CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } != nil
            guard isPicture else { throw ConvertError.unreadable(context.file.lastPathComponent) }
            let mime = UTType(filenameExtension: context.file.pathExtension)?.preferredMIMEType ?? "image/png"
            let uri = "data:\(mime);base64,\(data.base64EncodedString())"
            await MainActor.run { ConvertUI.copy(uri) }
            return []
        }
        tool("qrRead", "Read QR Codes", symbol: "qrcode.viewfinder", copies: true) { context in
            let codes = readCodes(try await image(context.file))
            guard !codes.isEmpty else { throw ConvertError.failed("No QR code or barcode found") }
            await MainActor.run { ConvertUI.copy(codes.joined(separator: "\n")) }
            return []
        }
        // Text files to a QR code.
        list.append(Conversion(id: "text.qr", title: "QR Code Image", group: .images, symbol: "qrcode",
                               inputs: [.plainText, .vcard]) { context in
            let text = try DataFile.text(context.file).trimmingCharacters(in: .whitespacesAndNewlines)
            let url = context.output(ext: "png", suffix: " (QR)")
            try write(try qrCode(text), as: .png, to: url, quality: 1)
            return [url]
        })
        return list
    }()
}
