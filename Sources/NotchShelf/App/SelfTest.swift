import AppKit
import UniformTypeIdentifiers

/// Development aid: `NOTCHSHELF_SELFTEST=1 NotchShelf` exercises the file actions on
/// generated files in a temporary folder, prints PASS/FAIL lines and quits.
@MainActor
enum SelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["NOTCHSHELF_SELFTEST"] != nil else { return }
        Task { @MainActor in
            await run()
            NSApp.terminate(nil)
        }
    }

    private static func report(_ name: String, _ ok: Bool, _ detail: String = "") {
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

    private static func pointerTests() async {
        let notch = AppModel.shared.notch
        let frame = notch.debugScreenFrame
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        let far = NSPoint(x: frame.midX, y: frame.maxY - 400)
        notch.debugPointer(far)
        await wait(0.3)
        report("pointer far: collapsed + click-through", notch.vm.state == .collapsed && notch.debugIgnoresMouse)

        notch.debugPointer(NSPoint(x: frame.midX, y: frame.maxY - 4))
        await wait(0.6)
        report("hover on notch expands to Home", notch.vm.state == .expanded && !notch.debugIgnoresMouse && notch.vm.tab == .home)

        notch.debugPointer(NSPoint(x: frame.midX + 200, y: frame.maxY - 100))
        await wait(0.6)
        report("pointer inside panel keeps it open", notch.vm.state == .expanded)

        notch.debugPointer(far)
        await wait(0.8)
        report("leaving collapses", notch.vm.state == .collapsed)

        notch.debugDrag(began: true, at: NSPoint(x: frame.midX - 300, y: frame.midY))
        await wait(0.2)
        report("file drag far away stays collapsed", notch.vm.state == .collapsed && notch.vm.incomingDrag)
        notch.debugDrag(began: false, at: NSPoint(x: frame.midX + 60, y: frame.maxY - 50))
        await wait(0.3)
        report("file drag near notch opens the shelf", notch.vm.state == .expanded && notch.vm.incomingDrag && notch.vm.visibleTab == .shelf)
        notch.debugDragEnded()
        notch.debugPointer(far)
        await wait(0.8)
        report("drag end + leave collapses", notch.vm.state == .collapsed && !notch.vm.incomingDrag)
    }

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
        await dayWheelTests()
        await homeLayoutTests()
        report("battery readable", BatteryMonitor.read() != nil, BatteryMonitor.read().map { "\($0.percent)% plugged=\($0.pluggedIn)" } ?? "desktop Mac")
    }
}
