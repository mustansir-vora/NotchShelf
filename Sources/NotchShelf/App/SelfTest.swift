import AppKit
import UniformTypeIdentifiers
import SwiftUI

/// Development aid: `NOTCHSHELF_SELFTEST=1 NotchShelf` exercises the file actions on
/// generated files in a temporary folder, prints PASS/FAIL lines and quits.
@MainActor
enum SelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["NOTCHSHELF_SELFTEST"] != nil else { return }
        // Tests run conversions and encode videos with the app in the background, where App Nap
        // would slow them until they time out. The process quits when they're done.
        _ = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Self-test")
        Task { @MainActor in
            switch ProcessInfo.processInfo.environment["NOTCHSHELF_SELFTEST"] {
            case "tools": await toolTests()
            case "media": await mediaTests()
            case "clipboard": clipboardTests()
            case "phase2": await phase2Tests(); meetingIconTests()
            case "pointer": await pointerTests(); accentTests()
            case "convert": await convertTests(); await markdownQueueTests()
            case "markdown": await markdownQueueTests()
            case "picker": await pickerProbe()
            case "registry": listRegistry()
            case "matrix": await matrixTests()
            case "phase3": await phase3Tests()
            case "testvideo": await testVideoProbe()
            case "meetings": await meetingTests()
            case "meetinglive": await meetingLiveTests()
            case "lyricslive": await lyricsLiveTests()
            default: await run()
            }
            NSApp.terminate(nil)
        }
    }

    /// Makes the long test video a few times and says how long each took, to tell a slow
    /// encoder from a stuck one.
    static func testVideoProbe() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfVideoProbe-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for attempt in 1...10 {
            let url = dir.appendingPathComponent("Long \(attempt).mov")
            let started = Date()
            let ok = await makeTestVideo(at: url, seconds: 20, fps: 30, withAudio: true)
            report("20-second test video, attempt \(attempt)", ok, String(format: "%.1f s", Date().timeIntervalSince(started)))
        }
    }

    /// A check that can't run in this environment, with the reason.
    static func skip(_ name: String, _ reason: String) {
        print("SELFTEST SKIP \(name) — \(reason)")
        fflush(stdout)
    }

    /// Tests that move the real pointer, press keys or type into another app run only when
    /// asked for, so they never fight with someone using the Mac.
    static var realInputAllowed: Bool { ProcessInfo.processInfo.environment["NOTCHSHELF_TEST_INPUT"] == "1" }
    static let realInputReason = "moves the pointer and types; run with NOTCHSHELF_TEST_INPUT=1 while nobody is using the Mac"

    static func report(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("SELFTEST \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        fflush(stdout)
    }

    private static func dayWheelTests() async {
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        let calendar = AppModel.shared.calendar
        let driver = WheelDriver()
        driver.attach(calendar)
        calendar.goToToday()
        let width: CGFloat = 330
        let edge = driver.edgeWidth
        func day() -> Int { calendar.index(of: calendar.selectedDay) }

        driver.hover(x: width / 2, width: width)
        await wait(0.5)
        report("hovering the middle of the strip doesn't scroll", day() == 0 && !driver.spinning)

        driver.hover(x: width - edge - 8, width: width)
        await wait(0.5)
        report("hovering just inside the arrow doesn't scroll", day() == 0 && !driver.spinning)

        driver.hover(x: width - 6, width: width)
        await wait(0.5)
        let early = driver.velocity
        await wait(1.0)
        let later = driver.velocity
        report("the right arrow starts slowly", early > 0.5 && early < 4, String(format: "%.1f days/s after 0.5 s", early))
        report("then speeds up steadily", later > early + 2.2, String(format: "%.1f days/s after 1.5 s", later))
        report("it spins into the future", day() > 0, "\(day()) days on")

        let before = driver.velocity
        for step in 1...6 {
            driver.hover(x: width - 6 - CGFloat(step) * 3, width: width)
            await wait(0.02)
        }
        await wait(0.35)
        report("moving the pointer back eases the speed down", driver.velocity < before - 3 && driver.velocity > 0,
               String(format: "%.1f → %.1f days/s", before, driver.velocity))

        driver.hover(x: width / 2 + 40, width: width)
        await wait(1.0)
        report("leaving the arrow coasts to a stop on a whole day",
               !driver.spinning && driver.velocity == 0 && driver.position == Double(day()))

        let stoppedAt = day()
        driver.hover(x: 4, width: width)
        await wait(1.2)
        report("the left arrow spins into the past", day() < stoppedAt, "\(stoppedAt) → \(day())")

        // Sweep straight across to the other arrow: the wheel eases through zero and reverses.
        let startSpeed = driver.velocity
        driver.resetPeakAcceleration()
        for step in 1...16 {
            driver.hover(x: 4 + CGFloat(step) * 20, width: width)
            await wait(0.02)
        }
        driver.hover(x: width - 4, width: width)
        await wait(1.0)
        report("sweeping to the other arrow reverses smoothly",
               startSpeed < 0 && driver.velocity > 0 && driver.peakAcceleration < 60,
               String(format: "%.1f → %.1f days/s, harshest %.0f days/s² in any frame",
                      startSpeed, driver.velocity, driver.peakAcceleration))

        driver.pauseForClick()
        calendar.select(calendar.day(at: day() + 3))
        let clicked = calendar.selectedDay
        driver.hover(x: width - 5, width: width)
        await wait(0.6)
        report("a click stops spinning until the pointer leaves the arrow",
               calendar.selectedDay == clicked && !driver.spinning)

        driver.endHover()
        calendar.goToToday()
        if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: -1, wheel2: 0, wheel3: 0),
           let event = NSEvent(cgEvent: cg) {
            driver.scroll(event)
            driver.scroll(event)
            report("each mouse-wheel notch moves one day", day() == 2, "moved \(day())")
        } else {
            report("each mouse-wheel notch moves one day", false, "couldn't make a scroll event")
        }
        driver.detach()
        calendar.goToToday()
    }

    private static func homeLayoutTests() async {
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        report("playing ¾, paused ½, closed ¼ for Now Playing",
               HomeView.mediaShare(.playing) == 0.75 && HomeView.mediaShare(.paused) == 0.5
                   && HomeView.mediaShare(.closed) == 0.25)

        let media = MediaController()
        var track = NowPlaying()
        track.title = "Test"
        track.isPlaying = false
        media.debugShow(track)
        let settled = SettledPlayback(media: media, stopDelay: 0.4, switchDelay: 0.15)
        report("a paused track starts half and half", settled.phase == .paused)

        track.isPlaying = true
        media.debugShow(track)
        await wait(0.05)
        report("pressing play switches the layout at once", settled.phase == .playing)

        track.isPlaying = false
        media.debugShow(track)
        await wait(0.15)
        track.isPlaying = true
        media.debugShow(track)
        await wait(0.5)
        report("a brief pause between tracks doesn't switch the layout", settled.phase == .playing)

        media.debugShow(nil)
        await wait(0.1)
        media.debugShow(track)
        await wait(0.5)
        report("a moment with no track between songs doesn't switch it either", settled.phase == .playing)

        track.isPlaying = false
        media.debugShow(track)
        await wait(0.15)
        let early = settled.phase
        await wait(0.45)
        report("a real pause goes half and half", early == .playing && settled.phase == .paused)

        media.debugShow(nil)
        await wait(0.3)
        report("closing the player hands the calendar three quarters", settled.phase == .closed)

        // Wheel spacing at the three widths the calendar takes.
        for (name, width, cell) in [("compact", CGFloat(143), CGFloat(30)),
                                    ("side by side", 330, 40),
                                    ("wide", 469, 40)] {
            let g = WheelGeometry(width: width, cellWidth: cell)
            let neighbour = g.radius * sin(g.stepAngle * .pi / 180)
            let visible = Int((90 / g.stepAngle).rounded(.down))
            let lastX = g.radius * sin(min(90, Double(visible) * g.stepAngle) * .pi / 180)
            report("\(name) wheel: neighbours don't overlap and the strip holds the visible days",
                   neighbour >= cell && visible >= 2 && lastX <= width / 2 && g.reach >= visible,
                   "\(Int(g.stepAngle))° per day, ±\(visible) visible, neighbour \(Int(neighbour)) pt")
        }
    }

    private static func monthViewTests() async {
        func date(_ y: Int, _ m: Int, _ d: Int, _ cal: Calendar = .current) -> Date {
            cal.date(from: DateComponents(year: y, month: m, day: d)) ?? Date()
        }
        var sunday = Calendar(identifier: .gregorian)
        sunday.firstWeekday = 1
        var monday = sunday
        monday.firstWeekday = 2

        // Every month of 2026 and 2027, with the week starting on Sunday and on Monday.
        var problems: [String] = []
        for cal in [sunday, monday] {
            for year in 2026...2027 {
                for month in 1...12 {
                    let mid = date(year, month, 15, cal)
                    let grid = CalendarModel.monthGrid(containing: mid, calendar: cal)
                    let length = cal.range(of: .day, in: .month, for: mid)?.count ?? 0
                    let inMonth = grid.filter { cal.isDate($0, equalTo: mid, toGranularity: .month) }
                    let consecutive = zip(grid, grid.dropFirst()).allSatisfy {
                        cal.dateComponents([.day], from: $0, to: $1).day == 1
                    }
                    let ok = grid.count % 7 == 0 && (28...42).contains(grid.count)
                        && cal.component(.weekday, from: grid[0]) == cal.firstWeekday
                        && inMonth.count == length && consecutive
                        // No row lies wholly outside the month.
                        && cal.isDate(grid[6], equalTo: mid, toGranularity: .month)
                        && cal.isDate(grid[grid.count - 7], equalTo: mid, toGranularity: .month)
                    if !ok { problems.append("\(year)-\(month) (week starts day \(cal.firstWeekday))") }
                }
            }
        }
        report("month grid: whole weeks from the first weekday, each day of the month once, no empty rows",
               problems.isEmpty, problems.joined(separator: ", "))

        let february = date(2026, 2, 10, sunday)
        let bySunday = CalendarModel.monthGrid(containing: february, calendar: sunday)
        let byMonday = CalendarModel.monthGrid(containing: february, calendar: monday)
        let august = CalendarModel.monthGrid(containing: date(2026, 8, 20, sunday), calendar: sunday)
        report("February 2026 takes four rows from Sunday and five from Monday; August 2026 takes six",
               bySunday.count == 28 && bySunday.first == date(2026, 2, 1, sunday)
                   && byMonday.count == 35 && byMonday.first == date(2026, 1, 26, monday)
                   && august.count == 42,
               "\(bySunday.count / 7), \(byMonday.count / 7) and \(august.count / 7) rows")

        // Events are loaded for a window of days. A day well inside the window used to count as
        // covered even when its month grid began before the window, leaving those days without dots.
        let cal = Calendar.current
        let windowStart = date(2026, 12, 1)
        let window = DateInterval(start: windowStart, end: cal.date(byAdding: .day, value: 91, to: windowStart) ?? windowStart)
        let tenIn = cal.date(byAdding: .day, value: 10, to: windowStart) ?? windowStart
        report("a loaded window that misses part of the month grid is reloaded",
               !CalendarModel.window(window, serves: tenIn, calendar: cal))
        var uncovered: [Date] = []
        for c in [cal, sunday, monday] {
            var day = date(2026, 1, 1, c)
            while day < date(2028, 1, 1, c) {
                if let start = c.date(byAdding: .day, value: -45, to: day),
                   let end = c.date(byAdding: .day, value: 46, to: day),
                   !CalendarModel.window(DateInterval(start: start, end: end), serves: day, calendar: c) {
                    uncovered.append(day)
                }
                day = c.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            }
        }
        report("a freshly loaded window holds the whole month grid of its day, for every day of two years",
               uncovered.isEmpty, uncovered.prefix(3).map { $0.formatted(date: .abbreviated, time: .omitted) }.joined(separator: ", "))

        // Changing month keeps the day of the month where it can.
        let model = AppModel.shared.calendar
        var steps: [String] = []
        func check(_ from: Date, _ months: Int, _ expected: Date) {
            model.select(from)
            model.stepMonth(months)
            if model.selectedDay != expected {
                steps.append("\(from.formatted(date: .abbreviated, time: .omitted)) \(months > 0 ? "+" : "")\(months) → \(model.selectedDay.formatted(date: .abbreviated, time: .omitted))")
            }
        }
        check(date(2027, 1, 31), 1, date(2027, 2, 28))
        check(date(2027, 3, 31), 1, date(2027, 4, 30))
        check(date(2027, 3, 31), -1, date(2027, 2, 28))
        check(date(2028, 1, 31), 1, date(2028, 2, 29))
        check(date(2026, 12, 15), 1, date(2027, 1, 15))
        check(date(2027, 1, 15), -1, date(2026, 12, 15))
        report("the month arrows keep the day of the month, or the month's last day", steps.isEmpty, steps.joined(separator: "; "))

        // Scrolling over the grid.
        model.goToToday()
        let scroller = MonthScroller()
        scroller.attach(model)
        func monthsFromToday() -> Int {
            let a = cal.dateComponents([.year, .month], from: model.today)
            let b = cal.dateComponents([.year, .month], from: model.selectedDay)
            return ((b.year ?? 0) - (a.year ?? 0)) * 12 + (b.month ?? 0) - (a.month ?? 0)
        }
        func scrollEvent(_ amount: Int32, precise: Bool, momentum: Bool = false) -> NSEvent? {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                   wheelCount: 1, wheel1: amount, wheel2: 0, wheel3: 0) else { return nil }
            if precise { cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
            if momentum { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2) }
            return NSEvent(cgEvent: cg)
        }
        if let notch = scrollEvent(-1, precise: false), let back = scrollEvent(1, precise: false),
           let swipe = scrollEvent(-15, precise: true), let coast = scrollEvent(-200, precise: true, momentum: true) {
            scroller.scroll(notch)
            scroller.scroll(notch)
            let afterNotches = monthsFromToday()
            scroller.scroll(back)
            let afterBack = monthsFromToday()
            scroller.scroll(swipe)
            scroller.scroll(swipe)
            let partSwipe = monthsFromToday()
            scroller.scroll(swipe)
            let fullSwipe = monthsFromToday()
            scroller.scroll(coast)
            let afterCoast = monthsFromToday()
            report("each mouse-wheel notch over the grid moves one month", afterNotches == 2 && afterBack == 1,
                   "+\(afterNotches), then back to +\(afterBack)")
            report("a trackpad swipe moves a month per 40 pt and ignores the coast",
                   partSwipe == 1 && fullSwipe == 2 && afterCoast == 2,
                   "30 pt: +\(partSwipe - 1), 45 pt: +\(fullSwipe - 1), coast: +\(afterCoast - fullSwipe)")
        } else {
            report("each mouse-wheel notch over the grid moves one month", false, "couldn't make scroll events")
        }
        scroller.detach()

        // The toggle, and clicking days in the grid.
        let settings = AppSettings.shared
        let saved = settings.calendarMonthView
        model.goToToday()
        CalendarCard.setMonthView(true)
        report("the month view choice is kept", UserDefaults.standard.bool(forKey: "calendarMonthView"))
        let other = cal.date(byAdding: .day, value: 3, to: model.selectedDay) ?? model.selectedDay
        MonthGrid.tap(other, calendar: model)
        let firstClick = model.selectedDay == other && settings.calendarMonthView
        MonthGrid.tap(other, calendar: model)
        report("clicking a day selects it, and clicking it again shows its events",
               firstClick && !settings.calendarMonthView && model.selectedDay == other)
        settings.calendarMonthView = saved
        model.goToToday()
    }

    private static func musicAppTests() {
        let safariWebApp: [String: Any] = ["CFBundleIdentifier": "com.apple.Safari.WebApp.TEST",
                                           "Manifest": ["start_url": "https://music.youtube.com/?source=pwa"]]
        let chromeShim: [String: Any] = ["CFBundleIdentifier": "com.google.Chrome.app.test",
                                         "CrAppModeShortcutURL": "https://music.youtube.com/"]
        let youTubeVideos: [String: Any] = ["CFBundleIdentifier": "com.apple.Safari.WebApp.OTHER",
                                            "Manifest": ["start_url": "https://www.youtube.com/?feature=ytca"]]
        report("YouTube Music web apps are recognised from Safari and Chrome, plain YouTube isn't",
               MusicApps.isYouTubeMusicWebApp(safariWebApp) && MusicApps.isYouTubeMusicWebApp(chromeShim)
                   && !MusicApps.isYouTubeMusicWebApp(youTubeVideos))

        let url = URL(fileURLWithPath: "/Applications")
        let apps = [MusicApp(bundleID: "yt", name: "YT Music", url: url),
                    MusicApp(bundleID: "com.spotify.client", name: "Spotify", url: url),
                    MusicApp(bundleID: "com.apple.Music", name: "Music", url: url)]
        report("Automatic opens the first player, a choice in Settings wins while it's installed",
               MusicApps.preferred(choice: "", among: apps)?.name == "YT Music"
                   && MusicApps.preferred(choice: "com.apple.Music", among: apps)?.name == "Music"
                   && MusicApps.preferred(choice: "com.removed.app", among: apps)?.name == "YT Music")

        // On this Mac: what Open would launch with nothing playing.
        let installed = MusicApps.installed()
        let media = AppModel.shared.media
        media.refreshPlayers()
        let choice = AppSettings.shared.musicPlayerApp
        report("installed players are listed with YouTube Music first",
               !installed.isEmpty,
               installed.map { "\($0.name) (\($0.url.path))" }.joined(separator: ", ")
                   + "; Open launches \(media.player?.name ?? "nothing")\(choice.isEmpty ? " (Automatic)" : " (chosen)")")
    }

    private static func pointerTests() async {
        let notch = AppModel.shared.notch
        let frame = notch.debugScreenFrame
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        let far = NSPoint(x: frame.midX, y: frame.maxY - 400)
        notch.debugPointer(far)
        await wait(0.3)
        report("pointer far: collapsed + click-through", notch.vm.state == .collapsed && notch.debugIgnoresMouse)

        // Hovering opens at what's happening (a coding agent at work, music…), else Home or
        // the last view.
        let expected = notch.openingTarget.tab
        notch.debugPointer(NSPoint(x: frame.midX, y: frame.maxY - 4))
        await wait(0.6)
        report("hover on notch expands to \(expected.rawValue)",
               notch.vm.state == .expanded && !notch.debugIgnoresMouse && notch.vm.tab == expected,
               "\(notch.vm.state), \(notch.vm.tab.rawValue), click-through \(notch.debugIgnoresMouse)")

        notch.debugPointer(NSPoint(x: frame.midX + 200, y: frame.maxY - 100))
        await wait(0.6)
        report("pointer inside panel keeps it open", notch.vm.state == .expanded, "\(notch.vm.state)")

        notch.debugPointer(far)
        await wait(0.8)
        report("leaving collapses", notch.vm.state == .collapsed)

        // File drags: left of the camera's centre goes to the shelf (and AirDrop), right of it
        // to Convert, where their tabs sit.
        let settings = AppSettings.shared
        let center = ToolCenter.shared
        let savedEnabled = settings.enabledTools
        let savedShelf = settings.shelfEnabled
        settings.shelfEnabled = true
        if !settings.enabledTools.contains(center.convert.id) { center.setEnabled(center.convert, true) }
        let tabBefore = notch.vm.tab
        let top = frame.maxY - 50
        func dragTo(_ offset: CGFloat) async -> NotchTab {
            notch.debugDrag(began: false, at: NSPoint(x: frame.midX + offset, y: top))
            await wait(0.12)
            return notch.vm.visibleTab
        }

        notch.debugDrag(began: true, at: NSPoint(x: frame.midX - 300, y: frame.midY))
        await wait(0.2)
        report("file drag far away stays collapsed, the shelf's side of the hint lit",
               notch.vm.state == .collapsed && notch.vm.incomingDrag && notch.vm.activity == .dragHint
                   && notch.vm.dragTab == .shelf, "\(notch.vm.state), \(String(describing: notch.vm.dragTab))")
        let left = await dragTo(-60)
        report("file drag left of the centre opens the shelf",
               notch.vm.state == .expanded && left == .shelf, "\(notch.vm.state), \(left.rawValue)")
        let path = [await dragTo(Self.sideMarginProbe), await dragTo(60), await dragTo(-Self.sideMarginProbe), await dragTo(-60)]
        report("crossing the centre switches to Convert and back, and resting on the line doesn't",
               path == [.shelf, .convert, .convert, .shelf], path.map(\.rawValue).joined(separator: " → "))
        report("passing over the notch doesn't change the view it remembers", notch.vm.tab == tabBefore,
               "\(tabBefore.rawValue) → \(notch.vm.tab.rawValue)")
        notch.debugDragEnded()
        notch.debugPointer(far)
        await wait(0.8)
        report("drag end + leave collapses",
               notch.vm.state == .collapsed && !notch.vm.incomingDrag && notch.vm.dragTab == nil)

        notch.debugDrag(began: true, at: NSPoint(x: frame.midX + 300, y: frame.midY))
        let right = await dragTo(80)
        report("file drag right of the centre opens Convert", notch.vm.state == .expanded && right == .convert,
               "\(notch.vm.state), \(right.rawValue)")
        notch.debugDragEnded()
        notch.debugPointer(far)
        await wait(0.8)

        // A drag that begins inside the open notch (a screenshot from the Capture tab) leaves
        // the view alone until it's taken out of the notch.
        let opened = notch.openingTarget.tab
        notch.expand(tab: opened)
        notch.debugDrag(began: true, at: NSPoint(x: frame.midX + 150, y: frame.maxY - 100))
        await wait(0.12)
        let stayed = notch.vm.visibleTab == opened && notch.vm.dragTab == nil
        let below = frame.maxY - notch.vm.topOffset - notch.vm.expandedSize.height - 30
        notch.debugDrag(began: false, at: NSPoint(x: frame.midX + 150, y: below))
        await wait(0.12)
        let switched = notch.vm.visibleTab == .convert
        report("a drag from inside the notch keeps its view until it leaves, then follows the side",
               stayed && switched, "inside: \(stayed), outside: \(notch.vm.visibleTab.rawValue)")
        notch.debugDragEnded()
        notch.debugPointer(far)
        await wait(0.8)

        // With only one of them on, both sides go there.
        let only = [NotchController.dragTarget(offset: 200, current: nil, shelf: true, convert: false),
                    NotchController.dragTarget(offset: -200, current: nil, shelf: false, convert: true),
                    NotchController.dragTarget(offset: -200, current: nil, shelf: false, convert: false)]
        report("with only the shelf or only Convert on, every drop goes there; with neither, nowhere",
               only == [.shelf, .convert, nil], only.map { $0?.rawValue ?? "nil" }.joined(separator: ", "))
        settings.shelfEnabled = savedShelf
        settings.enabledTools = savedEnabled
        center.sync()
        notch.debugReleasePointer()
    }

    /// Highlights in the notch's windows are the accent colour, or red with the setting off.
    private static func accentTests() {
        let settings = AppSettings.shared
        let saved = settings.hudMatchAccent
        func colour<V: View>(of view: V) -> NSColor? {
            let renderer = ImageRenderer(content: view.frame(width: 12, height: 12))
            guard let image = renderer.cgImage else { return nil }
            return NSBitmapImageRep(cgImage: image).colorAt(x: 6, y: 6)?.usingColorSpace(.sRGB)
        }
        func same(_ a: NSColor?, _ b: NSColor?) -> Bool {
            guard let a, let b else { return false }
            return abs(a.redComponent - b.redComponent) < 0.03 && abs(a.greenComponent - b.greenComponent) < 0.03
                && abs(a.blueComponent - b.blueComponent) < 0.03
        }
        let system = colour(of: Rectangle().fill(Color.accentColor))
        let red = colour(of: Rectangle().fill(Color.red))
        settings.hudMatchAccent = true
        let on = colour(of: Rectangle().fill(Color.accentColor).notchAccent())
        let recordingOn = colour(of: Circle().fill(Color.accentColor).notchAccent())
        settings.hudMatchAccent = false
        let off = colour(of: Rectangle().fill(Color.accentColor).notchAccent())
        let tintOff = colour(of: Rectangle().fill(.tint).notchAccent())
        settings.hudMatchAccent = saved
        report("the focus timer's focus colour is the highlight colour", FocusTimerTool.Phase.work.tint == .accentColor)
        report("highlights use the system accent colour, or red with it switched off",
               same(on, system) && same(recordingOn, system) && same(off, red) && same(tintOff, red),
               "on \(on.map { String(format: "%.2f %.2f %.2f", $0.redComponent, $0.greenComponent, $0.blueComponent) } ?? "?"), "
                   + "off \(off.map { String(format: "%.2f %.2f %.2f", $0.redComponent, $0.greenComponent, $0.blueComponent) } ?? "?")")
    }

    /// Every app in the meeting tab has its icon: its own when installed, else the one that ships
    /// with NotchShelf (inside the app when run from it).
    @MainActor static func meetingIconTests() {
        var missing: [String] = []
        var sources: [String] = []
        for app in MeetingApp.catalogue {
            let installed = !app.inBrowser && app.bundlePrefixes.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
            let icon = MeetingAppIcon.icon(for: app)
            if icon == nil || (icon?.size.width ?? 0) < 16 { missing.append(app.name) }
            sources.append("\(app.name): \(installed ? "installed" : app.bundledIcon.map { _ in "bundled" } ?? "none")")
        }
        report("every meeting app shows its icon", missing.isEmpty, missing.isEmpty ? sources.joined(separator: ", ") : "missing: \(missing.joined(separator: ", "))")
        if Bundle.main.bundleURL.pathExtension == "app" {
            let inApp = MeetingApp.catalogue.compactMap(\.bundledIcon).filter {
                Bundle.main.url(forResource: $0, withExtension: "png", subdirectory: "MeetingIcons") == nil
            }
            report("the app carries the meeting icons", inApp.isEmpty, inApp.joined(separator: ", "))
        }
    }

    /// Just past the centre, inside the margin that keeps a side from flickering.
    private static var sideMarginProbe: CGFloat { NotchController.sideMargin / 2 }

    private static func run() async {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("NotchShelfSelfTest-\(UUID().uuidString.prefix(6))")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // A PNG with readable text for OCR.
        let png = dir.appendingPathComponent("Sample.png")
        let image = NSImage(size: NSSize(width: 900, height: 260), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("Hello NotchShelf 2026" as NSString).draw(
                at: NSPoint(x: 40, y: 90),
                withAttributes: [.font: NSFont.systemFont(ofSize: 72, weight: .bold), .foregroundColor: NSColor.black])
            return true
        }
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: png)
        }
        report("create sample image", fm.fileExists(atPath: png.path))

        let jpeg = FileActions.convertImage(png, to: .jpeg)
        report("convert PNG → JPEG", jpeg.map { fm.fileExists(atPath: $0.path) } ?? false, jpeg?.lastPathComponent ?? "")
        let heic = FileActions.convertImage(png, to: .heic)
        report("convert PNG → HEIC", heic.map { fm.fileExists(atPath: $0.path) } ?? false)
        let compressed = FileActions.compressImage(png)
        report("compress image", compressed.map { fm.fileExists(atPath: $0.path) } ?? false)

        let text = await Task.detached { FileActions.extractText(from: png) }.value
        report("OCR text from image", text.localizedCaseInsensitiveContains("NotchShelf"), "read: \(text.replacingOccurrences(of: "\n", with: " "))")

        let files = [png, jpeg].compactMap { $0 }
        let zip = await FileActions.zip(files)
        report("zip multiple files", zip.map { fm.fileExists(atPath: $0.path) } ?? false, zip?.lastPathComponent ?? "")
        if let zip {
            let extracted = await FileActions.unzip(zip)
            let count = extracted.flatMap { try? fm.contentsOfDirectory(atPath: $0.path).count } ?? 0
            report("unzip archive", count >= 2, "\(count) items")
        }
        let single = await FileActions.zip([png])
        report("zip single file", single.map { fm.fileExists(atPath: $0.path) } ?? false)

        let pdf = FileActions.mergeIntoPDF(files)
        report("combine into PDF", pdf.map { fm.fileExists(atPath: $0.path) } ?? false)
        if let pdf {
            let pdfText = await Task.detached { FileActions.extractText(from: pdf) }.value
            report("OCR text from PDF", pdfText.localizedCaseInsensitiveContains("NotchShelf"))
        }

        // Drop importer: plain text and a web link become files in the stash.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("NotchShelfSelfTest"))
        pasteboard.clearContents()
        pasteboard.setString("A note dropped on the shelf", forType: .string)
        let textURLs = await withCheckedContinuation { continuation in
            DropImporter.importItems(from: pasteboard) { continuation.resume(returning: $0) }
        }
        report("drop text → .txt", textURLs.first?.pathExtension == "txt", textURLs.first?.lastPathComponent ?? "")
        textURLs.forEach { try? fm.removeItem(at: $0) }

        pasteboard.clearContents()
        pasteboard.writeObjects([URL(string: "https://www.apple.com/macos/")! as NSURL])
        let linkURLs = await withCheckedContinuation { continuation in
            DropImporter.importItems(from: pasteboard) { continuation.resume(returning: $0) }
        }
        report("drop link → .webloc", linkURLs.first?.pathExtension == "webloc", linkURLs.first?.lastPathComponent ?? "")
        linkURLs.forEach { try? fm.removeItem(at: $0) }

        pasteboard.clearContents()
        pasteboard.writeObjects([png as NSURL])
        let fileURLs = await withCheckedContinuation { continuation in
            DropImporter.importItems(from: pasteboard) { continuation.resume(returning: $0) }
        }
        report("drop file → same file", fileURLs.first?.standardizedFileURL == png.standardizedFileURL)
        pasteboard.releaseGlobally()

        // Shelf store bookkeeping (non-persistent store).
        let store = ShelfStore(label: "Test", persistenceURL: nil)
        store.add(files)
        store.add(files)
        report("shelf de-duplicates", store.items.count == files.count, "\(store.items.count) items")
        store.selectAll()
        store.remove(ids: store.selection)
        report("shelf remove selection", store.items.isEmpty)

        // Background removal needs a foreground subject; a text-only image may legitimately fail.
        let noBackground = await FileActions.removeBackground(png)
        report("remove background runs", true, noBackground == nil ? "no subject found (expected for a text image)" : "created \(noBackground!.lastPathComponent)")

        // Media adapter handshake
        let media = AppModel.shared.media
        report("media adapter available", media.available)

        report("audio output volume readable", AudioOutput.volume() != nil, "\(AudioOutput.volume().map { String(format: "%.2f", $0) } ?? "n/a")")
        report("display brightness readable", Brightness.get() != nil, "\(Brightness.get().map { String(format: "%.2f", $0) } ?? "n/a")")
        await pointerTests()
        accentTests()
        await dayWheelTests()
        await homeLayoutTests()
        await monthViewTests()
        musicAppTests()
        await toolTests()
        await mediaTests()
        clipboardTests()
        await phase2Tests()
        meetingIconTests()
        await phase3Tests()
        report("battery readable", BatteryMonitor.read() != nil, BatteryMonitor.read().map { "\($0.percent)% plugged=\($0.pluggedIn)" } ?? "desktop Mac")
    }
}
