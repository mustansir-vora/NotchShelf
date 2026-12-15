import Combine
import SwiftUI

/// The notch's main screen: Now Playing on the left, calendar on the right. The split follows
/// playback: while a track plays, Now Playing gets three quarters and the calendar a compact
/// quarter; while paused they share the width equally; once the player is closed, Now Playing
/// shrinks to a quarter-width tile and the calendar gets three quarters.
struct HomeView: View {
    let model: AppModel
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var playback: SettledPlayback

    init(model: AppModel) {
        self.model = model
        _playback = StateObject(wrappedValue: SettledPlayback(media: model.media))
    }

    var body: some View {
        let both = settings.mediaEnabled && settings.showCalendar
        let phase = playback.phase
        GeometryReader { geo in
            let spacing: CGFloat = 12
            let shared = max(0, geo.size.width - spacing)
            let mediaWidth = HomeView.mediaShare(phase) * shared
            HStack(spacing: spacing) {
                if settings.mediaEnabled {
                    HomeMediaCard(media: model.media,
                                  compact: both && phase == .closed,
                                  artworkSize: both && phase == .paused ? 96 : 124)
                        .frame(width: both ? mediaWidth.rounded() : geo.size.width)
                }
                if settings.showCalendar {
                    CalendarCard(calendar: model.calendar, compact: both && phase == .playing)
                        .frame(width: both ? (shared - mediaWidth).rounded() : geo.size.width)
                }
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: phase)
    }

    /// Fraction of the shared width that Now Playing gets when both cards are shown.
    static func mediaShare(_ phase: MediaPhase) -> CGFloat {
        switch phase {
        case .playing: return 0.75
        case .paused: return 0.5
        case .closed: return 0.25
        }
    }
}

enum MediaPhase: Equatable {
    /// A track is playing.
    case playing
    /// A track is loaded but paused.
    case paused
    /// No player is reporting anything.
    case closed

    init(_ info: NowPlaying?) {
        guard let info else { self = .closed; return }
        self = info.isPlaying ? .playing : .paused
    }
}

/// The playback phase, for layout. Starting to play shows at once. Leaving "playing" waits
/// a moment, because players briefly report a pause (or nothing at all) between tracks and
/// the Home layout shouldn't jump on every skip. Paused and closed switch after a short beat.
@MainActor
final class SettledPlayback: ObservableObject {
    @Published private(set) var phase: MediaPhase
    private var latest: MediaPhase
    private var subscription: AnyCancellable?
    private var pending: DispatchWorkItem?
    let stopDelay: TimeInterval
    let switchDelay: TimeInterval

    init(media: MediaController, stopDelay: TimeInterval = 1.2, switchDelay: TimeInterval = 0.35) {
        self.stopDelay = stopDelay
        self.switchDelay = switchDelay
        let initial = MediaPhase(media.info)
        phase = initial
        latest = initial
        subscription = media.$info
            .map(MediaPhase.init)
            .removeDuplicates()
            .sink { [weak self] value in
                MainActor.assumeIsolated { self?.update(value) }
            }
    }

    func update(_ value: MediaPhase) {
        latest = value
        pending?.cancel()
        pending = nil
        guard value != phase else { return }
        if value == .playing {
            phase = .playing
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = nil
                self.phase = self.latest
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (phase == .playing ? stopDelay : switchDelay), execute: work)
    }
}

/// Rounded panel used for Home widgets.
struct WidgetCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
            // Keeps content that is fading out while a card resizes from spilling onto its neighbour.
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
    }
}

// MARK: - Now Playing

struct HomeMediaCard: View {
    @ObservedObject var media: MediaController
    @ObservedObject private var lyrics = ToolCenter.shared.lyrics
    /// The small tile shown once the player is closed, when the calendar has the room.
    var compact = false
    var artworkSize: CGFloat = 124

    var body: some View {
        WidgetCard {
            if compact {
                compactBody
                    .transition(HomeMediaCard.swap)
            } else if let info = media.info {
                HStack(spacing: 14) {
                    Button { media.openPlayerApp() } label: {
                        MediaArtwork(media: media, size: artworkSize, corner: artworkSize > 110 ? 14 : 12)
                            .shadow(color: media.accent.opacity(0.4), radius: 10, y: 3)
                            .overlay(alignment: .bottomTrailing) {
                                if let icon = media.appIcon, media.artwork != nil {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 24, height: 24)
                                        .offset(x: 4, y: 4)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help("Open player")

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .top, spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(info.title.isEmpty ? "Unknown title" : info.title)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text([info.artist, info.album].filter { !$0.isEmpty }.joined(separator: " — "))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            AudioBars(playing: info.isPlaying, color: media.accent)
                        }
                        if lyrics.isRunning && lyrics.status == .synced {
                            LyricsLines(tool: lyrics, media: media)
                                .help(lyrics.source.map { "Lyrics from \($0)" } ?? "")
                                .padding(.top, 6)
                                .transition(.opacity)
                        }
                        Spacer(minLength: 2)
                        ProgressScrubber(media: media)
                        HStack(spacing: 18) {
                            Spacer()
                            TransportButton(symbol: "backward.fill", size: 15) { media.previous() }
                            TransportButton(symbol: info.isPlaying ? "pause.fill" : "play.fill", size: 22) {
                                media.togglePlayPause()
                            }
                            TransportButton(symbol: "forward.fill", size: 15) { media.next() }
                            Spacer()
                        }
                    }
                }
                .transition(HomeMediaCard.swap)
            } else {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(LinearGradient(colors: [.pink.opacity(0.8), .purple.opacity(0.8)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                        Image(systemName: "music.note")
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 96, height: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(media.available ? "Nothing playing" : "Now Playing unavailable")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                        Text(media.available ? "Play something in \(media.player?.name ?? "Music"), or in your browser."
                                             : "macOS didn't let the media helper start.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        OpenPlayerButton(media: media)
                    }
                    Spacer(minLength: 0)
                }
                .transition(HomeMediaCard.swap)
            }
        }
    }

    /// The tile and the full card swap with a quick fade, well inside the resize, so the
    /// outgoing layout doesn't linger while the card changes width.
    static let swap = AnyTransition.opacity.animation(.easeOut(duration: 0.15))

    // MARK: Compact tile

    @ViewBuilder
    private var compactBody: some View {
        if let info = media.info {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    Button { media.openPlayerApp() } label: {
                        MediaArtwork(media: media, size: 56, corner: 10)
                            .shadow(color: media.accent.opacity(0.35), radius: 8, y: 2)
                            .overlay(alignment: .bottomTrailing) {
                                if let icon = media.appIcon, media.artwork != nil {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 18, height: 18)
                                        .offset(x: 4, y: 4)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help("Open player")
                    Spacer(minLength: 0)
                    AudioBars(playing: info.isPlaying, color: media.accent)
                }
                Spacer(minLength: 6)
                Text(info.title.isEmpty ? "Unknown title" : info.title)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(info.artist.isEmpty ? info.album : info.artist)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    Spacer(minLength: 0)
                    TransportButton(symbol: "backward.fill", size: 12) { media.previous() }
                    TransportButton(symbol: info.isPlaying ? "pause.fill" : "play.fill", size: 18) {
                        media.togglePlayPause()
                    }
                    TransportButton(symbol: "forward.fill", size: 12) { media.next() }
                    Spacer(minLength: 0)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(colors: [.pink.opacity(0.8), .purple.opacity(0.8)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "music.note")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 56, height: 56)
                Spacer(minLength: 6)
                Text(media.available ? "Nothing playing" : "Unavailable")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(media.available ? "Play something to see it here" : "The media helper didn't start")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                OpenPlayerButton(media: media, compact: true)
            }
        }
    }
}

/// "Open YT Music" (or whichever player is chosen in Settings), with that app's icon.
private struct OpenPlayerButton: View {
    @ObservedObject var media: MediaController
    var compact = false
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let app = media.player
        Button { media.openPlayerApp() } label: {
            HStack(spacing: 5) {
                if let app {
                    Image(nsImage: app.icon).resizable().frame(width: 15, height: 15)
                } else {
                    Image(systemName: "play.circle.fill")
                }
                Text("Open \(app?.name ?? "Music")")
                    .lineLimit(1)
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, compact ? 9 : 10)
            .padding(.vertical, compact ? 4 : 5)
            .background(Capsule().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .help(app.map { "Open \($0.name)" } ?? "No music app found")
    }
}
