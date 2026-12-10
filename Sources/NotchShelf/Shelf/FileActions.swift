import AppKit
import AVFoundation
import CoreImage
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Everything you can do to files sitting in the shelf or basket.
@MainActor
enum FileActions {
    // MARK: Basics

    static func open(_ urls: [URL]) {
        urls.forEach { NSWorkspace.shared.open($0) }
    }

    static func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func copyFiles(_ urls: [URL]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        HUDCenter.shared.message(urls.count == 1 ? "Copied" : "Copied \(urls.count) files", symbol: "doc.on.doc.fill")
    }

    static func copyPaths(_ urls: [URL]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        HUDCenter.shared.message("Path copied", symbol: "link")
    }

    static func airDrop(_ urls: [URL]) {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            HUDCenter.shared.message("AirDrop unavailable", symbol: "exclamationmark.triangle.fill")
            return
        }
        service.perform(withItems: urls)
    }

    static func share(_ urls: [URL], from view: NSView) {
        let picker = NSSharingServicePicker(items: urls)
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    static func trash(_ urls: [URL], store: ShelfStore) {
        NSWorkspace.shared.recycle(urls) { _, error in
            DispatchQueue.main.async {
                if error == nil {
                    store.remove(urls: urls)
                    HUDCenter.shared.message("Moved to Trash", symbol: "trash.fill")
                }
            }
        }
    }

    static func quickLook(_ urls: [URL]) {
        QuickLook.shared.show(urls)
    }

    // MARK: Archives

    static func zip(_ urls: [URL]) async -> URL? {
        guard let first = urls.first else { return nil }
        let outDir = Paths.outputDirectory(near: first)
        let name = urls.count == 1 ? "\(first.deletingPathExtension().lastPathComponent).zip" : "Archive.zip"
        let destination = Paths.uniqueURL(in: outDir, name: name)
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL })
        let status: Int32
        if urls.count == 1 {
            status = await run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, destination.path])
        } else if parents.count == 1, let parent = parents.first {
            status = await run("/usr/bin/zip", ["-r", "-y", "-q", destination.path] + urls.map(\.lastPathComponent),
                               cwd: parent)
        } else {
            // Files from different folders: stage them together first.
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            for url in urls {
                try? FileManager.default.copyItem(at: url, to: Paths.uniqueURL(in: staging, name: url.lastPathComponent))
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
            status = await run("/usr/bin/zip", ["-r", "-y", "-q", destination.path] + names, cwd: staging)
            try? FileManager.default.removeItem(at: staging)
        }
        return status == 0 ? destination : nil
    }

    static func unzip(_ url: URL) async -> URL? {
        let outDir = Paths.outputDirectory(near: url)
        let destination = Paths.uniqueURL(in: outDir, name: url.deletingPathExtension().lastPathComponent)
        let status = await run("/usr/bin/ditto", ["-x", "-k", url.path, destination.path])
        guard status == 0 else { return nil }
        // If the archive held a single folder, return that folder instead of the wrapper.
        let contents = (try? FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX" }) ?? []
        if contents.count == 1, let only = contents.first {
            let target = Paths.uniqueURL(in: outDir, name: only.lastPathComponent)
            if (try? FileManager.default.moveItem(at: only, to: target)) != nil {
                try? FileManager.default.removeItem(at: destination)
                return target
            }
        }
        return destination
    }

    // MARK: Images

    static func isImage(_ url: URL) -> Bool {
        (UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false)
    }

    static func isVideo(_ url: URL) -> Bool {
        (UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false)
    }

    static func isPDF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }
    static func isZip(_ url: URL) -> Bool { url.pathExtension.lowercased() == "zip" }

    static func convertImage(_ url: URL, to type: UTType, quality: Double = 0.9, suffix: String = "") -> URL? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              var ext = type.preferredFilenameExtension else { return nil }
        if type == .jpeg { ext = "jpg" }
        let name = url.deletingPathExtension().lastPathComponent + suffix + "." + ext
        let destinationURL = Paths.uniqueURL(in: Paths.outputDirectory(near: url), name: name)
        guard let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, type.identifier as CFString, 1, nil) else {
            return nil
        }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let original = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let orientation = original[kCGImagePropertyOrientation] {
            properties[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? destinationURL : nil
    }

    static func compressImage(_ url: URL) -> URL? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Downscale anything huge, then re-encode as JPEG.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let name = url.deletingPathExtension().lastPathComponent + " (compressed).jpg"
        let destinationURL = Paths.uniqueURL(in: Paths.outputDirectory(near: url), name: name)
        guard let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? destinationURL : nil
    }

    static func compressVideo(_ url: URL) async -> URL? {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1920x1080) else { return nil }
        let name = url.deletingPathExtension().lastPathComponent + " (compressed).mp4"
        let destination = Paths.uniqueURL(in: Paths.outputDirectory(near: url), name: name)
        session.outputURL = destination
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        HUDCenter.shared.message("Compressing video…", symbol: "film", duration: 3)
        let box = UncheckedBox(session)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            box.value.exportAsynchronously { continuation.resume() }
        }
        return session.status == .completed ? destination : nil
    }

    static func removeBackground(_ url: URL) async -> URL? {
        let destinationURL = Paths.uniqueURL(
            in: Paths.outputDirectory(near: url),
            name: url.deletingPathExtension().lastPathComponent + " (no background).png")
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage)
            do {
                try handler.perform([request])
                guard let result = request.results?.first else { return false }
                let buffer = try result.generateMaskedImage(
                    ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
                let ciImage = CIImage(cvPixelBuffer: buffer)
                guard let output = CIContext().createCGImage(ciImage, from: ciImage.extent),
                      let destination = CGImageDestinationCreateWithURL(
                        destinationURL as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
                CGImageDestinationAddImage(destination, output, nil)
                return CGImageDestinationFinalize(destination)
            } catch {
                return false
            }
        }.value
        return ok ? destinationURL : nil
    }

    // MARK: Text recognition

    nonisolated static func recognizeText(in image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    nonisolated static func extractText(from url: URL) -> String {
        if url.pathExtension.lowercased() == "pdf", let document = PDFDocument(url: url) {
            if let string = document.string, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return string
            }
            var parts: [String] = []
            for index in 0..<min(document.pageCount, 30) {
                guard let page = document.page(at: index) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                let scale = 2000 / max(bounds.width, bounds.height)
                let thumb = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
                if let cg = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    parts.append(recognizeText(in: cg))
                }
            }
            return parts.joined(separator: "\n\n")
        }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return recognizeText(in: image)
        }
        if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        return ""
    }

    static func copyText(from urls: [URL]) async {
        HUDCenter.shared.message("Reading text…", symbol: "text.viewfinder", duration: 5)
        let text = await Task.detached(priority: .userInitiated) {
            urls.map { FileActions.extractText(from: $0) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        }.value
        if text.isEmpty {
            HUDCenter.shared.message("No text found", symbol: "text.viewfinder")
        } else {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            HUDCenter.shared.message("Text copied", symbol: "text.viewfinder")
        }
    }

    // MARK: PDF

    static func mergeIntoPDF(_ urls: [URL]) -> URL? {
        guard let first = urls.first else { return nil }
        let document = PDFDocument()
        for url in urls {
            if isPDF(url), let pdf = PDFDocument(url: url) {
                for index in 0..<pdf.pageCount {
                    if let page = pdf.page(at: index) { document.insert(page, at: document.pageCount) }
                }
            } else if let image = NSImage(contentsOf: url), let page = PDFPage(image: image) {
                document.insert(page, at: document.pageCount)
            }
        }
        guard document.pageCount > 0 else { return nil }
        let destination = Paths.uniqueURL(in: Paths.outputDirectory(near: first), name: "Combined.pdf")
        return document.write(to: destination) ? destination : nil
    }

    // MARK: File management

    static func rename(_ url: URL) -> URL? {
        let alert = NSAlert()
        alert.messageText = "Rename"
        alert.informativeText = "Enter a new name for “\(url.lastPathComponent)”."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = url.lastPathComponent
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        DispatchQueue.main.async {
            // Select the name without its extension, like Finder does.
            let base = (url.lastPathComponent as NSString).deletingPathExtension as NSString
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: base.length)
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != url.lastPathComponent, !newName.contains("/") else { return nil }
        let destination = url.deletingLastPathComponent().appendingPathComponent(newName)
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        } catch {
            showError(error)
            return nil
        }
    }

    static func transfer(_ urls: [URL], move: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = move ? "Move Here" : "Copy Here"
        panel.message = move ? "Choose where to move the files" : "Choose where to copy the files"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return [] }
        var results: [URL] = []
        for url in urls {
            let destination = Paths.uniqueURL(in: folder, name: url.lastPathComponent)
            do {
                if move {
                    try FileManager.default.moveItem(at: url, to: destination)
                } else {
                    try FileManager.default.copyItem(at: url, to: destination)
                }
                results.append(destination)
            } catch {
                showError(error)
            }
        }
        return results
    }

    static func showError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        NSAlert(error: error).runModal()
    }

    // MARK: Helpers

    static func run(_ launchPath: String, _ arguments: [String], cwd: URL? = nil) async -> Int32 {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launchPath)
            process.arguments = arguments
            if let cwd { process.currentDirectoryURL = cwd }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: -1)
            }
        }
    }
}

/// Wraps a non-Sendable value we know is only touched safely.
final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
