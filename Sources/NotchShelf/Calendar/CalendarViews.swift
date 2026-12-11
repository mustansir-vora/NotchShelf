import AppKit
import SwiftUI

// MARK: - Card

struct CalendarCard: View {
    @ObservedObject var calendar: CalendarModel
    /// The narrow form used beside a playing track: fewer days, shorter labels.
    var compact = false
    @ObservedObject private var settings = AppSettings.shared

    private var monthView: Bool { settings.calendarMonthView }

    var body: some View {
        WidgetCard {
            switch calendar.access {
            case .granted:
                VStack(spacing: 4) {
                    header
                    // Day view: the wheel with the selected day's events below. Month view: the
                    // whole month, filling the space the events used.
                    ZStack(alignment: .top) {
                        if monthView {
                            MonthGrid(calendar: calendar, compact: compact)
                                .transition(Self.swap)
                        } else {
                            VStack(spacing: 4) {
                                DayWheel(calendar: calendar, compact: compact)
                                    .frame(height: compact ? 48 : 56)
                                Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
                                DayEventsList(calendar: calendar, compact: compact)
                            }
                            .transition(Self.swap)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            case .notDetermined, .denied:
                VStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(settings.accentHighlight.opacity(0.9))
                    Text(compact ? "Your events" : "See your events here")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Button {
                        calendar.requestAccess()
                    } label: {
                        Text(calendar.access == .denied ? (compact ? "Open Settings" : "Open Privacy Settings")
                                                        : (compact ? "Allow Access" : "Allow Calendar Access"))
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { calendar.refreshAccess() }
    }

    /// Day view and month view fade into each other, growing slightly from the top.
    private static let swap = AnyTransition.opacity.combined(with: .scale(scale: 0.96, anchor: .top))

    private var header: some View {
        HStack(spacing: 6) {
            Text(calendar.selectedDay.formatted(compact ? .dateTime.month(.abbreviated) : .dateTime.month(.wide).year()))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .contentTransition(.numericText())
                .animation(.snappy, value: calendar.selectedDay)
            // The month grid already marks the day, so the month view drops this label.
            if !monthView {
                Text(relativeDay)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
            if calendar.selectedDay != calendar.today {
                Button { calendar.goToToday() } label: {
                    Text("Today")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(settings.accentHighlight)
                        .padding(.horizontal, 7)
                        .frame(height: 16)
                        .background(Capsule().fill(settings.accentHighlight.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            if monthView {
                HStack(spacing: 2) {
                    HeaderIconButton(symbol: "chevron.left", help: "Previous month") { calendar.stepMonth(-1) }
                    HeaderIconButton(symbol: "chevron.right", help: "Next month") { calendar.stepMonth(1) }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            viewToggle
            if !compact {
                HeaderIconButton(symbol: "plus", help: "Open Calendar to add an event") { calendar.openCalendarApp() }
            }
        }
        .frame(height: 16)
        .animation(.snappy(duration: 0.2), value: calendar.selectedDay == calendar.today)
    }

    /// Switches between the day wheel with events and the month grid. The narrow card has room
    /// for one button that flips the view; the wider one shows both choices.
    @ViewBuilder
    private var viewToggle: some View {
        if compact {
            HeaderIconButton(symbol: monthView ? "list.bullet" : "calendar",
                             help: monthView ? "Show the day and its events" : "Show the whole month") {
                CalendarCard.setMonthView(!monthView)
            }
        } else {
            HStack(spacing: 0) {
                toggleSegment("list.bullet", selected: !monthView, help: "Day and its events") {
                    CalendarCard.setMonthView(false)
                }
                toggleSegment("calendar", selected: monthView, help: "Whole month") {
                    CalendarCard.setMonthView(true)
                }
            }
            .padding(1)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.08)))
        }
    }

    private func toggleSegment(_ symbol: String, selected: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(selected ? 1 : 0.45))
                .frame(width: 20, height: 14)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.2 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Shows or hides the month grid, with a tick and the swap animation. The choice is kept.
    static func setMonthView(_ on: Bool) {
        let settings = AppSettings.shared
        guard settings.calendarMonthView != on else { return }
        Haptics.play(.alignment)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            settings.calendarMonthView = on
        }
    }

    private var relativeDay: String {
        let offset = calendar.index(of: calendar.selectedDay)
        switch offset {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        default:
            return calendar.selectedDay.formatted(compact ? .dateTime.weekday(.abbreviated).day()
                                                          : .dateTime.weekday(.wide).day())
        }
    }
}

/// A small square button in the calendar header.
private struct HeaderIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.7))
                .frame(width: 18, height: 16)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(hovering ? 0.18 : 0.1)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

// MARK: - Month grid

/// The whole month as a grid of days, starting on the user's first day of the week. Days
/// with events carry a dot. Click a day to select it, and click it again to see its events
/// in the day view. Scroll or swipe over the grid, or use the header arrows, to change month.
struct MonthGrid: View {
    @ObservedObject var calendar: CalendarModel
    var compact = false
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var scroller = MonthScroller()

    var body: some View {
        let days = CalendarModel.monthGrid(containing: calendar.selectedDay)
        let weeks = max(1, days.count / 7)
        let system = Calendar.current
        let month = system.dateInterval(of: .month, for: calendar.selectedDay)?.start ?? calendar.selectedDay
        let tint = settings.accentHighlight
        VStack(spacing: compact ? 1 : 2) {
            HStack(spacing: 0) {
                ForEach(Array(weekdayLabels.enumerated()), id: \.offset) { _, label in
                    Text(label)
                        .font(.system(size: compact ? 7.5 : 8.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.4))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 11)

            ZStack {
                GeometryReader { geo in
                    let rowHeight = geo.size.height / CGFloat(weeks)
                    let columnWidth = geo.size.width / 7
                    let size = max(12, min(26, rowHeight - 1, columnWidth - 2))
                    // Narrow columns (the card beside a playing track) need a smaller number.
                    let fontSize: CGFloat = columnWidth < 24 ? 9 : (size >= 22 ? 11.5 : 10)
                    VStack(spacing: 0) {
                        ForEach(0..<weeks, id: \.self) { week in
                            HStack(spacing: 0) {
                                ForEach(0..<7, id: \.self) { column in
                                    let day = days[week * 7 + column]
                                    let selected = day == calendar.selectedDay
                                    MonthDayCell(day: day,
                                                 inMonth: system.isDate(day, equalTo: month, toGranularity: .month),
                                                 isSelected: selected,
                                                 isToday: day == calendar.today,
                                                 hasEvents: calendar.busyDays.contains(day),
                                                 tint: tint,
                                                 size: size,
                                                 fontSize: fontSize)
                                        .frame(width: columnWidth, height: rowHeight)
                                        .contentShape(Rectangle())
                                        .onTapGesture { MonthGrid.tap(day, calendar: calendar) }
                                        .help(selected ? "Click again to see this day's events" : "")
                                }
                            }
                        }
                    }
                }
                .id(month)
                .transition(.push(from: calendar.movedForward ? .trailing : .leading))
            }
            .clipped()
            .animation(.spring(response: 0.36, dampingFraction: 0.9), value: month)
        }
        .contentShape(Rectangle())
        .onHover { scroller.hovering = $0 }
        .onAppear { scroller.attach(calendar) }
        .onDisappear { scroller.detach() }
    }

    /// Weekday initials in the order the grid uses.
    private var weekdayLabels: [String] {
        let system = Calendar.current
        let symbols = compact ? system.veryShortStandaloneWeekdaySymbols
                              : system.shortStandaloneWeekdaySymbols.map { $0.uppercased() }
        let first = system.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    /// A click selects the day; a click on the day already selected opens the day view for it.
    static func tap(_ day: Date, calendar: CalendarModel) {
        if Calendar.current.isDate(day, inSameDayAs: calendar.selectedDay) {
            CalendarCard.setMonthView(false)
        } else {
            calendar.select(day)
        }
    }
}

private struct MonthDayCell: View {
    let day: Date
    let inMonth: Bool
    let isSelected: Bool
    let isToday: Bool
    let hasEvents: Bool
    let tint: Color
    /// Diameter of the day's circle.
    let size: CGFloat
    let fontSize: CGFloat

    var body: some View {
        ZStack {
            if isSelected {
                Circle().fill(tint)
                    .shadow(color: tint.opacity(0.5), radius: 4)
            } else if isToday {
                Circle().strokeBorder(tint, lineWidth: 1.2)
            }
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.system(size: fontSize, weight: isSelected || isToday ? .bold : .semibold,
                              design: .rounded).monospacedDigit())
                .foregroundStyle(textColor)
                .offset(y: -1)
            if hasEvents {
                Circle()
                    .fill(isSelected ? Color.white.opacity(0.85) : (inMonth ? Color.white.opacity(0.5) : Color.white.opacity(0.22)))
                    .frame(width: 3, height: 3)
                    .offset(y: size / 2 - 3.5)
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    private var textColor: Color {
        if isSelected { return .white }
        if isToday { return tint }
        return .white.opacity(inMonth ? 0.85 : 0.25)
    }
}

/// Changes month from scrolling over the grid: one month per mouse-wheel notch, or per swipe
/// of about 40 points on a trackpad. The coast after a swipe is ignored, so a flick moves a
/// month or two rather than racing through the year.
@MainActor
final class MonthScroller: ObservableObject {
    var hovering = false
    static let threshold: CGFloat = 40
    private weak var calendar: CalendarModel?
    private var monitor: Any?
    private var accumulated: CGFloat = 0

    func attach(_ calendar: CalendarModel) {
        self.calendar = calendar
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.hovering else { return false }
                self.scroll(event)
                return true
            }
            return handled ? nil : event
        }
    }

    func detach() {
        hovering = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func scroll(_ event: NSEvent) {
        if event.phase == .began { accumulated = 0 }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) >= abs(dy) ? dx : dy
        guard delta != 0 else { return }
        if event.hasPreciseScrollingDeltas {
            guard event.momentumPhase.isEmpty else { return }
            accumulated += delta
            if accumulated <= -Self.threshold {
                calendar?.stepMonth(1)
                accumulated = 0
            } else if accumulated >= Self.threshold {
                calendar?.stepMonth(-1)
                accumulated = 0
            }
        } else {
            calendar?.stepMonth(delta < 0 ? 1 : -1)
        }
    }
}

// MARK: - Day wheel

/// A horizontal picker wheel of days, like the iPhone alarm picker turned on its side.
/// Hover near either end to spin it, scroll or swipe over it, or click a day.
private struct DayWheel: View {
    @ObservedObject var calendar: CalendarModel
    var compact = false
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var driver = WheelDriver()

    var body: some View {
        // While spinning, the driver's continuous position is drawn; at rest, the selected day.
        let center = driver.spinning ? Int(driver.position.rounded()) : calendar.index(of: calendar.selectedDay)
        let position = driver.spinning ? driver.position : Double(center)
        let tint = settings.accentHighlight
        let cellWidth: CGFloat = compact ? 30 : 40
        GeometryReader { geo in
            let width = geo.size.width
            let geometry = WheelGeometry(width: width, cellWidth: cellWidth)
            ZStack {
                // Selection lens, like the band in the middle of an iOS picker.
                RoundedRectangle(cornerRadius: compact ? 10 : 12, style: .continuous)
                    .fill(Color.white.opacity(0.07))
                    .frame(width: cellWidth + 6, height: geo.size.height)

                ZStack {
                    ForEach((center - geometry.reach)...(center + geometry.reach), id: \.self) { index in
                        let day = calendar.day(at: index)
                        WheelDayCell(day: day,
                                     isSelected: index == center,
                                     isToday: index == 0,
                                     hasEvents: calendar.busyDays.contains(day),
                                     tint: tint,
                                     compact: compact)
                            .modifier(WheelItem(distance: Double(index) - position,
                                                radius: geometry.radius,
                                                stepAngle: geometry.stepAngle))
                            .onTapGesture {
                                driver.pauseForClick()
                                calendar.select(day)
                            }
                    }
                }
                .frame(width: width, height: geo.size.height)
                // Days fade out before they reach the arrow lanes at each end.
                .mask(LinearGradient(stops: edgeFade(width: width), startPoint: .leading, endPoint: .trailing))

                // The arrows: hold the pointer on one to spin the wheel that way.
                HStack(spacing: 0) {
                    edgeArrow("chevron.left", side: -1, height: geo.size.height)
                    Spacer(minLength: 0)
                    edgeArrow("chevron.right", side: 1, height: geo.size.height)
                }
                .allowsHitTesting(false)
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): driver.hover(x: point.x, width: width)
                case .ended: driver.endHover()
                }
            }
        }
        // Steps from clicks, scrolling and the Today button animate; spinning is drawn frame by frame.
        .animation(driver.spinning ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: center)
        .onAppear {
            driver.edgeWidth = edgeWidth
            driver.attach(calendar)
        }
        .onChange(of: compact) { _, _ in driver.edgeWidth = edgeWidth }
        .onDisappear { driver.detach() }
    }

    private var edgeWidth: CGFloat { compact ? 24 : 30 }

    private func edgeFade(width: CGFloat) -> [Gradient.Stop] {
        let hidden = min(0.4, edgeWidth / max(1, width))
        let solid = min(0.48, (edgeWidth + 16) / max(1, width))
        return [
            .init(color: .clear, location: 0),
            .init(color: .clear, location: hidden),
            .init(color: .black, location: solid),
            .init(color: .black, location: 1 - solid),
            .init(color: .clear, location: 1 - hidden),
            .init(color: .clear, location: 1),
        ]
    }

    private func edgeArrow(_ symbol: String, side: Int, height: CGFloat) -> some View {
        let active = driver.zone == side
        return Image(systemName: symbol)
            .font(.system(size: compact ? 9 : 10, weight: .heavy))
            .foregroundStyle(.white.opacity(active ? 1 : (driver.hovering ? 0.6 : 0.3)))
            .frame(width: edgeWidth - 6, height: min(height - 8, compact ? 30 : 36))
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(active ? 0.16 : (driver.hovering ? 0.07 : 0))))
            .scaleEffect(active ? 1.08 : 1)
            .frame(width: edgeWidth)
            .animation(.easeOut(duration: 0.15), value: active)
            .animation(.easeOut(duration: 0.15), value: driver.hovering)
    }
}

/// How big the drum is and how far apart days sit on it, for a strip of a given width.
/// Neighbouring days sit a cell width plus a small gap apart at the centre, so a narrow
/// strip shows about five days and a wide one more than a dozen.
struct WheelGeometry {
    let radius: CGFloat
    /// Degrees of wheel rotation per day.
    let stepAngle: Double
    /// Days drawn on each side of the selected one.
    let reach: Int

    init(width: CGFloat, cellWidth: CGFloat) {
        radius = max(50, width / 2 - cellWidth * 0.35)
        let spacing = cellWidth + (cellWidth < 36 ? 4 : 12)
        let degrees = asin(min(0.95, Double(spacing / radius))) * 180 / .pi
        stepAngle = max(10, degrees)
        reach = min(9, Int((90 / stepAngle).rounded(.up)))
    }
}

/// Places a day on a cylinder seen from the front: days curve away, shrink and fade
/// towards the ends. Animatable, so the wheel turns smoothly between days.
private struct WheelItem: ViewModifier, Animatable {
    var distance: Double
    let radius: CGFloat
    let stepAngle: Double

    var animatableData: Double {
        get { distance }
        set { distance = newValue }
    }

    func body(content: Content) -> some View {
        let degrees = max(-90, min(90, distance * stepAngle))
        let radians = degrees * .pi / 180
        let facing = max(0, cos(radians))
        let size = 0.8 + 0.2 * facing
        // A face turned by θ on a drum appears cos θ as wide.
        content
            .scaleEffect(x: max(0.02, facing) * size, y: size)
            .opacity(pow(facing, 1.4))
            .offset(x: radius * sin(radians))
            .zIndex(facing)
    }
}

private struct WheelDayCell: View {
    let day: Date
    let isSelected: Bool
    let isToday: Bool
    let hasEvents: Bool
    let tint: Color
    var compact = false

    var body: some View {
        let circle: CGFloat = compact ? 22 : 26
        VStack(spacing: compact ? 2 : 3) {
            Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                .font(.system(size: compact ? 7.5 : 8.5, weight: .bold))
                .foregroundStyle(isSelected ? Color.white : (isToday ? tint : Color.white.opacity(0.45)))
            ZStack {
                if isSelected {
                    Circle().fill(tint)
                        .shadow(color: tint.opacity(0.55), radius: 6)
                } else if isToday {
                    Circle().strokeBorder(tint, lineWidth: 1.4)
                }
                Text("\(Calendar.current.component(.day, from: day))")
                    .font(.system(size: compact ? 12 : 14, weight: .bold, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white : (isToday ? tint : Color.white.opacity(0.85)))
            }
            .frame(width: circle, height: circle)
            Circle()
                .fill(hasEvents ? (isSelected ? Color.white.opacity(0.8) : Color.white.opacity(0.45)) : Color.clear)
                .frame(width: 4, height: 4)
        }
        .frame(width: compact ? 30 : 40, height: compact ? 46 : 54)
        .contentShape(Rectangle())
    }
}

/// Moves the wheel. Holding the pointer on the arrow at either end spins it: slowly at first,
/// then steadily faster. Moving the pointer back the other way slows it down, and leaving the
/// arrow lets it coast to a stop on a whole day. The wheel's position is continuous while it
/// spins, so it glides rather than hopping, and every day that passes the centre is selected
/// (with a haptic tick). Scroll-wheel and trackpad input step one day at a time.
@MainActor
final class WheelDriver: ObservableObject {
    /// -1 while the pointer holds the left arrow, 1 the right one, 0 otherwise.
    @Published private(set) var zone = 0
    @Published private(set) var hovering = false
    /// True while the wheel is moving on its own; `position` is then what the view draws.
    @Published private(set) var spinning = false
    /// Continuous wheel position, in days from today.
    @Published private(set) var position: Double = 0
    /// Signed speed in days per second.
    private(set) var velocity: Double = 0
    /// Largest change in speed per second seen in one frame since the last reset (for tests).
    private(set) var peakAcceleration: Double = 0
    func resetPeakAcceleration() { peakAcceleration = 0 }

    /// Width of the hot area at each end of the strip, where the arrows are.
    var edgeWidth: CGFloat = 30

    /// Speed once the pointer has settled on an arrow (reached within about 0.15 s).
    static let startSpeed = 1.2
    /// How quickly the speed builds after that, in days per second, per second.
    static let acceleration = 3.0
    static let maxSpeed = 16.0
    /// Speed lost per point the pointer moves against the direction of travel.
    static let retreatSlowdown = 0.25
    /// The most that slowdown takes away per second, so even a quick flick eases off.
    static let retreatBrake = 32.0

    private weak var calendar: CalendarModel?
    private var ticker: Timer?
    private var lastTick: TimeInterval = 0
    private var lastX: CGFloat?
    private var lastRetreat: TimeInterval = -10
    private var pendingSlowdown: Double = 0
    /// How the wheel comes to rest once it is slow enough to stop: an eased curve that starts
    /// at the wheel's current position and speed and ends still, exactly on a day. While moving
    /// it always lands on a day ahead, so it never backs up.
    private struct Settle {
        let from: Double
        let speed: Double
        let to: Double
        let duration: Double
        var elapsed: Double = 0

        /// Position and velocity along the curve (a cubic Hermite segment ending at rest).
        func state(at time: Double) -> (position: Double, velocity: Double) {
            let u = min(1, max(0, time / duration))
            let u2 = u * u, u3 = u2 * u
            let position = (2 * u3 - 3 * u2 + 1) * from + (u3 - 2 * u2 + u) * duration * speed + (-2 * u3 + 3 * u2) * to
            let slope = (6 * u2 - 6 * u) * from + (3 * u2 - 4 * u + 1) * duration * speed + (-6 * u2 + 6 * u) * to
            return (position, slope / duration)
        }
    }
    private var settle: Settle?
    /// The day index this driver last selected; any other selection came from outside.
    private var committed = 0
    /// After a click inside a zone, stay still until the pointer leaves that zone.
    private var pausedZone = 0
    private var monitor: Any?
    private var accumulated: CGFloat = 0

    func attach(_ calendar: CalendarModel) {
        self.calendar = calendar
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.hovering else { return false }
                self.scroll(event)
                return true
            }
            return handled ? nil : event
        }
    }

    func detach() {
        hovering = false
        pausedZone = 0
        halt()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func hover(x: CGFloat, width: CGFloat) {
        if !hovering { hovering = true }
        let edge = min(edgeWidth, width / 3)
        let newZone = x < edge ? -1 : (x > width - edge ? 1 : 0)
        if newZone != pausedZone { pausedZone = 0 }
        let effective = pausedZone != 0 ? 0 : newZone

        // Moving the pointer against the direction of travel slows the wheel.
        if let lastX, spinning, settle == nil, velocity != 0 {
            let dx = Double(x - lastX)
            let against = velocity > 0 ? -dx : dx
            if against > 0 {
                pendingSlowdown += against * Self.retreatSlowdown
                lastRetreat = CACurrentMediaTime()
            }
        }
        lastX = x

        if effective != zone { zone = effective }
        if zone != 0 { startTicking() }
    }

    func endHover() {
        hovering = false
        zone = 0
        pausedZone = 0
        lastX = nil
        // A spinning wheel coasts to a stop on its own.
    }

    /// A click on a day takes over from hover spinning until the pointer leaves that arrow.
    func pauseForClick() {
        if zone != 0 { pausedZone = zone }
        zone = 0
        halt()
    }

    /// Stops at once, wherever the wheel is. The view animates to the selected day.
    private func halt() {
        ticker?.invalidate()
        ticker = nil
        velocity = 0
        pendingSlowdown = 0
        settle = nil
        if spinning { spinning = false }
    }

    private func startTicking() {
        guard ticker == nil, let calendar else { return }
        if !spinning {
            committed = calendar.index(of: calendar.selectedDay)
            position = Double(committed)
            velocity = 0
            pendingSlowdown = 0
            settle = nil
            spinning = true
        }
        lastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        guard let calendar else { halt(); return }
        // A click, the Today button or a scroll changed the day: they win.
        if calendar.index(of: calendar.selectedDay) != committed {
            if zone != 0 { pausedZone = zone }
            zone = 0
            halt()
            return
        }
        let now = CACurrentMediaTime()
        let dt = min(1.0 / 20, max(0, now - lastTick))
        lastTick = now
        var next = position
        let direction = Double(zone)
        let startVelocity = velocity
        defer {
            if dt > 0 { peakAcceleration = max(peakAcceleration, abs(velocity - startVelocity) / dt) }
        }

        if zone != 0 && velocity * direction < 0 {
            // Heading away from the arrow now held: brake through zero first.
            settle = nil
            pendingSlowdown = 0
            let braked = velocity + direction * 20 * dt
            velocity = braked * direction > 0 ? 0 : braked
            next += velocity * dt
        } else if zone != 0 {
            if settle != nil {
                settle = nil
                pendingSlowdown = 0
            }
            if pendingSlowdown > 0 {
                // The pointer moved back: ease off, at a bounded rate so even a flick is smooth.
                let cut = min(pendingSlowdown, Self.retreatBrake * dt, abs(velocity))
                velocity -= velocity > 0 ? cut : -cut
                pendingSlowdown = abs(velocity) < 0.001 ? 0 : pendingSlowdown - cut
            } else if now - lastRetreat > 0.2 {
                let speed = abs(velocity)
                let rate = speed < Self.startSpeed ? 8 : Self.acceleration
                velocity = direction * min(Self.maxSpeed, speed + rate * dt)
            }
            next += velocity * dt
        } else if var current = settle {
            current.elapsed += dt
            let state = current.state(at: current.elapsed)
            next = state.position
            velocity = state.velocity
            if current.elapsed >= current.duration {
                land(on: current.to)
                return
            }
            settle = current
        } else {
            // Coast: friction grows with speed, plus any slowdown the pointer asked for.
            let speed = abs(velocity)
            let cut = min(pendingSlowdown, Self.retreatBrake * dt)
            pendingSlowdown -= cut
            let slower = max(0, speed - max(6, speed * 4.5) * dt - cut)
            velocity = velocity < 0 ? -slower : slower
            next += velocity * dt
            if slower < 2 {
                pendingSlowdown = 0
                settle = Self.settle(from: next, velocity: velocity)
            }
        }
        position = next
        commit()
    }

    /// Picks where and how fast to come to rest. Moving: the first day ahead that the curve can
    /// reach without overshooting, in 0.25–0.6 s. Nearly still: the nearest day.
    private static func settle(from position: Double, velocity: Double) -> Settle {
        let speed = abs(velocity)
        guard speed >= 0.25 else {
            return Settle(from: position, speed: velocity, to: position.rounded(), duration: 0.3)
        }
        let heading: Double = velocity > 0 ? 1 : -1
        var target = heading > 0 ? position.rounded(.up) : position.rounded(.down)
        while abs(target - position) < max(0.0005, speed / 12) {
            target += heading
        }
        let duration = min(0.6, max(0.25, 2 * abs(target - position) / speed))
        return Settle(from: position, speed: velocity, to: target, duration: duration)
    }

    private func land(on target: Double) {
        position = target
        commit()
        halt()
    }

    /// Selects whichever day is under the centre.
    private func commit() {
        guard let calendar else { return }
        let index = Int(position.rounded())
        guard index != committed else { return }
        committed = index
        calendar.select(calendar.day(at: index))
    }

    /// Trackpad swipes move one day per ~22 pt; each mouse-wheel notch moves one day.
    func scroll(_ event: NSEvent) {
        if spinning {
            if zone != 0 { pausedZone = zone }
            zone = 0
            halt()
        }
        if event.phase == .began { accumulated = 0 }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) >= abs(dy) ? dx : dy
        guard delta != 0 else { return }
        if event.hasPreciseScrollingDeltas {
            let threshold: CGFloat = 22
            accumulated += delta
            while accumulated <= -threshold {
                calendar?.step(1)
                accumulated += threshold
            }
            while accumulated >= threshold {
                calendar?.step(-1)
                accumulated -= threshold
            }
        } else {
            calendar?.step(delta < 0 ? 1 : -1)
        }
    }
}

// MARK: - Events below the strip

private struct DayEventsList: View {
    @ObservedObject var calendar: CalendarModel
    var compact = false

    var body: some View {
        Group {
            if calendar.events.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.checkmark")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.3))
                    Text(emptyText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 3) {
                        ForEach(calendar.events) { event in
                            EventRow(event: event, compact: compact) { calendar.open(event) }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.15), value: calendar.events)
    }

    private var emptyText: String {
        if compact { return "No events" }
        switch calendar.index(of: calendar.selectedDay) {
        case 0: return "No events today"
        case 1: return "No events tomorrow"
        case -1: return "No events yesterday"
        default: return "No events on \(calendar.selectedDay.formatted(.dateTime.weekday(.wide)))"
        }
    }
}

private struct EventRow: View {
    let event: CalendarEvent
    var compact = false
    let action: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 5 : 7) {
                Capsule().fill(event.color).frame(width: 3, height: 14)
                Text(event.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(timeText)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            .padding(.horizontal, compact ? 5 : 7)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(event.color.opacity(hovering ? 0.24 : 0.11)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help([event.title, event.location, event.calendarName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
    }

    private var timeText: String {
        if event.isAllDay { return compact ? "All-day" : "All day" }
        let now = Date()
        if compact {
            // Only the start time fits beside the title in the narrow card.
            if event.start <= now && event.end > now { return "Now" }
            return event.start.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
        }
        let end = event.end.formatted(date: .omitted, time: .shortened)
        if event.start <= now && event.end > now { return "Now · until \(end)" }
        return "\(event.start.formatted(date: .omitted, time: .shortened)) – \(end)"
    }
}
