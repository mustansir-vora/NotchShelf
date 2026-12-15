import Speech
import SwiftUI

// The larger tools each get a notch tab of their own, with room for their options. The small
// tools (focus timer, stats, coding agents) share the Tools tab instead.

// MARK: - Shared pieces

/// A switch row sized for the notch.
struct NotchToggle: View {
    let title: String
    @Binding var isOn: Bool
    var help: String = ""

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                NotchSwitch(isOn: isOn)
            }
            .frame(height: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help.isEmpty ? title : help)
    }
}

struct NotchSwitch: View {
    let isOn: Bool

    var body: some View {
        Capsule()
            .fill(isOn ? Color.accentColor : Color.white.opacity(0.18))
            .frame(width: 24, height: 14)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(.white).frame(width: 10, height: 10).padding(2)
            }
            .animation(.easeOut(duration: 0.15), value: isOn)
    }
}

/// A big labelled button, as used for the capture and call controls.
struct NotchBigButton: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    var tint: Color = .white
    var height: CGFloat = 42
    var enabled = true
    let action: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 14, weight: .bold)).frame(height: 18)
                Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 8.5, weight: .medium)).opacity(0.55).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: height)
            .background(background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint == .white ? Color.white.opacity(0.92) : tint)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
    }

    private var background: Color {
        let base = tint == .white ? Color.white.opacity(0.09) : tint.opacity(0.22)
        return hovering ? (tint == .white ? Color.white.opacity(0.15) : tint.opacity(0.32)) : base
    }
}

/// A small caption above a group of controls.
struct NotchCaption: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white.opacity(0.45))
            .textCase(.uppercase)
    }
}

/// Opens Settings (for shortcuts and the rarer options).
@MainActor private func openSettings() {
    AppModel.shared.notch.collapse()
    AppModel.shared.showSettings()
}

private struct SettingsLink: View {
    var title = "Shortcuts and more in Settings"
    var body: some View {
        Button(action: openSettings) {
            HStack(spacing: 4) {
                Image(systemName: "gearshape").font(.system(size: 9, weight: .semibold))
                Text(title).font(.system(size: 9.5, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.5))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Screen capture

struct CaptureTabView: View {
    @ObservedObject var tool: ScreenCaptureTool
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var shortcuts = ShortcutCenter.shared

    var body: some View {
        let _ = shortcuts.revision
        HStack(spacing: 12) {
            WidgetCard {
                VStack(alignment: .leading, spacing: 7) {
                    ToolTileHeader(symbol: "camera.viewfinder", title: "Screenshot")
                    HStack(spacing: 6) {
                        NotchBigButton(symbol: "rectangle.dashed", title: "Area", detail: key("capture.area")) { tool.screenshot(.area) }
                        NotchBigButton(symbol: "macwindow", title: "Window", detail: key("capture.window")) { tool.screenshot(.window) }
                        NotchBigButton(symbol: "display", title: "Screen", detail: key("capture.screen")) { tool.screenshot(.screen) }
                    }
                    Spacer(minLength: 0)
                    VStack(spacing: 4) {
                        NotchToggle(title: "Copy to the clipboard too", isOn: $settings.captureCopyToClipboard)
                        NotchToggle(title: "Shadow on window shots", isOn: $settings.captureWindowShadow)
                        NotchToggle(title: "Shelve ⌘⇧3/4/5 shots too", isOn: $settings.captureWatchScreenshots,
                                    help: "Screenshots taken with macOS's own shortcuts go on the shelf too")
                    }
                }
            }
            WidgetCard {
                VStack(alignment: .leading, spacing: 7) {
                    ToolTileHeader(symbol: "record.circle", title: "Record")
                    if let started = tool.recordingStarted {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            NotchBigButton(symbol: "stop.fill",
                                           title: "Stop  \(ScreenCaptureTool.elapsed(since: started, now: context.date))",
                                           tint: .accentColor, action: tool.stopRecording)
                        }
                    } else {
                        HStack(spacing: 6) {
                            NotchBigButton(symbol: "rectangle.dashed", title: "Area", detail: key("capture.recordArea")) { tool.startRecording(.area) }
                            NotchBigButton(symbol: "macwindow", title: "Window") { tool.startRecording(.window) }
                            NotchBigButton(symbol: "display", title: "Screen", detail: key("capture.recordScreen")) { tool.startRecording(.screen) }
                        }
                    }
                    Spacer(minLength: 0)
                    VStack(spacing: 4) {
                        NotchToggle(title: "Record the Mac's sound", isOn: $settings.captureSystemAudio)
                        if #available(macOS 15.0, *) {
                            NotchToggle(title: "Record my microphone", isOn: $settings.captureMicrophone)
                            NotchToggle(title: "Highlight clicks", isOn: $settings.captureShowClicks)
                        }
                        NotchToggle(title: "Smaller files (HEVC)", isOn: $settings.captureHEVC,
                                    help: "HEVC files are about half the size; H.264 plays everywhere")
                    }
                }
            }
            WidgetCard {
                VStack(alignment: .leading, spacing: 7) {
                    ToolTileHeader(symbol: "clock", title: "Recent") {
                        Button { NSWorkspace.shared.open(Paths.captures) } label: {
                            Image(systemName: "folder").font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.6))
                        .help("Show the captures folder")
                    }
                    if tool.recent.isEmpty {
                        Spacer(minLength: 0)
                        Text(tool.lastError ?? "Screenshots and recordings show here, ready to drag.")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                        Spacer(minLength: 0)
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                            ForEach(tool.recent, id: \.self) { url in RecentCapture(url: url) }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .onAppear { tool.loadRecent() }
    }

    private func key(_ id: String) -> String? { shortcuts.shortcut(for: id)?.display }
}

private struct RecentCapture: View {
    let url: URL
    @LocalState private var hovering = false

    var body: some View {
        FileThumbnail(url: url, size: 40)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hovering ? 0.12 : 0.04)))
            .overlay(alignment: .bottomTrailing) {
                if url.pathExtension.lowercased() == "mov" {
                    Image(systemName: "video.fill").font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white).padding(3)
                        .background(Circle().fill(Color.black.opacity(0.6))).padding(3)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
            .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
            .help("\(url.lastPathComponent)\nDrag it anywhere, or double-click to open")
    }
}

// MARK: - Windows

struct WindowsTabView: View {
    @ObservedObject var tool: WindowSnapTool
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var shortcuts = ShortcutCenter.shared
    @LocalState private var hovered: SnapZone?
    private let rows: [[SnapZone]] = [
        [.leftHalf, .rightHalf, .topHalf, .bottomHalf, .maximize],
        [.topLeft, .topRight, .bottomLeft, .bottomRight, .center],
        [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds],
    ]

    var body: some View {
        let _ = shortcuts.revision
        HStack(spacing: 12) {
            WidgetCard {
                VStack(alignment: .leading, spacing: 7) {
                    ToolTileHeader(symbol: "rectangle.split.2x1", title: "Move the front window") {
                        Text(hoverLine)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    ForEach(rows.indices, id: \.self) { row in
                        HStack(spacing: 6) {
                            ForEach(rows[row]) { zone in
                                Button { tool.snapFocusedWindow(to: zone) } label: {
                                    SnapGlyph(zone: zone, height: 32)
                                        .opacity(hovered == nil || hovered == zone ? 1 : 0.7)
                                }
                                .buttonStyle(.plain)
                                .onHover { hovered = $0 ? zone : (hovered == zone ? nil : hovered) }
                                .help(zone.title)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Button(action: tool.restoreFocusedWindow) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward").font(.system(size: 9, weight: .bold))
                            Text("Put it back to its size before snapping").font(.system(size: 10, weight: .semibold))
                            if let key = shortcuts.shortcut(for: "snap.restore")?.display {
                                Text(key).font(.system(size: 9, weight: .medium)).opacity(0.5)
                            }
                        }
                        .foregroundStyle(.white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)
            .layoutPriority(1)
            WidgetCard {
                VStack(alignment: .leading, spacing: 7) {
                    ToolTileHeader(symbol: "slider.horizontal.3", title: "Options")
                    NotchToggle(title: "Snap windows dragged to an edge", isOn: $settings.snapByDragging)
                    NotchToggle(title: "Restore size when dragged away", isOn: $settings.snapRestoreOnDrag,
                                help: "A snapped window gets its earlier size back when you drag it off its spot")
                    HStack(spacing: 6) {
                        Text("Gap between windows")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer(minLength: 4)
                        stepButton("minus") { settings.snapGap = max(0, settings.snapGap - 2) }
                        Text("\(settings.snapGap) pt")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(width: 34)
                        stepButton("plus") { settings.snapGap = min(40, settings.snapGap + 2) }
                    }
                    .frame(height: 17)
                    if settings.snapByDragging && WindowSnapTool.systemTilingIsOn {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9)).foregroundStyle(.orange)
                            Text("macOS tiles dragged windows too. Turn that off in Desktop & Dock.")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.6))
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Open") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                        }
                    }
                    Spacer(minLength: 0)
                    SettingsLink(title: "Keyboard shortcuts in Settings")
                }
            }
            .frame(width: 250)
        }
    }

    private var hoverLine: String {
        guard let hovered else { return "⌃⌥ + arrows and letters" }
        if let key = shortcuts.shortcut(for: "snap.\(hovered.rawValue)")?.display { return "\(hovered.title)  \(key)" }
        return hovered.title
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold))
                .frame(width: 18, height: 16)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
    }
}

// MARK: - Dictation

struct DictationTabView: View {
    @ObservedObject var tool: DictationTool
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var shortcuts = ShortcutCenter.shared
    @LocalState private var holding = false
    @LocalState private var copied: String?

    var body: some View {
        let _ = shortcuts.revision
        HStack(spacing: 12) {
            WidgetCard {
                HStack(alignment: .top, spacing: 14) {
                    micButton
                    VStack(alignment: .leading, spacing: 4) {
                        Text(statusLine)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        if let shortcut = shortcuts.shortcut(for: DictationTool.shortcutID) {
                            Text("Hold \(shortcut.display) anywhere and speak, or tap it to start and again to stop.")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.5))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if tool.phase == .listening && !tool.transcript.isEmpty {
                            Text(tool.transcript)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(4)
                                .truncationMode(.head)
                                .padding(.top, 2)
                        }
                        Spacer(minLength: 0)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 4)
            }
            .frame(width: 250)
            WidgetCard {
                VStack(alignment: .leading, spacing: 6) {
                    ToolTileHeader(symbol: "clock", title: "Recent")
                    if tool.recent.isEmpty {
                        Spacer(minLength: 0)
                        Text("What you dictate shows here until NotchShelf quits. Click a line to copy it.")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        Spacer(minLength: 0)
                    } else {
                        ForEach(tool.recent.prefix(4), id: \.self) { text in
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(text, forType: .string)
                                copied = text
                            } label: {
                                HStack(spacing: 6) {
                                    Text(text)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.82))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 4)
                                    Image(systemName: copied == text ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.5))
                                }
                                .padding(.horizontal, 7)
                                .frame(height: 24)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.06)))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(text)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            WidgetCard {
                VStack(alignment: .leading, spacing: 7) {
                    ToolTileHeader(symbol: "slider.horizontal.3", title: "Options")
                    HStack(spacing: 6) {
                        Text("Language").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                        Spacer(minLength: 4)
                        Menu {
                            Button("Same as the Mac") { settings.dictationLanguage = "" }
                            Divider()
                            ForEach(DictationLanguages.all, id: \.identifier) { locale in
                                Button(DictationLanguages.name(locale)) { settings.dictationLanguage = locale.identifier }
                            }
                        } label: {
                            Text(languageName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    .frame(height: 17)
                    NotchToggle(title: "Type where the cursor is",
                                isOn: Binding(get: { !settings.dictationCopyOnly }, set: { settings.dictationCopyOnly = !$0 }),
                                help: "Off: the words are only copied to the clipboard")
                    NotchToggle(title: "Show the words in the notch", isOn: $settings.dictationShowText)
                    Spacer(minLength: 0)
                    SettingsLink(title: "Change the shortcut in Settings")
                }
            }
            .frame(width: 220)
        }
    }

    private var micButton: some View {
        ZStack {
            Circle().fill(tool.isActive ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.12))
            Circle()
                .stroke(Color.accentColor.opacity(0.5), lineWidth: 4)
                .scaleEffect(1 + CGFloat(tool.level) * 0.35)
                .opacity(tool.phase == .listening ? 1 : 0)
            Image(systemName: tool.phase == .finishing ? "ellipsis" : "mic.fill")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: 64, height: 64)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !holding else { return }
                holding = true
                tool.begin()
            }
            .onEnded { _ in
                holding = false
                tool.finish()
            })
        .help("Hold to talk")
    }

    private var languageName: String {
        settings.dictationLanguage.isEmpty ? "Same as the Mac" : DictationLanguages.name(Locale(identifier: settings.dictationLanguage))
    }

    private var statusLine: String {
        switch tool.phase {
        case .idle: return tool.lastError ?? "Hold the button and speak"
        case .preparing(let progress):
            if let progress { return "Getting ready… \(Int(progress * 100))%" }
            return "Starting…"
        case .listening: return "Listening…"
        case .finishing: return "Finishing…"
        }
    }
}

enum DictationLanguages {
    static let all: [Locale] = SFSpeechRecognizer.supportedLocales().sorted { name($0) < name($1) }
    static func name(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }
}

// MARK: - Meeting

struct MeetingTabView: View {
    @ObservedObject var tool: MeetingTool
    @ObservedObject private var shortcuts = ShortcutCenter.shared
    /// The call's emoji, while React has opened them in place of the buttons.
    @LocalState private var reactions: [String]?

    var body: some View {
        let _ = shortcuts.revision
        // The call takes the whole tab; its options are in Settings › Tools.
        HStack(spacing: 12) {
            WidgetCard {
                if let call = tool.call {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            MeetingAppIcon(app: call.app, size: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(call.app.name).font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    Text("On a call · \(ScreenCaptureTool.elapsed(since: call.started, now: context.date))")
                                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.green.opacity(0.9))
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        let compact = !call.app.actions.isEmpty
                        HStack(spacing: 8) {
                            NotchBigButton(symbol: call.muted == true ? "mic.slash.fill" : "mic.fill",
                                           title: call.muted == true ? "Unmute" : call.muted == false ? "Mute" : "Mute or unmute",
                                           detail: compact ? nil : key("meeting.mute") ?? call.app.mute?.display,
                                           tint: call.muted == true ? .red : .white, height: compact ? 56 : 64,
                                           enabled: call.app.canMute, action: tool.toggleMute)
                            NotchBigButton(symbol: call.cameraOn == false ? "video.slash.fill" : "video.fill",
                                           title: call.cameraOn == false ? "Start video" : call.cameraOn == true ? "Stop video" : "Camera",
                                           detail: compact ? nil : key("meeting.camera") ?? call.app.camera?.display,
                                           tint: call.cameraOn == false ? .red : .white, height: compact ? 56 : 64,
                                           enabled: call.app.canSwitchCamera, action: tool.toggleCamera)
                        }
                        // More of what the call app offers: adding people, sharing the screen…
                        if compact, let choices = reactions {
                            // React's emoji, in place of the buttons: the one picked is sent.
                            MeetingReactionRow(choices: choices, close: { reactions = nil }) { emoji in
                                reactions = nil
                                tool.react(emoji)
                            }
                            // Back to the buttons when the notch closes.
                            .onDisappear { reactions = nil }
                        } else if compact {
                            HStack(spacing: 6) {
                                ForEach(call.app.actions) { action in
                                    MeetingActionButton(action: action, isOn: tool.activeActions.contains(action.id)) {
                                        if action.picksReaction { reactions = tool.reactionChoices() } else { tool.perform(action) }
                                    }
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ToolTileHeader(symbol: "video.fill", title: "No call right now")
                        Text("When one of these apps uses the microphone, mute and camera buttons appear here and beside the notch.")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            ForEach(MeetingApp.catalogue, id: \.name) { app in
                                VStack(spacing: 3) {
                                    MeetingAppIcon(app: app, size: 26)
                                    Text(app.name.replacingOccurrences(of: "Microsoft ", with: ""))
                                        .font(.system(size: 8.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.6))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func key(_ id: String) -> String? { shortcuts.shortcut(for: id)?.display }
}

/// The emoji a call offers as reactions, in a row in the notch, with a way back to the buttons.
struct MeetingReactionRow: View {
    let choices: [String]
    let close: () -> Void
    let send: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ReactionKey(help: "Back to the buttons", action: close) {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: 34)
            ForEach(choices, id: \.self) { emoji in
                ReactionKey(help: "Send \(emoji)", action: { send(emoji) }) {
                    Text(emoji).font(.system(size: 21))
                }
            }
        }
    }
}

private struct ReactionKey<Label: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let label: Label
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.white.opacity(hovering ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .scaleEffect(hovering ? 1.06 : 1)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// A small button for something more the call app offers. Ending the call is red.
struct MeetingActionButton: View {
    let action: MeetingAction
    /// For something that stays on, like captions: lit while it's on.
    var isOn = false
    let perform: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: perform) {
            VStack(spacing: 3) {
                Image(systemName: action.symbol(on: isOn))
                    .font(.system(size: 13, weight: .semibold)).frame(height: 16)
                Text(action.title(on: isOn)).font(.system(size: 9.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(action.endsCall || stops ? Color.white : isOn ? Color.black.opacity(0.85) : Color.white.opacity(0.88))
        .onHover { hovering = $0 }
        .help(action.endsCall ? "End the call" : stops ? action.title(on: true)
              : isOn ? "Turn \(action.title.lowercased()) off" : action.title)
    }

    /// While on, the button stops it (Stop Sharing): shown in the purple macOS uses for sharing.
    private var stops: Bool { isOn && action.onTitle != nil }

    private var background: Color {
        if action.endsCall { return Color.red.opacity(hovering ? 0.95 : 0.8) }
        if stops { return Color.purple.opacity(hovering ? 0.95 : 0.8) }
        if isOn { return Color.white.opacity(hovering ? 1 : 0.9) }
        return Color.white.opacity(hovering ? 0.15 : 0.08)
    }
}

/// The meeting app's own icon when it's installed, else the icon that ships with NotchShelf.
struct MeetingAppIcon: View {
    let app: MeetingApp
    let size: CGFloat

    var body: some View {
        if let icon = Self.icon(for: app) {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: app.inBrowser ? "globe" : "video.fill")
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size * 0.22).fill(Color.white.opacity(0.1)))
        }
    }

    @MainActor private static var cache: [String: NSImage?] = [:]

    @MainActor static func icon(for app: MeetingApp) -> NSImage? {
        if let cached = cache[app.name] { return cached }
        // The installed app's own icon matches the version on this Mac. Google Meet has no app.
        let url = app.inBrowser ? nil : app.bundlePrefixes.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
        let icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? app.bundledIcon.flatMap { name in bundledIconURL(name).flatMap(NSImage.init(contentsOf:)) }
        cache[app.name] = icon
        return icon
    }

    /// In the app, Contents/Resources/MeetingIcons; when run from the build folder, the
    /// project's Resources/MeetingIcons.
    static func bundledIconURL(_ name: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "MeetingIcons") { return url }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/MeetingIcons/\(name).png")
        return FileManager.default.fileExists(atPath: source.path) ? source : nil
    }
}
