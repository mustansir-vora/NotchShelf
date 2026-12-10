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

    /// Selects a day; every change of day gives a haptic tick.
    func select(_ day: Date) {
        let day = calendar.startOfDay(for: day)
        guard day != selectedDay else { return }
        selectedDay = day
        Haptics.play(.alignment)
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
        if !force, let range = cachedRange,
           let low = calendar.date(byAdding: .day, value: 10, to: range.start),
           let high = calendar.date(byAdding: .day, value: -10, to: range.end),
           selectedDay >= low, selectedDay < high {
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
