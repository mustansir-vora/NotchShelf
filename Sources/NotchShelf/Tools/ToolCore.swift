import Combine
import SwiftUI

/// How urgent a live activity is. The closed notch shows the most urgent one; HUDs and file
/// drags always come first.
enum ActivityPriority {
    static let recording = 100
    static let call = 90
    /// A coding agent that just finished, shown for a few seconds.
    static let agentFinished = 75
    static let timer = 70
    /// A file job the user started, such as a video export.
    static let fileJob = 65
    static let agentNeedsYou = 60
    static let media = 50
    static let agentWorking = 40
    static let stats = 20
    static let shelf = 10
}

/// Something a tool shows in the closed notch: one piece on each side of the camera.
struct LiveActivity: Equatable {
    enum Piece: Equatable {
        case symbol(String, Color, pulse: Bool = false)
        case text(String, Color)
        /// A progress ring, 0…1.
        case ring(Double, Color)
        case dot(Color, pulse: Bool)
    }

    var toolID: String
    var priority: Int
    var leading: Piece
    var trailing: Piece
    /// Width of each side. Leave nil for an icon-sized side; text such as "24:59" needs more.
    var sideWidth: CGFloat? = nil
}

/// A module that can be switched on and off in Settings › Tools. A tool starts when it's
/// switched on and stops completely when it's switched off: nothing of it runs in between.
@MainActor
class NotchTool: ObservableObject, Identifiable {
    let id: String
    let title: String
    let symbol: String
    let summary: String

    /// What macOS has to allow before the tool can work.
    var permissions: [PermissionKind] { [] }
    /// What the tool shows in the closed notch, if anything.
    @Published var liveActivity: LiveActivity?
    @Published private(set) var isRunning = false
    /// Whether the tool's tile is on screen. Some tools only sample while it is.
    @Published var isVisible = false {
        didSet { if isVisible != oldValue { visibilityChanged() } }
    }

    init(id: String, title: String, symbol: String, summary: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.summary = summary
    }

    /// Subclasses start their work here and call super.
    func start() { isRunning = true }
    /// Subclasses stop everything here and call super.
    func stop() {
        isRunning = false
        liveActivity = nil
    }
    func visibilityChanged() {}
    /// Called on every settings change while the tool runs.
    func settingsChanged() {}
    /// Called when the user switches the tool off (not when the app quits).
    func switchedOff() {}
    /// The tool's tile in the notch's Tools tab.
    func makePanel() -> AnyView { AnyView(EmptyView()) }
    /// Options shown under the tool's switch in Settings.
    func makeSettings() -> AnyView? { nil }
}

/// Owns every tool, starts and stops them with their switches, and collects what they want
/// to show in the closed notch.
@MainActor
final class ToolCenter: ObservableObject {
    static let shared = ToolCenter()

    let focusTimer = FocusTimerTool()
    let stats = SystemStatsTool()
    let agents = AgentStatusTool()
    private(set) lazy var tools: [NotchTool] = [focusTimer, stats, agents]

    /// Live activities of the running tools.
    @Published private(set) var activities: [LiveActivity] = []
    private var cancellables: [AnyCancellable] = []
    private let settings = AppSettings.shared

    func start() {
        ShortcutCenter.shared.register(.init(
            id: "focus.toggle", title: "Start or pause the focus timer", defaultShortcut: nil,
            isActive: { [weak self] in self?.focusTimer.isRunning ?? false },
            handler: { [weak self] in self?.focusTimer.toggle() }))
        cancellables = tools.map { tool in
            tool.$liveActivity
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.collect() }
        }
        sync()
    }

    func isEnabled(_ tool: NotchTool) -> Bool { settings.enabledTools.contains(tool.id) }

    var enabledTools: [NotchTool] { tools.filter(isEnabled) }

    func setEnabled(_ tool: NotchTool, _ on: Bool) {
        var ids = settings.enabledTools.filter { $0 != tool.id }
        if on { ids.append(tool.id) }
        settings.enabledTools = tools.map(\.id).filter(ids.contains)
        Haptics.play(.alignment)
        if !on { tool.switchedOff() }
        sync()
    }

    /// Starts tools that are switched on and stops the rest. Runs on every settings change.
    func sync() {
        for tool in tools {
            let wanted = isEnabled(tool)
            if wanted && !tool.isRunning {
                tool.start()
            } else if !wanted && tool.isRunning {
                tool.stop()
            } else if wanted {
                tool.settingsChanged()
            }
        }
        ShortcutCenter.shared.refresh()
        collect()
    }

    /// The most urgent live activity among the running tools.
    var topActivity: LiveActivity? { activities.max { $0.priority < $1.priority } }

    // MARK: File jobs

    /// A long file job (video export, GIF), shown as a progress ring beside the notch.
    private var job: LiveActivity?

    /// Shows a job's progress (0…1), or clears it with nil.
    func setJobProgress(_ progress: Double?, symbol: String = "gearshape.2.fill") {
        job = progress.map {
            LiveActivity(toolID: "fileJob", priority: ActivityPriority.fileJob,
                         leading: .symbol(symbol, .white.opacity(0.85)),
                         trailing: .ring($0, .cyan))
        }
        collect()
    }

    private func collect() {
        var list = tools.compactMap { $0.isRunning ? $0.liveActivity : nil }
        if let job { list.append(job) }
        if list != activities { activities = list }
    }
}
