import AppKit
import ApplicationServices

/// Looks songs up in YouTube Music itself, the way its own player does, for when YouTube Music
/// is what's playing. Its lyrics come from LyricFind or Musixmatch. Timed lines come only
/// through the requests YouTube Music's Android app makes; otherwise there's plain text.
///
/// These requests aren't a published API: YouTube can change them at any time, and an answer
/// that can't be read counts as no lyrics, so LRCLIB is asked instead. Only the song's title
/// and artist, or the ID of the video the YouTube Music page is playing, are sent.
struct YouTubeMusicLyrics {
    var session: URLSession = .shared
    var base = URL(string: "https://music.youtube.com/youtubei/v1/")!

    /// A song in YouTube Music: what a video is, and where its lyrics are.
    struct Track: Equatable {
        var videoID: String
        var title: String
        var artists: [String]
        var duration: Double?
        var lyricsID: String?
    }

    /// The song's lyrics in YouTube Music: timed lines when it has them, else plain text, else
    /// none. `videoID` is the video YouTube Music's page is playing, used when it's the song.
    func fetch(_ song: LyricsClient.Song, videoID: String? = nil) async throws -> LyricsRecord {
        let none = LyricsRecord(synced: [], plain: "", fetched: Date(), source: "YouTube Music")
        var lyricsID: String?
        // The page's own video when it's this song (and not the one before, as the page moves on).
        if let videoID, let track = try await watch(videoID), Self.isSame(track, as: song) {
            guard let id = track.lyricsID else { return none }
            lyricsID = id
        } else if let best = try await search(song).first {
            lyricsID = try await watch(best.videoID)?.lyricsID
        }
        guard let lyricsID else { return none }
        if let timed = try await timedLyrics(lyricsID) { return timed }
        return try await plainLyrics(lyricsID) ?? none
    }

    // MARK: Requests

    /// YouTube Music's search for songs, best match first: the same title, and the same length
    /// when it's known. Songs that don't match aren't returned.
    func search(_ song: LyricsClient.Song) async throws -> [Track] {
        let cleaned = LyricsClient.clean(song)
        let query = [cleaned.title, cleaned.artist].filter { !$0.isEmpty }.joined(separator: " ")
        // "params" picks the Songs results, as the Songs chip on YouTube Music's search does.
        guard let answer = try await post("search", ["query": query, "params": "EgWKAQIIAWoMEA4QChADEAQQCRAF"]) else { return [] }
        let tracks = Self.all("musicResponsiveListItemRenderer", in: answer).compactMap { Self.track(fromListItem: $0) }
        let artist = Self.simplified(cleaned.artist)
        return tracks
            .filter { Self.isSame($0, as: song) }
            // Ties go to the song by the same artist, then to YouTube Music's own order.
            .enumerated()
            .sorted { a, b in
                let byA = a.element.artists.contains { Self.simplified($0) == artist }
                let byB = b.element.artists.contains { Self.simplified($0) == artist }
                return byA != byB ? byA : a.offset < b.offset
            }
            .map(\.element)
    }

    /// What a video is, from what YouTube Music's player asks for next: its title, artist and
    /// length, and the ID of its lyrics, if it has any.
    func watch(_ videoID: String) async throws -> Track? {
        guard let answer = try await post("next", ["videoId": videoID, "isAudioOnly": true]) else { return nil }
        let items = Self.all("playlistPanelVideoRenderer", in: answer).compactMap { $0 as? [String: Any] }
        guard let item = items.first(where: { $0["videoId"] as? String == videoID && $0["selected"] as? Bool == true })
                ?? items.first(where: { $0["videoId"] as? String == videoID }) else { return nil }
        let lyricsID = Self.all("browseId", in: answer).compactMap { $0 as? String }.first { $0.hasPrefix("MPLYt") }
        return Track(videoID: videoID, title: Self.text(item["title"]),
                     artists: Self.runs(item["shortBylineText"]).filter { $0.trimmingCharacters(in: .whitespaces).count > 1 },
                     duration: Self.seconds(Self.text(item["lengthText"])), lyricsID: lyricsID)
    }

    /// Timed lines, which YouTube Music sends only to its Android app.
    func timedLyrics(_ lyricsID: String) async throws -> LyricsRecord? {
        guard let answer = try await post("browse", ["browseId": lyricsID], android: true),
              let data = Self.all("timedLyricsData", in: answer).first as? [[String: Any]] else { return nil }
        let lines = data.compactMap { line -> LyricLine? in
            guard let cue = line["cueRange"] as? [String: Any] else { return nil }
            let start = (cue["startTimeMilliseconds"] as? String).flatMap(Double.init)
                ?? (cue["startTimeMilliseconds"] as? NSNumber)?.doubleValue
            guard let start else { return nil }
            return LyricLine(time: start / 1000, text: ((line["lyricLine"] as? String) ?? "").trimmingCharacters(in: .whitespaces))
        }.sorted { $0.time < $1.time }
        guard !lines.isEmpty else { return nil }
        return LyricsRecord(synced: lines, plain: lines.map(\.text).joined(separator: "\n"), fetched: Date(),
                            source: Self.source(Self.all("sourceMessage", in: answer).first as? String))
    }

    /// The lyrics as plain text, as YouTube Music's web player shows them.
    func plainLyrics(_ lyricsID: String) async throws -> LyricsRecord? {
        guard let answer = try await post("browse", ["browseId": lyricsID]),
              let shelf = Self.all("musicDescriptionShelfRenderer", in: answer).first as? [String: Any] else { return nil }
        let text = Self.runs(shelf["description"]).joined()
        guard !text.isEmpty else { return nil }
        return LyricsRecord(synced: [], plain: text, fetched: Date(), source: Self.source(Self.runs(shelf["footer"]).joined()))
    }

    private static let androidAgent = "com.google.android.apps.youtube.music/7.21.50 (Linux; U; Android 11) gzip"
    private static let webAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private func post(_ endpoint: String, _ body: [String: Any], android: Bool = false) async throws -> [String: Any]? {
        var request = URLRequest(url: base.appendingPathComponent(endpoint).appending(queryItems: [URLQueryItem(name: "prettyPrint", value: "false")]),
                                 timeoutInterval: 10)
        request.httpMethod = "POST"
        var body = body
        // Lyrics are licensed country by country: asked for where the Mac is.
        let region = Locale.current.region?.identifier ?? "US"
        body["context"] = ["client": android
            ? ["clientName": "ANDROID_MUSIC", "clientVersion": "7.21.50", "androidSdkVersion": 30, "hl": "en", "gl": region]
            : ["clientName": "WEB_REMIX", "clientVersion": Self.webVersion, "hl": "en", "gl": region]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(android ? Self.androidAgent : Self.webAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// YouTube Music's web player's version is the day it was built: today's will do.
    private static var webVersion: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd"
        return "1.\(format.string(from: Date())).01.00"
    }

    // MARK: Reading answers

    /// A song in the search results: its video, title, artists and length.
    static func track(fromListItem item: Any) -> Track? {
        guard let item = item as? [String: Any],
              let videoID = (item["playlistItemData"] as? [String: Any])?["videoId"] as? String
                ?? (all("watchEndpoint", in: item).first as? [String: Any])?["videoId"] as? String,
              let columns = item["flexColumns"] as? [[String: Any]], !columns.isEmpty else { return nil }
        let texts = columns.map { runs(($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"]) }
        let details = texts.count > 1 ? texts[1] : []
        // "Artist • Album • 3:45", or "Song • Artist • Album • 3:45" in the top result.
        let parts = details.filter { $0 != " • " && $0 != " & " && $0 != ", " }
        let duration = parts.compactMap(seconds).last
        let artists = parts.filter { seconds($0) == nil && $0 != "Song" }.prefix(1).map { $0 }
        return Track(videoID: videoID, title: texts[0].joined(), artists: artists, duration: duration)
    }

    /// Whether a YouTube Music song is the one playing: the same title, and the same length
    /// to within a few seconds when both are known.
    static func isSame(_ track: Track, as song: LyricsClient.Song) -> Bool {
        let titles = [song.title, LyricsClient.clean(song).title]
        guard titles.contains(where: { sameTitle($0, track.title) }) else { return false }
        if song.duration > 0, let length = track.duration { return abs(length - song.duration) <= 3 }
        return true
    }

    static func sameTitle(_ a: String, _ b: String) -> Bool {
        let x = simplified(a), y = simplified(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return x == y || x.hasPrefix(y) || y.hasPrefix(x)
    }

    /// Letters and digits only, without accents or what's in brackets: "Café (Live)" is "cafe".
    static func simplified(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// "3:45" or "1:02:03" in seconds.
    static func seconds(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        return parts.reduce(0) { $0 * 60 + Double($1)! }
    }

    /// "Source: Musixmatch" as "YouTube Music · Musixmatch".
    static func source(_ message: String?) -> String {
        let name = (message ?? "").replacingOccurrences(of: "Source:", with: "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "YouTube Music" : "YouTube Music · \(name)"
    }

    /// Every value under `key`, at any depth.
    static func all(_ key: String, in object: Any) -> [Any] {
        var found: [Any] = []
        func walk(_ value: Any) {
            if let dictionary = value as? [String: Any] {
                for (name, inner) in dictionary {
                    if name == key { found.append(inner) }
                    walk(inner)
                }
            } else if let list = value as? [Any] {
                list.forEach(walk)
            }
        }
        walk(object)
        return found
    }

    /// The pieces of a YouTube text ({"runs": [{"text": …}]}).
    static func runs(_ object: Any?) -> [String] {
        ((object as? [String: Any])?["runs"] as? [[String: Any]])?.compactMap { $0["text"] as? String } ?? []
    }

    static func text(_ object: Any?) -> String { runs(object).joined() }
}

/// The video YouTube Music's page is playing, read from its address, in a web app made from
/// YouTube Music or a Safari window showing it. Needs Accessibility; nil without it.
@MainActor
enum YouTubeMusicPage {
    static func videoID(bundleID: String) -> String? {
        guard !bundleID.isEmpty, AXIsProcessTrusted() else { return nil }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
            for window in AXHelpers.windows(pid: app.processIdentifier) {
                if let url = pageURL(in: window, depth: 0), let id = videoID(from: url) { return id }
            }
        }
        return nil
    }

    /// The "v" of music.youtube.com/watch?v=….
    static func videoID(from url: URL) -> String? {
        guard url.host == "music.youtube.com" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func pageURL(in element: AXUIElement, depth: Int) -> URL? {
        if AXHelpers.attribute(element, kAXRoleAttribute) as? String == "AXWebArea" {
            return AXHelpers.attribute(element, kAXURLAttribute) as? URL
        }
        guard depth < 8 else { return nil }
        for child in AXHelpers.children(element) {
            if let url = pageURL(in: child, depth: depth + 1) { return url }
        }
        return nil
    }
}
