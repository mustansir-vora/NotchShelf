import Foundation

enum Paths {
    static let appName = "NotchShelf"

    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ensure(base.appendingPathComponent(appName, isDirectory: true))
    }

    /// Holds files the app creates itself: dropped text snippets, images from browsers, etc.
    static var stash: URL { ensure(support.appendingPathComponent("Stash", isDirectory: true)) }

    /// Images captured by the clipboard manager.
    static var clips: URL { ensure(support.appendingPathComponent("Clips", isDirectory: true)) }

    static var shelfFile: URL { support.appendingPathComponent("shelf.json") }
    static var clipboardFile: URL { support.appendingPathComponent("clipboard.json") }

    @discardableResult
    static func ensure(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Returns a URL in `directory` named `name`, adding " 2", " 3"… if that name is taken.
    static func uniqueURL(in directory: URL, name: String) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(name)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var index = 2
        repeat {
            let next = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            candidate = directory.appendingPathComponent(next)
            index += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }

    /// Where to write a file derived from `source` (converted image, zip…): next to it if
    /// that folder is writable, otherwise in the stash.
    static func outputDirectory(near source: URL) -> URL {
        let dir = source.deletingLastPathComponent()
        return FileManager.default.isWritableFile(atPath: dir.path) ? dir : stash
    }

    static func timestampName(prefix: String, ext: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(prefix) \(f.string(from: Date())).\(ext)"
    }
}
