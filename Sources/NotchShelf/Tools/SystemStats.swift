import Darwin
import Foundation
import SwiftUI

/// One reading of the Mac's load.
struct SystemSample: Equatable {
    /// CPU busy fraction across all cores, 0…1.
    var cpu: Double
    var memoryUsed: UInt64
    var memoryTotal: UInt64
    /// Bytes per second over every interface except loopback.
    var downRate: Double
    var upRate: Double
    var diskFree: Int64
    var diskTotal: Int64

    var memoryFraction: Double { memoryTotal == 0 ? 0 : Double(memoryUsed) / Double(memoryTotal) }
    var diskUsedFraction: Double { diskTotal == 0 ? 0 : 1 - Double(diskFree) / Double(diskTotal) }
}

/// Reads CPU, memory, network and disk figures from the kernel. Rates and CPU use come from
/// the difference between two readings, so the first reading reports them as zero.
final class SystemSampler {
    private var lastCPU: (busy: UInt64, total: UInt64)?
    private var lastNet: (down: UInt64, up: UInt64, at: TimeInterval)?

    func sample(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> SystemSample {
        var cpu = 0.0
        if let ticks = Self.cpuTicks() {
            if let last = lastCPU, ticks.total > last.total {
                cpu = Double(ticks.busy &- last.busy) / Double(ticks.total - last.total)
            }
            lastCPU = ticks
        }
        var down = 0.0, up = 0.0
        if let bytes = Self.networkBytes() {
            if let last = lastNet, time > last.at {
                let seconds = time - last.at
                // Counters can go backwards when an interface disappears; count that as zero.
                down = bytes.down >= last.down ? Double(bytes.down - last.down) / seconds : 0
                up = bytes.up >= last.up ? Double(bytes.up - last.up) / seconds : 0
            }
            lastNet = (bytes.down, bytes.up, time)
        }
        let disk = Self.disk()
        return SystemSample(cpu: max(0, min(1, cpu)), memoryUsed: Self.memoryUsed(),
                            memoryTotal: ProcessInfo.processInfo.physicalMemory,
                            downRate: down, upRate: up, diskFree: disk.free, diskTotal: disk.total)
    }

    /// Busy and total CPU ticks summed over all cores since boot.
    static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var busy: UInt64 = 0, total: UInt64 = 0
        for cpu in 0..<Int(count) {
            let base = cpu * Int(CPU_STATE_MAX)
            func ticks(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[base + Int(state)])) }
            let used = ticks(CPU_STATE_USER) + ticks(CPU_STATE_SYSTEM) + ticks(CPU_STATE_NICE)
            busy += used
            total += used + ticks(CPU_STATE_IDLE)
        }
        return (busy, total)
    }

    /// Memory in use as Activity Monitor counts it: app memory, wired and compressed.
    static func memoryUsed() -> UInt64 {
        var stats = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let page = UInt64(vm_kernel_page_size)
        let anonymous = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let app = anonymous > purgeable ? anonymous - purgeable : 0
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
    }

    /// Bytes received and sent since boot over every interface except loopback (64-bit counters).
    static func networkBytes() -> (down: UInt64, up: UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return nil }
        var down: UInt64 = 0, up: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if message.ifm_flags & IFF_LOOPBACK == 0 {
                        down += message.ifm_data.ifi_ibytes
                        up += message.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return (down, up)
    }

    static func disk() -> (free: Int64, total: Int64) {
        let values = try? URL(fileURLWithPath: "/").resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        return (values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeTotalCapacity ?? 0))
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var value = bytesPerSecond
        var unit = 0
        while value >= 1000 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return unit == 0 || value >= 100 ? "\(Int(value.rounded())) \(units[unit])"
                                         : String(format: "%.1f %@", value, units[unit])
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .memory)
    }
}

/// CPU, memory, network and disk at a glance, optionally with CPU beside the notch. It
/// samples once a second, and only while its tile is on screen or its notch readout is on.
@MainActor
final class SystemStatsTool: NotchTool {
    @Published private(set) var sample: SystemSample?
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var downHistory: [Double] = []
    private let sampler = SystemSampler()
    private var timer: Timer?
    private let settings = AppSettings.shared
    static let historyLength = 60

    init() {
        super.init(id: "systemStats", title: "System stats", symbol: "gauge.with.dots.needle.50percent",
                   summary: "CPU, memory, network and disk, with an optional CPU readout beside the notch.")
    }

    override func start() {
        super.start()
        updateSampling()
    }

    override func stop() {
        timer?.invalidate()
        timer = nil
        super.stop()
    }

    override func visibilityChanged() { updateSampling() }
    override func settingsChanged() { updateSampling() }

    var isSampling: Bool { timer != nil }

    private func updateSampling() {
        let wanted = isRunning && (isVisible || settings.statsShowInNotch)
        if wanted && timer == nil {
            takeSample()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.takeSample() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !wanted, let timer {
            timer.invalidate()
            self.timer = nil
        }
        if !settings.statsShowInNotch, liveActivity != nil { liveActivity = nil }
    }

    func takeSample() {
        let next = sampler.sample()
        sample = next
        cpuHistory = Array((cpuHistory + [next.cpu]).suffix(Self.historyLength))
        downHistory = Array((downHistory + [next.downRate]).suffix(Self.historyLength))
        if settings.statsShowInNotch {
            let activity = LiveActivity(toolID: id, priority: ActivityPriority.stats,
                                        leading: .symbol("cpu", .white.opacity(0.85)),
                                        trailing: .text("\(Int((next.cpu * 100).rounded()))%", .white.opacity(0.9)),
                                        sideWidth: 46)
            if activity != liveActivity { liveActivity = activity }
        }
    }

    override func makePanel() -> AnyView { AnyView(SystemStatsPanel(stats: self)) }
    override func makeSettings() -> AnyView? { AnyView(SystemStatsSettings()) }
}

private struct SystemStatsPanel: View {
    @ObservedObject var stats: SystemStatsTool

    var body: some View {
        VStack(spacing: 7) {
            ToolTileHeader(symbol: "gauge.with.dots.needle.50percent", title: "System")
            if let sample = stats.sample {
                StatRow(label: "CPU", value: "\(Int((sample.cpu * 100).rounded()))%") {
                    Sparkline(values: stats.cpuHistory, ceiling: 1, tint: .green)
                }
                StatRow(label: "Memory",
                        value: "\(SystemSampler.bytes(Int64(sample.memoryUsed))) of \(SystemSampler.bytes(Int64(sample.memoryTotal)))") {
                    LevelBar(fraction: sample.memoryFraction, tint: .yellow)
                }
                StatRow(label: "Network",
                        value: "↓ \(SystemSampler.rate(sample.downRate))  ↑ \(SystemSampler.rate(sample.upRate))") {
                    Sparkline(values: stats.downHistory, ceiling: max(1, stats.downHistory.max() ?? 1), tint: .cyan)
                }
                StatRow(label: "Disk", value: "\(SystemSampler.bytes(sample.diskFree)) free") {
                    LevelBar(fraction: sample.diskUsedFraction, tint: .purple)
                }
            } else {
                Spacer()
            }
        }
    }
}

private struct StatRow<Graph: View>: View {
    let label: String
    let value: String
    @ViewBuilder var graph: Graph

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer(minLength: 4)
                Text(value)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }
            graph.frame(height: 9)
        }
        .frame(maxHeight: .infinity)
    }
}

private struct Sparkline: View {
    let values: [Double]
    let ceiling: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let count = SystemStatsTool.historyLength
            let step = geo.size.width / CGFloat(max(1, count - 1))
            let offset = CGFloat(count - values.count) * step
            let points = values.enumerated().map { index, value in
                CGPoint(x: offset + CGFloat(index) * step,
                        y: geo.size.height * (1 - CGFloat(min(1, value / ceiling))))
            }
            ZStack {
                if let first = points.first, let last = points.last {
                    Path { path in
                        path.move(to: CGPoint(x: first.x, y: geo.size.height))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: last.x, y: geo.size.height))
                    }
                    .fill(tint.opacity(0.18))
                    Path { path in
                        path.move(to: first)
                        points.dropFirst().forEach { path.addLine(to: $0) }
                    }
                    .stroke(tint, lineWidth: 1.2)
                }
            }
        }
    }
}

private struct LevelBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(tint).frame(width: geo.size.width * CGFloat(max(0, min(1, fraction))))
            }
        }
        .frame(height: 5)
        .frame(maxHeight: .infinity)
    }
}

private struct SystemStatsSettings: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Toggle("Show CPU use beside the notch", isOn: $settings.statsShowInNotch)
        Text("Samples once a second, only while the tile is open or the readout is on.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
