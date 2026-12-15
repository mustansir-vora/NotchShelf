import Combine
import CryptoKit
import SwiftUI

/// One timed line of a song.
struct LyricLine: Equatable, Codable {
    var time: Double
    var text: String
}

/// Parses LRC, the "[mm:ss.xx] words" format synced lyrics come in.
enum LRCParser {
    static func parse(_ lrc: String) -> [LyricLine] {
        var offset = 0.0
        var lines: [LyricLine] = []
        let stamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
        for raw in lrc.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("[") else { continue }
            if let value = tag("offset", in: line), let ms = Double(value) {
                offset = ms / 1000  // Positive offsets make lines appear sooner.
                continue
            }
            let range = NSRange(line.startIndex..., in: line)
            let matches = stamp.matches(in: line, range: range)
            guard !matches.isEmpty else { continue }
            // A line can carry several stamps when the same words repeat.
            let end = matches.last!.range.upperBound
            let text = String(line[line.index(line.startIndex, offsetBy: end)...]).trimmingCharacters(in: .whitespaces)
            for match in matches {
                guard let minutes = Double((line as NSString).substring(with: match.range(at: 1))) else { continue }
                let secondsText = (line as NSString).substring(with: match.range(at: 2)).replacingOccurrences(of: ":", with: ".")
                guard let seconds = Double(secondsText) else { continue }
                lines.append(LyricLine(time: max(0, minutes * 60 + seconds - offset), text: text))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }

    private static func tag(_ name: String, in line: String) -> String? {
        let prefix = "[\(name):"
        guard line.lowercased().hasPrefix(prefix), line.hasSuffix("]") else { return nil }
        return String(line.dropFirst(prefix.count).dropLast()).trimmingCharacters(in: .whitespaces)
    }

    /// The line playing at `position`, or nil before the first one.
    static func index(in lines: [LyricLine], at position: Double) -> Int? {
        var low = 0, high = lines.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= position {
                found = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return found
    }
}

/// What's known about a song's lyrics, as cached on disk.
struct LyricsRecord: Codable, Equatable {
    var synced: [LyricLine]
    var plain: String
    var fetched: Date
    /// Where the words came from: "LRCLIB", or "YouTube Music · Musixmatch".
    var source: String? = nil
    var found: Bool { !synced.isEmpty || !plain.isEmpty }
}

/// Looks songs up on LRCLIB (lrclib.net), a free, open lyrics database. Only the song's
/// title, artist, album and length are sent.
struct LyricsClient {
    var session: URLSession = .shared
    var base = URL(string: "https://lrclib.net/api/")!

    struct Song: Equatable {
        var title: String
        var artist: String
        var album: String
        var duration: Double
        /// The app playing it, so YouTube Music's own lyrics can be used when it's YouTube Music.
        var player = ""

        var key: String { "\(title)|\(artist)|\(Int(duration.rounded()))".lowercased() }
    }

    private struct Entry: Decodable {
        var duration: Double?
        var syncedLyrics: String?
        var plainLyrics: String?
        var instrumental: Bool?
    }

    func fetch(_ song: Song) async throws -> LyricsRecord {
        let cleaned = Self.clean(song)
        var attempts: [[URLQueryItem]] = []
        var exact = [URLQueryItem(name: "track_name", value: song.title), URLQueryItem(name: "artist_name", value: song.artist)]
        if !song.album.isEmpty { exact.append(URLQueryItem(name: "album_name", value: song.album)) }
        if song.duration > 0 { exact.append(URLQueryItem(name: "duration", value: String(Int(song.duration.rounded())))) }
        attempts.append(exact)
        if cleaned != song {
            var tidy = [URLQueryItem(name: "track_name", value: cleaned.title), URLQueryItem(name: "artist_name", value: cleaned.artist)]
            if song.duration > 0 { tidy.append(URLQueryItem(name: "duration", value: String(Int(song.duration.rounded())))) }
            attempts.append(tidy)
        }
        for query in attempts {
            if let entry = try await get("get", query), let record = Self.record(from: entry) { return record }
        }
        // Last try: search, and take the closest length that has synced words.
        let search = [URLQueryItem(name: "track_name", value: cleaned.title), URLQueryItem(name: "artist_name", value: cleaned.artist)]
        let results: [Entry] = try await getList("search", search)
        let ranked = results
            .filter { entry in song.duration <= 0 || entry.duration.map { abs($0 - song.duration) <= 4 } ?? false }
            .sorted { ($0.syncedLyrics?.isEmpty == false ? 0 : 1) < ($1.syncedLyrics?.isEmpty == false ? 0 : 1) }
        if let best = ranked.first, let record = Self.record(from: best) { return record }
        return LyricsRecord(synced: [], plain: "", fetched: Date())
    }

    private static func record(from entry: Entry) -> LyricsRecord? {
        let synced = LRCParser.parse(entry.syncedLyrics ?? "")
        let plain = entry.plainLyrics ?? ""
        guard !synced.isEmpty || !plain.isEmpty else { return nil }
        return LyricsRecord(synced: synced, plain: plain, fetched: Date(), source: "LRCLIB")
    }

    private func request(_ path: String, _ query: [URLQueryItem]) -> URLRequest {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query
        var request = URLRequest(url: components.url!, timeoutInterval: 10)
        request.setValue("NotchShelf (https://github.com/mustansir-vora/NotchShelf)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func get(_ path: String, _ query: [URLQueryItem]) async throws -> Entry? {
        let (data, response) = try await session.data(for: request(path, query))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    private func getList(_ path: String, _ query: [URLQueryItem]) async throws -> [Entry] {
        let (data, response) = try await session.data(for: request(path, query))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    /// Web players report titles like "Song (Official Video)" and artists like
    /// "Band - Topic". This strips that down to what a lyrics database lists.
    static func clean(_ song: Song) -> Song {
        var title = song.title
        let noise = #"\s*[\(\[](official|lyric|lyrics|audio|video|music video|visualizer|hd|4k|remaster(ed)?( \d{4})?|explicit)[^\)\]]*[\)\]]"#
        title = title.replacingOccurrences(of: noise, with: "", options: [.regularExpression, .caseInsensitive])
        var artist = song.artist.replacingOccurrences(of: #"\s*-\s*Topic$"#, with: "", options: .regularExpression)
        // "Artist - Song" titles from video sites.
        if let dash = title.range(of: " - "), artist.isEmpty || title.lowercased().hasPrefix(artist.lowercased()) {
            if artist.isEmpty { artist = String(title[..<dash.lowerBound]) }
            title = String(title[dash.upperBound...])
        }
        for separator in [" feat. ", " ft. ", " featuring ", ", ", " & ", " x "] {
            if let range = artist.range(of: separator, options: .caseInsensitive) {
                artist = String(artist[..<range.lowerBound])
            }
        }
        var cleaned = song
        cleaned.title = title.trimmingCharacters(in: .whitespaces)
        cleaned.artist = artist.trimmingCharacters(in: .whitespaces)
        return cleaned
    }
}

/// Keeps lyrics answers on disk so a song is looked up once. "Not found" answers are kept
/// for three days, then asked again.
struct LyricsCache {
    var folder: URL = Paths.ensure(Paths.support.appendingPathComponent("Lyrics", isDirectory: true))

    private func url(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent("\(digest).json")
    }

    func load(_ key: String) -> LyricsRecord? {
        guard let data = try? Data(contentsOf: url(for: key)),
              let record = try? JSONDecoder().decode(LyricsRecord.self, from: data) else { return nil }
        if !record.found && Date().timeIntervalSince(record.fetched) > 3 * 86_400 { return nil }
        return record
    }

    func save(_ record: LyricsRecord, for key: String) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        try? data.write(to: url(for: key), options: .atomic)
    }
}

/// Synced lyrics for whatever is playing, shown on Home under the song. With YouTube Music
/// playing, YouTube Music's own lyrics come first; LRCLIB has the rest.
@MainActor
final class LyricsTool: NotchTool {
    enum Status: Equatable { case idle, loading, synced, plainOnly, notFound, offline }

    @Published private(set) var status: Status = .idle
    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var song: LyricsClient.Song?
    /// Where the words showing came from.
    @Published private(set) var source: String?
    var client = LyricsClient()
    var youTubeMusic = YouTubeMusicLyrics()
    /// Whether a player is YouTube Music, and the video its page is playing: replaceable in tests.
    var isYouTubeMusic: (String) -> Bool = { MusicApps.isYouTubeMusic(bundleID: $0) }
    var pageVideo: @MainActor (String) -> String? = { YouTubeMusicPage.videoID(bundleID: $0) }
    var cache = LyricsCache()
    private var subscription: AnyCancellable?
    private var fetchTask: Task<Void, Never>?

    init() {
        super.init(id: "lyrics", title: "Synced lyrics", symbol: "quote.bubble.fill",
                   summary: "Shows the words of the song in time on Home. With YouTube Music playing, they come from YouTube Music itself; otherwise only the song's title, artist and length are sent to the free LRCLIB database.")
    }

    override func start() {
        super.start()
        subscription = AppModel.shared.media.$info
            .map { info -> LyricsClient.Song? in
                guard let info, !info.title.isEmpty else { return nil }
                return LyricsClient.Song(title: info.title, artist: info.artist, album: info.album, duration: info.duration,
                                         player: info.bundleID)
            }
            .removeDuplicates { $0?.key == $1?.key }
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] song in
                MainActor.assumeIsolated { self?.load(song) }
            }
    }

    override func stop() {
        subscription = nil
        fetchTask?.cancel()
        lines = []
        status = .idle
        song = nil
        source = nil
        super.stop()
    }

    func load(_ song: LyricsClient.Song?) {
        fetchTask?.cancel()
        self.song = song
        lines = []
        source = nil
        guard let song else {
            status = .idle
            return
        }
        // YouTube Music playing: its own lyrics, for the video its page shows when it's this song.
        let video = AppSettings.shared.lyricsFromYouTubeMusic && !song.player.isEmpty ? pageVideo(song.player) : nil
        let fromYouTube = AppSettings.shared.lyricsFromYouTubeMusic && !song.player.isEmpty
            && (video != nil || isYouTubeMusic(song.player))
        let key = fromYouTube ? "youtube-music|" + song.key : song.key
        if let cached = cache.load(key) {
            apply(cached)
            return
        }
        status = .loading
        fetchTask = Task {
            do {
                let (record, keep) = fromYouTube ? try await fetchFromYouTubeMusic(song, videoID: video) : (try await client.fetch(song), true)
                guard !Task.isCancelled, self.song?.key == song.key else { return }
                if keep { cache.save(record, for: key) }
                apply(record)
            } catch {
                guard !Task.isCancelled else { return }
                status = .offline
            }
        }
    }

    /// YouTube Music's timed lines; without them, LRCLIB's; else whatever plain words either has.
    /// An answer is kept only if YouTube Music could be asked: a slip of the network there
    /// shouldn't leave LRCLIB's "not found" cached for days.
    private func fetchFromYouTubeMusic(_ song: LyricsClient.Song, videoID: String?) async throws -> (LyricsRecord, Bool) {
        var youTube: LyricsRecord?
        var asked = true
        do { youTube = try await youTubeMusic.fetch(song, videoID: videoID) } catch { asked = false }
        if let youTube, !youTube.synced.isEmpty { return (youTube, true) }
        let open: LyricsRecord
        do { open = try await client.fetch(song) } catch {
            // Neither answered: offline, unless YouTube Music at least had plain words.
            if let youTube { return (youTube, asked) }
            throw error
        }
        if !open.synced.isEmpty { return (open, asked) }
        if let youTube, youTube.found { return (youTube, asked) }
        return (open, asked)
    }

    private func apply(_ record: LyricsRecord) {
        lines = record.synced
        source = record.found ? record.source : nil
        status = !record.synced.isEmpty ? .synced : !record.plain.isEmpty ? .plainOnly : .notFound
    }

    override func makeSettings() -> AnyView? { AnyView(LyricsSettings()) }

    /// The line playing now, and the one after it.
    func currentLines(at position: Double) -> (current: LyricLine?, next: LyricLine?, index: Int?) {
        // Show each line a moment early so it's there as the singer starts it.
        let index = LRCParser.index(in: lines, at: position + 0.25)
        let current = index.map { lines[$0] }
        let next = lines.indices.contains((index ?? -1) + 1) ? lines[(index ?? -1) + 1] : nil
        return (current, next, index)
    }

}

// MARK: - Views

private struct LyricsSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Toggle(isOn: $settings.lyricsFromYouTubeMusic) {
            Text("Use YouTube Music's own lyrics while it's playing")
            Text("The lyrics YouTube Music shows, from LyricFind or Musixmatch, in time where it has them. The song's title and artist, or the video YouTube Music's page is playing, go to YouTube. These requests aren't a published YouTube API, so they may stop working; LRCLIB is used whenever YouTube Music has no timed words.")
        }
    }
}

/// The current line and the next one, sliding up as the song moves on.
struct LyricsLines: View {
    @ObservedObject var tool: LyricsTool
    @ObservedObject var media: MediaController
    var size: CGFloat = 12

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: !(media.info?.isPlaying ?? false))) { context in
            let position = media.info?.position(at: context.date) ?? 0
            let lines = tool.currentLines(at: position)
            VStack(alignment: .leading, spacing: 2) {
                Text(display(lines.current))
                    .font(.system(size: size, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .id("now-\(lines.index ?? -1)")
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .move(edge: .top).combined(with: .opacity)))
                Text(lines.next.map(display) ?? " ")
                    .font(.system(size: size - 1.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1)
                    .id("next-\(lines.index ?? -1)")
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: lines.index)
        }
    }

    private func display(_ line: LyricLine?) -> String {
        guard let line else { return "♪" }
        return line.text.isEmpty ? "♪" : line.text
    }
}
