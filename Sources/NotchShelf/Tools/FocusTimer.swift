import AppKit
import SwiftUI

/// Work and break cycles. The countdown runs from an end time rather than by counting ticks,
/// so it stays exact through sleep, and shows as a ring and minutes beside the notch.
@MainActor
final class FocusTimerTool: NotchTool {
    enum Phase: String {
        case work, shortBreak, longBreak

        var title: String {
            switch self {
            case .work: return "Focus"
            case .shortBreak: return "Short break"
            case .longBreak: return "Long break"
            }
        }

        var tint: Color {
            switch self {
            // Focus is the highlight colour (the accent colour, or red); breaks keep their own.
            case .work: return .accentColor
            case .shortBreak: return Color(red: 0.3, green: 0.85, blue: 0.55)
            case .longBreak: return Color(red: 0.35, green: 0.75, blue: 1)
            }
        }
    }

    @Published private(set) var phase: Phase = .work
    @Published private(set) var remaining: TimeInterval = 25 * 60
    @Published private(set) var ticking = false
    /// Focus sessions finished in the current round.
    @Published private(set) var completed = 0
    private var endDate: Date?
    private var ticker: Timer?
    /// The clock; self-tests replace it to move time on.
    var now: () -> Date = Date.init
    /// Sound, haptic and message at the end of a phase (self-tests turn this off).
    var announces = true
    private let settings = AppSettings.shared

    init() {
        super.init(id: "focusTimer", title: "Focus timer", symbol: "timer",
                   summary: "Focus and break cycles, with a countdown beside the notch.")
        remaining = duration(of: .work)
    }

    func duration(of phase: Phase) -> TimeInterval {
        let minutes: Int
        switch phase {
        case .work: minutes = settings.focusWorkMinutes
        case .shortBreak: minutes = settings.focusShortBreakMinutes
        case .longBreak: minutes = settings.focusLongBreakMinutes
        }
        return TimeInterval(max(1, minutes) * 60)
    }

    /// How much of the current phase has passed, 0…1.
    var progress: Double {
        let total = duration(of: phase)
        return max(0, min(1, 1 - remaining / total))
    }

    /// Whether a phase has been started and not finished (running or paused part-way).
    var isUnderway: Bool { ticking || remaining < duration(of: phase) - 0.5 }

    override func start() {
        super.start()
        if !isUnderway { remaining = duration(of: phase) }
        update()
    }

    override func stop() {
        reset()
        super.stop()
    }

    override func settingsChanged() {
        // New lengths apply straight away to a phase that hasn't started.
        if !isUnderway { remaining = duration(of: phase) }
        update()
    }

    func toggle() { ticking ? pause() : resume() }

    func resume() {
        guard !ticking else { return }
        if remaining <= 0 { remaining = duration(of: phase) }
        endDate = now().addingTimeInterval(remaining)
        ticking = true
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        update()
    }

    func pause() {
        if let endDate { remaining = max(0, endDate.timeIntervalSince(now())) }
        endDate = nil
        ticking = false
        ticker?.invalidate()
        ticker = nil
        update()
    }

    func reset() {
        pause()
        phase = .work
        completed = 0
        remaining = duration(of: .work)
        update()
    }

    /// Ends the current phase early and moves to the next one, paused.
    func skip() {
        advance(finished: false)
    }

    func tick() {
        guard let endDate else { return }
        let left = max(0, endDate.timeIntervalSince(now()))
        if left <= 0 {
            advance(finished: true)
        } else if Int(left.rounded(.up)) != Int(remaining.rounded(.up)) {
            remaining = left
            update()
        } else {
            remaining = left
        }
    }

    /// Moves to the next phase. A focus session counts only when it ran to the end.
    private func advance(finished: Bool) {
        let keepGoing = finished && ticking && settings.focusAutoStart
        pause()
        let next: Phase
        switch phase {
        case .work:
            if finished { completed += 1 }
            next = completed > 0 && completed % max(1, settings.focusSessionsPerRound) == 0 ? .longBreak : .shortBreak
        case .shortBreak:
            next = .work
        case .longBreak:
            completed = 0
            next = .work
        }
        if finished && announces { announce(next) }
        phase = next
        remaining = duration(of: next)
        update()
        if keepGoing { resume() }
    }

    private func announce(_ next: Phase) {
        Haptics.play(.levelChange)
        if settings.focusSound { NSSound(named: "Glass")?.play() }
        let message = next == .work ? "Break's over. Time to focus" : (next == .longBreak ? "Long break time" : "Time for a short break")
        HUDCenter.shared.message(message, symbol: next == .work ? "brain.head.profile" : "cup.and.saucer.fill", duration: 3)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func update() {
        guard isRunning, settings.focusShowInNotch, isUnderway else {
            if liveActivity != nil { liveActivity = nil }
            return
        }
        let tint = phase.tint
        let next = LiveActivity(toolID: id, priority: ActivityPriority.timer,
                                leading: .ring(progress, tint),
                                trailing: .text(Self.clock(remaining), ticking ? tint : .white.opacity(0.5)),
                                sideWidth: remaining >= 600 ? 56 : 48)
        if next != liveActivity { liveActivity = next }
    }

    override func makePanel() -> AnyView { AnyView(FocusTimerPanel(timer: self)) }
    override func makeSettings() -> AnyView? { AnyView(FocusTimerSettings()) }
}

private struct FocusTimerPanel: View {
    @ObservedObject var timer: FocusTimerTool
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let tint = timer.phase.tint
        VStack(spacing: 8) {
            ToolTileHeader(symbol: "timer", title: "Focus timer") {
                Text(timer.phase.title)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 7)
                    .frame(height: 16)
                    .background(Capsule().fill(tint.opacity(0.16)))
            }
            // Sized to fit a third of the notch (about 190 pt inside the card).
            HStack(spacing: 10) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.1), lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: max(0.001, timer.progress))
                        .stroke(tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.25), value: timer.progress)
                    Text(FocusTimerTool.clock(timer.remaining))
                        .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(countsDown: true))
                }
                .frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach(0..<max(1, settings.focusSessionsPerRound), id: \.self) { index in
                            Circle()
                                .fill(index < timer.completed ? tint : Color.white.opacity(0.15))
                                .frame(width: 7, height: 7)
                        }
                    }
                    .help("\(timer.completed) of \(settings.focusSessionsPerRound) focus sessions this round")
                    HStack(spacing: 4) {
                        Button { timer.toggle() } label: {
                            Image(systemName: timer.ticking ? "pause.fill" : "play.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 34, height: 28)
                                .background(Capsule().fill(tint))
                        }
                        .buttonStyle(.plain)
                        .help(timer.ticking ? "Pause" : "Start")
                        IconButton(symbol: "forward.end.fill", help: "Skip to the next phase", size: 11) { timer.skip() }
                        IconButton(symbol: "arrow.counterclockwise", help: "Reset", size: 11) { timer.reset() }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
        }
    }
}

private struct FocusTimerSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Stepper("Focus: \(settings.focusWorkMinutes) min", value: $settings.focusWorkMinutes, in: 1...120)
        Stepper("Short break: \(settings.focusShortBreakMinutes) min", value: $settings.focusShortBreakMinutes, in: 1...60)
        Stepper("Long break: \(settings.focusLongBreakMinutes) min", value: $settings.focusLongBreakMinutes, in: 1...90)
        Stepper("Long break after \(settings.focusSessionsPerRound) sessions", value: $settings.focusSessionsPerRound, in: 1...12)
        Toggle("Start the next phase automatically", isOn: $settings.focusAutoStart)
        Toggle("Play a sound when a phase ends", isOn: $settings.focusSound)
        Toggle("Show the countdown beside the notch", isOn: $settings.focusShowInNotch)
        LabeledContent("Start or pause") { ShortcutRecorder(actionID: "focus.toggle") }
    }
}
