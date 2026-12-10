import AppKit
import QuickLookThumbnailing
import SwiftUI

/// Caches Quick Look thumbnails for shelf items, falling back to Finder icons.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, NSImage>()
    private var pending: [String: [(NSImage) -> Void]] = [:]

    func cached(for url: URL, size: CGFloat) -> NSImage? {
        cache.object(forKey: key(url, size))
    }

    func icon(for url: URL) -> NSImage {
        NSWorkspace.shared.icon(forFile: url.path)
    }

    func load(for url: URL, size: CGFloat, completion: @escaping (NSImage) -> Void) {
        let k = key(url, size)
        if let image = cache.object(forKey: k) {
            completion(image)
            return
        }
        if pending[k as String] != nil {
            pending[k as String]?.append(completion)
            return
        }
        pending[k as String] = [completion]
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .all)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            let image = representation?.nsImage
            DispatchQueue.main.async {
                let result = image ?? NSWorkspace.shared.icon(forFile: url.path)
                self.cache.setObject(result, forKey: k)
                let callbacks = self.pending.removeValue(forKey: k as String) ?? []
                callbacks.forEach { $0(result) }
            }
        }
    }

    func invalidate(_ url: URL) {
        for size in [32, 44, 56, 64, 128] as [CGFloat] {
            cache.removeObject(forKey: key(url, size))
        }
    }

    private func key(_ url: URL, _ size: CGFloat) -> NSString {
        "\(url.path)#\(Int(size))" as NSString
    }
}

/// SwiftUI view showing a file's thumbnail.
struct FileThumbnail: View {
    let url: URL
    var size: CGFloat = 56
    @LocalState private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(nsImage: Thumbnails.shared.icon(for: url))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            if let cached = Thumbnails.shared.cached(for: url, size: size) {
                image = cached
                return
            }
            Thumbnails.shared.load(for: url, size: size) { image = $0 }
        }
    }
}
