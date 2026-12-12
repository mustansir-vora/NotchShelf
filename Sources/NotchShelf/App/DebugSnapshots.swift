import AppKit

/// Development aid: `NOTCHSHELF_SNAPSHOT_DIR=/some/dir NotchShelf` renders the notch in its
/// main states to PNG files in that folder and quits. Not used in normal runs.
@MainActor
enum DebugSnapshots {
    static func runIfRequested(model: AppModel) {
        guard let path = ProcessInfo.processInfo.environment["NOTCHSHELF_SNAPSHOT_DIR"] else { return }
        let dir = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task { @MainActor in
            let notch = model.notch
            func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            await wait(1)
            if ProcessInfo.processInfo.environment["NOTCHSHELF_SNAPSHOT_SET"] == "tools" {
                await toolSnapshots(model: model, dir: dir)
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["NOTCHSHELF_SNAPSHOT_SET"] == "phase3" {
                await phase3Snapshots(dir: dir)
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["NOTCHSHELF_SNAPSHOT_SET"] == "convert" {
                await convertSnapshots(model: model, dir: dir)
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["NOTCHSHELF_SNAPSHOT_SET"] == "phase2" {
                await phase2Snapshots(model: model, dir: dir)
                NSApp.terminate(nil)
                return
            }
            snap(notch.debugContentView, to: dir, name: "1-collapsed")

            let settings = AppSettings.shared
            let savedStyle = settings.hudStyle
            let savedAccent = settings.hudMatchAccent
            let savedPercent = settings.hudShowPercent
            settings.hudMatchAccent = false
            for style in HUDStyle.allCases {
                settings.hudStyle = style
                for percent in [true, false] {
                    settings.hudShowPercent = percent
                    HUDCenter.shared.dismiss()
                    await wait(0.5)
                    HUDCenter.shared.show(.volume(level: 0.6, muted: false), duration: 5)
                    await wait(0.7)
                    snap(notch.debugContentView, to: dir, name: "2-hud-volume-\(style.rawValue)\(percent ? "" : "-nopercent")")
                    HUDCenter.shared.dismiss()
                    await wait(0.5)
                    HUDCenter.shared.show(.battery(percent: 82, charging: true, pluggedIn: true), duration: 5)
                    await wait(0.7)
                    snap(notch.debugContentView, to: dir, name: "2-hud-battery-\(style.rawValue)\(percent ? "" : "-nopercent")")
                }
                settings.hudShowPercent = true
                HUDCenter.shared.show(.brightness(level: 0.4), duration: 5)
                await wait(0.7)
                snap(notch.debugContentView, to: dir, name: "2-hud-brightness-\(style.rawValue)")
                HUDCenter.shared.dismiss()
                await wait(0.4)
            }
            settings.hudStyle = savedStyle
            settings.hudMatchAccent = savedAccent
            settings.hudShowPercent = savedPercent
            HUDCenter.shared.show(.battery(percent: 82, charging: true, pluggedIn: true), duration: 5)
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "3-hud-battery")
            HUDCenter.shared.message("Text copied", symbol: "text.viewfinder", duration: 5)
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "4-hud-message")
            HUDCenter.shared.dismiss()

            let samples = ["README.md", "Package.swift", "Resources/Info.plist"].map {
                URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent($0)
            }.filter { FileManager.default.fileExists(atPath: $0.path) }
            let hadItems = Set(model.shelf.urls)
            model.shelf.add(samples)
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "5-collapsed-shelf-badge")

            notch.expand(tab: .shelf, pin: true)
            await wait(1.2)
            snap(notch.debugContentView, to: dir, name: "6-expanded-shelf")
            notch.vm.dropZone = .airDrop
            notch.vm.dragTab = .shelf
            notch.vm.incomingDrag = true
            await wait(0.6)
            snap(notch.debugContentView, to: dir, name: "6b-shelf-dragging-airdrop")
            notch.vm.dropZone = .shelf
            await wait(0.6)
            snap(notch.debugContentView, to: dir, name: "6c-shelf-dragging-storage")
            notch.vm.dropZone = nil
            notch.vm.incomingDrag = false
            notch.vm.dragTab = nil
            notch.expand(tab: .home, pin: true)
            // Keep Home open through its snapshots even if the real pointer passes the notch.
            notch.lockInteraction()
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "7-expanded-home")
            let accentBefore = AppSettings.shared.hudMatchAccent
            AppSettings.shared.hudMatchAccent = false
            model.calendar.debugUseSampleEvents()
            await wait(0.6)
            snap(notch.debugContentView, to: dir, name: "7b-expanded-home-calendar")
            model.calendar.step(2)
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "7c-calendar-other-day")
            AppSettings.shared.hudMatchAccent = true
            model.calendar.step(3)
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "7d-calendar-accent")
            model.calendar.step(-4)
            await wait(0.12)
            snap(notch.debugContentView, to: dir, name: "7e-calendar-mid-spin")
            await wait(0.8)
            // Home split: playing ¾ + compact calendar; paused ½ + ½; player closed ¼ tile + ¾ calendar.
            AppSettings.shared.hudMatchAccent = false
            model.calendar.goToToday()
            var track = NowPlaying()
            track.title = "Northern Lights"
            track.artist = "The Quiet Hours"
            track.album = "Long Evenings"
            track.duration = 241
            track.elapsed = 74
            track.isPlaying = true
            model.media.debugShow(track)
            await wait(0.9)
            snap(notch.debugContentView, to: dir, name: "7f-home-playing")
            model.calendar.step(1)
            await wait(0.6)
            snap(notch.debugContentView, to: dir, name: "7g-home-playing-tomorrow")
            model.calendar.goToToday()
            track.isPlaying = false
            model.media.debugShow(track)
            await wait(0.6)
            snap(notch.debugContentView, to: dir, name: "7h-home-pause-settling")
            await wait(0.74)
            snap(notch.debugContentView, to: dir, name: "7h2-home-switching")
            await wait(1.0)
            snap(notch.debugContentView, to: dir, name: "7i-home-paused-half")
            model.media.debugShow(nil)
            await wait(0.6)
            snap(notch.debugContentView, to: dir, name: "7j-home-closed")
            // Month view: the grid replaces the wheel and the events, at each of the three widths.
            let monthBefore = settings.calendarMonthView
            CalendarCard.setMonthView(true)
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "7k-month-closed")
            model.calendar.step(9)
            await wait(0.6)
            snap(notch.debugContentView, to: dir, name: "7l-month-other-day")
            model.calendar.stepMonth(1)
            await wait(0.12)
            snap(notch.debugContentView, to: dir, name: "7m-month-sliding")
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "7m2-month-next")
            model.calendar.goToToday()
            track.isPlaying = false
            model.media.debugShow(track)
            await wait(1.2)
            snap(notch.debugContentView, to: dir, name: "7n-month-paused-half")
            AppSettings.shared.hudMatchAccent = true
            track.isPlaying = true
            model.media.debugShow(track)
            await wait(0.9)
            snap(notch.debugContentView, to: dir, name: "7o-month-playing-compact")
            AppSettings.shared.hudMatchAccent = false
            CalendarCard.setMonthView(false)
            await wait(0.12)
            snap(notch.debugContentView, to: dir, name: "7p-back-to-day-mid")
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "7q-back-to-day")
            settings.calendarMonthView = monthBefore
            notch.unlockInteraction()
            model.media.debugResume()
            AppSettings.shared.hudMatchAccent = accentBefore
            model.calendar.refreshAccess()
            notch.expand(tab: .clipboard, pin: true)
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "8-expanded-clipboard")
            notch.vm.dragTab = .shelf
            notch.vm.incomingDrag = true
            await wait(0.8)
            snap(notch.debugContentView, to: dir, name: "9-expanded-drop-targets")
            notch.vm.incomingDrag = false
            notch.vm.dragTab = nil
            notch.collapse()

            model.basketStore.add(samples)
            model.basket.showCentered()
            await wait(0.8)
            snap(model.basket.debugContentView, to: dir, name: "10-basket")
            model.basketStore.clear()

            model.clipboardPanel.show()
            await wait(0.8)
            snap(model.clipboardPanel.debugContentView, to: dir, name: "11-clipboard-panel")

            model.shelf.remove(urls: samples.filter { !hadItems.contains($0) })
            NSApp.terminate(nil)
        }
    }

    static func snap(_ view: NSView?, to dir: URL, name: String) {
        guard let view, let layer = view.layer else { return }
        let scale: CGFloat = 2
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return }
        // Light backdrop so the black notch is visible.
        context.setFillColor(NSColor(white: 0.82, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
        context.scaleBy(x: scale, y: scale)
        if view.isFlipped || layer.isGeometryFlipped {
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }
}
