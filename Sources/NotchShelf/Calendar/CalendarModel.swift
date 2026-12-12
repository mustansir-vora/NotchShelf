import AppKit
import EventKit
import SwiftUI

struct CalendarEvent: Identifiable, Equatable {
    let id: String
    let eventIdentifier: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let color: Color
    let location: String?
    let calendarName: String
}

/// Day strip + per-day events from the user's calendars (EventKit).
@MainActor
final class CalendarModel: ObservableObject {
    enum Access { case notDetermined, granted, denied }

    @Published private(set) var access: Access
    @Published private(set) var selectedDay: Date
    /// Events on the selected day.
    @Published private(set) var events: [CalendarEvent] = []
    /// Start-of-day dates in the loaded window that have at least one event.
    @Published private(set) var busyDays: Set<Date> = []

    /// Events are loaded for a window around the selection, so scrolling day by day
    /// doesn't query EventKit on every step.
    private var cachedEvents: [CalendarEvent] = []
    private var cachedRange: DateInterval?

    private let store = EKEventStore()
    private var calendar: Calendar { Calendar.current }
    private var observer: Any?
    private var dayTimer: Timer?

    init() {
        access = Self.currentAccess()
        selectedDay = Calendar.current.startOfDay(for: Date())
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        // Refresh at midnight so "today" stays correct.
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dayTimer = timer
        reload()
    }

    static func currentAccess() -> Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    func requestAccess() {
        if access == .denied {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        store.requestFullAccessToEvents { [weak self] granted, _ in
            DispatchQueue.main.async {
                self?.access = granted ? .granted : .denied
                self?.reload()
            }
        }
    }

    /// Re-checks permission (e.g. after the user changed it in System Settings).
    func refreshAccess() {
        let current = Self.currentAccess()
        if current != access {
            access = current
        }
        reload()
    }

    // MARK: Navigation

    var today: Date { calendar.startOfDay(for: Date()) }

    /// Whether the last change of day went forward in time (the month view slides that way).
    private(set) var movedForward = true

    /// Selects a day. Swiping through days gives a haptic tick for each, like a wheel's notches;
    /// a click (`tick: false`) doesn't, since it's a haptic already.
    func select(_ day: Date, tick: Bool = true) {
        let day = calendar.startOfDay(for: day)
        guard day != selectedDay else { return }
        movedForward = day > selectedDay
        selectedDay = day
        if tick { Haptics.play(.alignment) }
        loadWindowIfNeeded()
        updateDayEvents()
    }

    func step(_ days: Int) {
        guard let day = calendar.date(byAdding: .day, value: days, to: selectedDay) else { return }
        select(day)
    }

    func goToToday() { select(Date()) }

    /// Days from today (negative in the past).
    func index(of day: Date) -> Int {
        calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: day)).day ?? 0
    }

    func day(at index: Int) -> Date {
        calendar.date(byAdding: .day, value: index, to: today) ?? today
    }

    // MARK: Month view

    /// Moves the selection by whole months, keeping the day of the month where the new month
    /// has it (31 January goes to the last day of February).
    func stepMonth(_ months: Int) {
        guard let day = calendar.date(byAdding: .month, value: months, to: selectedDay) else { return }
        select(day)
    }

    /// The days the month grid shows for the month containing `day`: whole weeks, starting on
    /// the user's first day of the week, so the first row can begin in the previous month and
    /// the last can run into the next. Four to six weeks.
    static func monthGrid(containing day: Date, calendar: Calendar = .current) -> [Date] {
        guard let month = calendar.dateInterval(of: .month, for: day),
              let length = calendar.range(of: .day, in: .month, for: day)?.count else { return [] }
        let first = calendar.startOfDay(for: month.start)
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let weeks = (lead + length + 6) / 7
        guard let start = calendar.date(byAdding: .day, value: -lead, to: first) else { return [] }
        return (0..<weeks * 7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    // MARK: Loading

    func reload() {
        loadWindowIfNeeded(force: true)
        updateDayEvents()
    }

    private func loadWindowIfNeeded(force: Bool = false) {
        guard access == .granted else {
            cachedEvents = []
            cachedRange = nil
            events = []
            busyDays = []
            return
        }
        if !force, let range = cachedRange, Self.window(range, serves: selectedDay, calendar: calendar) {
            return
        }
        guard let start = calendar.date(byAdding: .day, value: -45, to: selectedDay),
              let end = calendar.date(byAdding: .day, value: 46, to: selectedDay) else { return }
        let found = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
        cachedRange = DateInterval(start: start, end: end)
        setCachedEvents(found.map { event in
            CalendarEvent(
                id: "\(event.eventIdentifier ?? UUID().uuidString)-\(event.startDate.timeIntervalSince1970)",
                eventIdentifier: event.eventIdentifier ?? "",
                title: event.title ?? "Untitled",
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                color: Color(nsColor: event.calendar?.color ?? .systemBlue),
                location: event.location,
                calendarName: event.calendar?.title ?? "")
        })
    }

    /// Whether a loaded window still serves `day`: the day isn't near either end of it (so the
    /// wheel can move a few days without reloading), and the day's whole month grid is inside it.
    /// A window loaded around a day (45 days back, 46 on) always serves that day.
    static func window(_ range: DateInterval, serves day: Date, calendar: Calendar) -> Bool {
        guard let low = calendar.date(byAdding: .day, value: 10, to: range.start),
              let high = calendar.date(byAdding: .day, value: -10, to: range.end),
              day >= low, day < high else { return false }
        let grid = monthGrid(containing: day, calendar: calendar)
        guard let first = grid.first, let last = grid.last else { return false }
        return first >= range.start && last < range.end
    }

    private func setCachedEvents(_ list: [CalendarEvent]) {
        cachedEvents = list.sorted { lhs, rhs in
            if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
            return lhs.start < rhs.start
        }
        var days = Set<Date>()
        for event in cachedEvents {
            var day = calendar.startOfDay(for: event.start)
            // All-day events end at midnight of the following day; don't count that day.
            let last = max(event.start, event.end.addingTimeInterval(-1))
            var guardCount = 0
            while day <= last && guardCount < 400 {
                days.insert(day)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
                guardCount += 1
            }
        }
        busyDays = days
    }

    private func updateDayEvents() {
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: selectedDay) else { return }
        let day = selectedDay
        events = cachedEvents.filter { $0.start < dayEnd && ($0.end > day || $0.start >= day) }
    }

    /// Snapshot tool only: fills the widget with sample events without touching real calendars.
    func debugUseSampleEvents() {
        access = .granted
        selectedDay = today
        func at(_ offset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            let day = calendar.date(byAdding: .day, value: offset, to: today) ?? today
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }
        func sample(_ id: String, _ title: String, _ offset: Int, _ from: Int, _ to: Int, _ color: Color) -> CalendarEvent {
            CalendarEvent(id: id, eventIdentifier: "", title: title, start: at(offset, from), end: at(offset, to),
                          isAllDay: false, color: color, location: nil, calendarName: "Sample")
        }
        cachedRange = DateInterval(start: at(-60, 0), end: at(60, 0))
        setCachedEvents([
            sample("1", "Design review", 0, 10, 11, .blue),
            sample("2", "Lunch with Sam", 0, 13, 14, .green),
            sample("3", "Gym", 0, 18, 19, .orange),
            sample("4", "Dentist", 2, 9, 10, .purple),
            sample("5", "Team offsite", 5, 9, 17, .blue),
            sample("6", "Flight to Lisbon", -1, 7, 10, .teal),
            sample("7", "Quarterly planning", 9, 14, 16, .blue),
            sample("8", "Holiday party", 13, 19, 23, .pink),
            sample("9", "Car service", -7, 8, 9, .gray),
        ])
        updateDayEvents()
    }

    // MARK: Opening Calendar

    func open(_ event: CalendarEvent) {
        if !event.eventIdentifier.isEmpty,
           let url = URL(string: "ical://ekevent/\(event.eventIdentifier)?method=show&options=more"),
           NSWorkspace.shared.open(url) {
            return
        }
        openCalendarApp()
    }

    func openCalendarApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
