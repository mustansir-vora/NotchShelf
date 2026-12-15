import AppKit

/// A music player installed on this Mac, which Home's "Open" button can launch.
struct MusicApp: Identifiable, Equatable {
    let bundleID: String
    let name: String
    let url: URL
    var id: String { bundleID }
    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }
}

/// Finds the music players installed on this Mac. YouTube Music comes first, whether it's a
/// native desktop app or a web app made from music.youtube.com (Safari's Add to Dock, or
/// Install in Chrome, Edge or Brave), then Spotify and the other common players.
enum MusicApps {
    /// Native YouTube Music desktop apps: Pear Desktop (formerly th-ch/youtube-music, which
    /// kept its bundle ID) and Kaset.
    static let nativeYouTubeMusic = ["com.github.th-ch.youtube-music", "com.sertacozercan.Kaset"]
    /// App names that mean YouTube Music when the bundle ID isn't known (YTMDesktop, for one).
    static let youTubeMusicNames = ["YouTube Music", "YouTube Music Desktop App"]
    /// Other players, in the order Automatic prefers them.
    static let others = ["com.spotify.client", "com.apple.Music", "com.tidal.desktop",
                         "com.amazon.music", "com.deezer.deezer-desktop", "com.apple.podcasts"]

    /// Folders that hold web apps and app shims, besides /Applications.
    private static var searchFolders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        return [URL(fileURLWithPath: "/Applications"), home] + [
            "Chrome Apps.localized", "Edge Apps.localized", "Brave Browser Apps.localized", "Chromium Apps.localized",
        ].map { home.appendingPathComponent($0) }
    }

    /// Every installed player, YouTube Music first.
    static func installed() -> [MusicApp] {
        var found = youTubeMusicWebApps()
        for id in nativeYouTubeMusic + others {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
                  !found.contains(where: { $0.bundleID == id }) else { continue }
            found.append(MusicApp(bundleID: id, name: displayName(at: url), url: url))
        }
        // Native YouTube Music ahead of the web app, then the rest in the order above.
        return found.sorted { rank($0) < rank($1) }
    }

    /// The player the Open button launches: the one picked in Settings while it's installed,
    /// otherwise the first installed player (YouTube Music, Spotify, then Apple Music…).
    static func preferred(choice: String, among apps: [MusicApp]) -> MusicApp? {
        if !choice.isEmpty, let picked = apps.first(where: { $0.bundleID == choice }) { return picked }
        return apps.first
    }

    /// Whether the app with this bundle ID is YouTube Music: a native desktop app, a web app
    /// made from music.youtube.com, or an app with YouTube Music's name.
    @MainActor static func isYouTubeMusic(bundleID: String) -> Bool {
        if let known = youTubeMusicAnswers[bundleID] { return known }
        var answer = nativeYouTubeMusic.contains(bundleID)
        if !answer, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let plist = url.appendingPathComponent("Contents/Info.plist")
            let info = (try? Data(contentsOf: plist)).flatMap {
                try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
            }
            answer = info.map(isYouTubeMusicWebApp) == true || youTubeMusicNames.contains(url.deletingPathExtension().lastPathComponent)
        }
        youTubeMusicAnswers[bundleID] = answer
        return answer
    }

    @MainActor private static var youTubeMusicAnswers: [String: Bool] = [:]

    /// Whether an app's Info.plist describes a web app made from YouTube Music.
    static func isYouTubeMusicWebApp(_ info: [String: Any]) -> Bool {
        let manifest = info["Manifest"] as? [String: Any]
        let candidates = [manifest?["start_url"] as? String, manifest?["scope"] as? String,
                          info["CrAppModeShortcutURL"] as? String]
        return candidates.contains { $0.flatMap(URL.init(string:))?.host == "music.youtube.com" }
    }

    private static func youTubeMusicWebApps() -> [MusicApp] {
        let fm = FileManager.default
        var apps: [MusicApp] = []
        for folder in searchFolders {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for url in items where url.pathExtension == "app" {
                let plist = url.appendingPathComponent("Contents/Info.plist")
                guard let data = try? Data(contentsOf: plist),
                      let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let id = info["CFBundleIdentifier"] as? String,
                      nativeYouTubeMusic.contains(id) || isYouTubeMusicWebApp(info)
                          || youTubeMusicNames.contains(url.deletingPathExtension().lastPathComponent),
                      !apps.contains(where: { $0.bundleID == id }) else { continue }
                apps.append(MusicApp(bundleID: id, name: displayName(at: url), url: url))
            }
        }
        return apps
    }

    private static func rank(_ app: MusicApp) -> Int {
        if let index = nativeYouTubeMusic.firstIndex(of: app.bundleID) { return index }
        if let index = others.firstIndex(of: app.bundleID) { return 100 + index }
        return 50  // a YouTube Music web app
    }

    private static func displayName(at url: URL) -> String {
        FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}
