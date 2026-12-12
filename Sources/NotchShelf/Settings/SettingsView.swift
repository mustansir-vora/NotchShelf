import Combine
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        TabView {
            GeneralSettings(settings: settings)
                .tabItem { Label("General", systemImage: "gearshape") }
            ShelfSettings(settings: settings)
                .tabItem { Label("Shelf", systemImage: "tray.full") }
            HomeSettings(settings: settings, model: model)
                .tabItem { Label("Home", systemImage: "house") }
            HUDSettings(settings: settings)
                .tabItem { Label("HUD", systemImage: "speaker.wave.2") }
            ClipboardSettings(settings: settings)
                .tabItem { Label("Clipboard", systemImage: "doc.on.clipboard") }
            ToolsSettings()
                .tabItem { Label("Tools", systemImage: "square.grid.2x2") }
            PrivacySettings()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
            AboutSettings()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 640, height: 600)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var settings: AppSettings
    @LocalState private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @LocalState private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Show menu bar icon", isOn: $settings.showMenuBarIcon)
            }
            Section("Notch") {
                Toggle("Open on hover", isOn: $settings.expandOnHover)
                if settings.expandOnHover {
                    LabeledContent("Hover delay") {
                        HStack {
                            Slider(value: $settings.hoverDelay, in: 0...0.8)
                            Text("\(Int(settings.hoverDelay * 1000)) ms").monospacedDigit().frame(width: 60, alignment: .trailing)
                        }
                    }
                } else {
                    Text("Click the notch to open it.").font(.caption).foregroundStyle(.secondary)
                }
                Picker("When nothing's happening, open", selection: $settings.hoverOpensHome) {
                    Text("Home (Now Playing & Calendar)").tag(true)
                    Text("The last view used").tag(false)
                }
                Text("Otherwise the notch opens at what's happening: a recording, dictation, a call, a timer or a coding agent opens its tile in Tools, a file being processed opens the Shelf, and music opens Home.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Hide the island when idle (Macs without a notch)", isOn: $settings.hideIdlePill)
            }
            Section {
                Toggle("Use the system accent colour", isOn: $settings.hudMatchAccent)
            } header: {
                Text("Colour")
            } footer: {
                Text("Buttons, switches, selections, drop zones, progress, recording and the calendar use your Mac's accent colour, and so do the HUD's bars. Off, they're red and the HUD is white. Warnings such as a muted microphone stay red, and the Capture tab's buttons stay white.")
            }
            Section {
                Toggle("Haptic feedback", isOn: $settings.hapticFeedback)
                Button("Test haptic") { Haptics.play(.levelChange) }
                    .disabled(!settings.hapticFeedback)
            } header: {
                Text("Haptics")
            } footer: {
                Text("A light tap on the trackpad when the notch opens, when you switch views, when a dragged file moves over a drop zone, when files land, when the basket appears and when you pick a clipboard item. Needs a Force Touch trackpad with a finger resting on it.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShelfSettings: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section("Notch shelf") {
                Toggle("Enable shelf", isOn: $settings.shelfEnabled)
                Toggle("Remove files from the shelf after dragging them out", isOn: $settings.removeAfterDragOut)
                Toggle("Show file count next to the notch", isOn: $settings.showShelfBadge)
                Toggle("Show the AirDrop zone next to the shelf", isOn: $settings.airDropZone)
            }
            Section("Floating basket") {
                Toggle("Jiggle the pointer while dragging to summon the basket", isOn: $settings.basketEnabled)
                Picker("Jiggle sensitivity", selection: $settings.jiggleSensitivity) {
                    Text("Low").tag(1)
                    Text("Medium").tag(2)
                    Text("High").tag(3)
                }
                .pickerStyle(.segmented)
                .disabled(!settings.basketEnabled)
            }
            Section {
                LabeledContent("“Save to” folder") {
                    HStack {
                        Text(MediaActions.saveFolderName)
                            .foregroundStyle(.secondary)
                        Button("Choose…") { chooseSaveFolder() }
                        if !settings.saveFolderPath.isEmpty {
                            Button("Use Downloads") { settings.saveFolderPath = "" }
                        }
                    }
                }
                Button("Open Stash Folder") { NSWorkspace.shared.open(Paths.stash) }
            } footer: {
                Text("Text, images and links you drop are saved as files in the stash folder.")
            }
            ShareLinkSettings(settings: settings)
        }
        .formStyle(.grouped)
    }

    private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = MediaActions.saveFolder
        panel.prompt = "Use This Folder"
        if panel.runModal() == .OK, let url = panel.url { settings.saveFolderPath = url.path }
    }
}

private struct HomeSettings: View {
    @ObservedObject var settings: AppSettings
    let model: AppModel
    @ObservedObject private var calendar: CalendarModel
    @ObservedObject private var media: MediaController

    init(settings: AppSettings, model: AppModel) {
        self.settings = settings
        self.model = model
        self.calendar = model.calendar
        self.media = model.media
    }

    var body: some View {
        Form {
            Section("Now Playing") {
                Toggle("Show the media player on Home", isOn: $settings.mediaEnabled)
                Toggle("Show album art and equalizer beside the notch while music plays", isOn: $settings.mediaLiveActivity)
                    .disabled(!settings.mediaEnabled)
                Picker("Music app", selection: $settings.musicPlayerApp) {
                    Text(automaticLabel).tag("")
                    ForEach(media.players) { app in
                        Label {
                            Text(app.name)
                        } icon: {
                            Image(nsImage: app.icon).resizable().frame(width: 16, height: 16)
                        }
                        .tag(app.bundleID)
                    }
                }
                .disabled(!settings.mediaEnabled)
                Text("Open on Home launches this app when nothing is playing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onAppear { media.refreshPlayers() }
            Section {
                Toggle("Show the calendar on Home", isOn: $settings.showCalendar)
                HStack {
                    switch calendar.access {
                    case .granted:
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Calendar access granted")
                    case .notDetermined:
                        Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(.orange)
                        Text("Calendar access not granted yet")
                        Spacer()
                        Button("Allow Access…") { calendar.requestAccess() }
                    case .denied:
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                        Text("Calendar access denied")
                        Spacer()
                        Button("Open Privacy Settings") { calendar.requestAccess() }
                    }
                }
            } header: {
                Text("Calendar")
            } footer: {
                Text("Hover the left or right end of the day strip to spin through days (further out is faster), or swipe or scroll over it. Every day that passes gives a haptic tick. Click a day to jump to it, and click an event to open it in Calendar. Today and the selected day are highlighted in your accent colour, or red with Use the system accent colour off (in General).")
            }
        }
        .formStyle(.grouped)
        .onAppear { calendar.refreshAccess() }
    }
    private var automaticLabel: String {
        guard let first = media.players.first else { return "Automatic" }
        return "Automatic (\(first.name))"
    }
}

private struct HUDSettings: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var status = SystemHUDStatus.shared

    var body: some View {
        Form {
            Section {
                Picker("Style", selection: Binding(get: { settings.hudStyle }, set: { settings.hudStyle = $0; preview() })) {
                    ForEach(HUDStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                Text(styleDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Glowing effect", isOn: Binding(get: { settings.hudGlow }, set: { settings.hudGlow = $0; preview() }))
                Toggle("Use the system accent colour (everywhere)", isOn: Binding(get: { settings.hudMatchAccent }, set: { settings.hudMatchAccent = $0; preview() }))
                Toggle("Show percentage", isOn: Binding(get: { settings.hudShowPercent }, set: { settings.hudShowPercent = $0; preview() }))
                HStack {
                    Button("Preview Volume") { preview() }
                    Button("Preview Brightness") {
                        HUDCenter.shared.show(.brightness(level: Brightness.get() ?? 0.6), duration: 2)
                    }
                    Button("Preview Battery") {
                        let state = BatteryMonitor.read()
                        HUDCenter.shared.show(.battery(percent: state?.percent ?? 80, charging: state?.charging ?? true,
                                                       pluggedIn: state?.pluggedIn ?? true), duration: 2)
                    }
                }
            } header: {
                Text("Appearance")
            }
            Section("Show in the notch") {
                Toggle("Volume", isOn: $settings.volumeHUD)
                Toggle("Brightness", isOn: $settings.brightnessHUD)
                Toggle("Battery and charging", isOn: $settings.batteryHUD)
                Toggle("Caps Lock", isOn: $settings.capsLockHUD)
            }
            Section {
                Toggle("Replace the system volume and brightness HUD", isOn: $settings.replaceSystemHUD)
                HStack {
                    Image(systemName: statusSymbol)
                        .foregroundStyle(statusOK ? .green : .orange)
                    Text(statusText)
                    Spacer()
                    if !status.trusted {
                        Button("Grant Access…") { Permissions.resetAndRequestAccessibility() }
                    }
                }
            } footer: {
                Text(status.trusted
                     ? "Without replacing it, the notch shows volume changes alongside the system HUD, and brightness only appears when replacing it."
                     : "Click Grant Access, then switch NotchShelf on in System Settings → Privacy & Security → Accessibility. It takes effect within two seconds, no restart needed. If NotchShelf was already switched on there, that approval belonged to an older build; Grant Access clears it so you can approve this one.")
            }
        }
        .formStyle(.grouped)
    }

    private var replacing: Bool {
        settings.replaceSystemHUD && (settings.volumeHUD || settings.brightnessHUD)
    }

    private var statusOK: Bool { status.trusted && (!replacing || status.interceptorRunning) }

    private var statusSymbol: String {
        statusOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    private var statusText: String {
        if !status.trusted { return "Needs Accessibility access" }
        if !replacing { return "Accessibility access granted" }
        if status.interceptorRunning { return "Active: volume and brightness keys go to the notch" }
        return "Access granted, starting the key interceptor…"
    }

    private var styleDescription: String {
        switch settings.hudStyle {
        case .linear: return "An icon on one side of the camera and a slim level bar on the other, with the percentage after it."
        case .hierarchical: return "The icon's waves or rays fill with the level, with the percentage (or a short bar) on the other side."
        case .expanded: return "The notch grows downwards into a panel with the name, percentage and a full-width bar."
        }
    }

    private func preview() {
        HUDCenter.shared.show(.volume(level: AudioOutput.volume() ?? 0.5, muted: AudioOutput.isMuted()), duration: 2)
    }
}

private struct ClipboardSettings: View {
    @ObservedObject var settings: AppSettings
    @LocalState private var trusted = Permissions.accessibilityGranted

    var body: some View {
        Form {
            Section("Clipboard history") {
                Toggle("Keep clipboard history", isOn: $settings.clipboardEnabled)
                Stepper("Keep the last \(settings.clipboardLimit) items", value: $settings.clipboardLimit, in: 20...1000, step: 20)
                Toggle("Ignore passwords and other concealed items", isOn: $settings.ignoreConcealed)
                Toggle("Open history with a shortcut", isOn: $settings.clipboardHotkey)
                if settings.clipboardHotkey {
                    LabeledContent("Shortcut") { ShortcutRecorder(actionID: "clipboard.panel") }
                }
            }
            Section {
                ForEach(settings.clipboardExcludedApps, id: \.self) { bundleID in
                    HStack(spacing: 8) {
                        AppIconView(bundleID: bundleID)
                        Text(AppIconView.name(for: bundleID))
                        Spacer()
                        Button {
                            settings.clipboardExcludedApps.removeAll { $0 == bundleID }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Keep copies from this app again")
                    }
                }
                Button("Add App…") { addExcludedApp() }
            } header: {
                Text("Don't keep copies from")
            } footer: {
                Text("You can also right-click an item in the history to stop keeping copies from its app.")
            }
            Section {
                Toggle("Paste the item where the cursor is, too", isOn: $settings.pasteOnSelect)
                Text("Clicking an item or pressing Return always copies it. When the cursor is in a text field or document, it's pasted there as well.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if settings.pasteOnSelect && !trusted {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Needs Accessibility access")
                        Spacer()
                        Button("Grant Access…") { Permissions.requestAccessibility() }
                    }
                }
            } footer: {
                Text("Pinned items stay at the top and are never removed when the history is trimmed or cleared. ⌥↩ in the history window pastes without formatting.")
            }
        }
        .formStyle(.grouped)
        .onAppear { trusted = Permissions.accessibilityGranted }
    }

    private func addExcludedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Don't Keep Copies"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !settings.clipboardExcludedApps.contains(id) {
                settings.clipboardExcludedApps.append(id)
            }
        }
    }
}

/// An app's icon from its bundle ID, or a generic one when it isn't installed.
struct AppIconView: View {
    let bundleID: String

    var body: some View {
        Image(nsImage: Self.icon(for: bundleID))
            .resizable()
            .frame(width: 18, height: 18)
    }

    static func icon(for bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .application)
    }

    static func name(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }
}

private struct AboutSettings: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 54))
                .foregroundStyle(Color.accentColor)
            Text("NotchShelf").font(.title.bold())
            Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")")
                .foregroundStyle(.secondary)
            Text("A notch shelf, floating basket, clipboard manager, media player and live activities for your Mac.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 360)
            VStack(alignment: .leading, spacing: 4) {
                Text("• Drag files to the notch to shelve them")
                Text("• Hover over the notch for Now Playing and your calendar")
                Text("• Jiggle while dragging to summon the basket")
                Text("• ⌘⇧Space opens clipboard history (you can change it)")
                Text("• Right-click any file for conversions, OCR, ZIP and more")
            }
            .font(.callout)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
