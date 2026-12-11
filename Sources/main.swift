import AppKit
import Combine
import Darwin
import SwiftUI

// MARK: - Snapshot model

struct Snapshot {
    var cpu: Double? = nil
    var gpu: Double? = nil
    var renderer: Double? = nil
    var tiler: Double? = nil
    var gpuMemoryBytes: Double? = nil
    var memUsedGiB: Double? = nil
    var memTotalGiB: Double? = nil
    var memPercent: Double? = nil
    var memWiredGiB: Double? = nil
    var memActiveGiB: Double? = nil
    var memInactiveGiB: Double? = nil
    var memCompressedGiB: Double? = nil
    var memFreeGiB: Double? = nil
    var diskPercent: Double? = nil
    var diskUsedGiB: Double? = nil
    var diskFreeGiB: Double? = nil
    var diskTotalGiB: Double? = nil
    var netDown: Double? = nil
    var netUp: Double? = nil
    var tempP: Double? = nil
    var tempE: Double? = nil
    var tempGpu: Double? = nil
    var tempMax: Double? = nil
    var batteryC: Double? = nil
    var chipError: String? = nil
    var load1: Double? = nil
    var load5: Double? = nil
    var load15: Double? = nil
    var pCore: Double? = nil
    var eCore: Double? = nil
    var thermal: String? = nil
    var memOtherGiB: Double? = nil
    var rxTotalBytes: Double? = nil
    var txTotalBytes: Double? = nil
    var hostname: String = ""
    var uptime: TimeInterval = 0
    var sampledAt: Date = Date()
}

// MARK: - Shared state

final class Monitor: ObservableObject {
    @Published var snapshot = Snapshot(uptime: 0, sampledAt: Date())
    @Published var cpuHistory: [Double] = []
    @Published var gpuHistory: [Double] = []
    @Published var netInHistory: [Double] = []
    @Published var netOutHistory: [Double] = []

    private let queue = DispatchQueue(label: "sysmon.sampler", qos: .utility)
    private var timer: Timer?
    private var previousCPU: [UInt32] = []
    private var previousNet: (rx: Double, tx: Double, at: Double)?
    private var lastSMC: Snapshot?
    private var lastSMCAt = Date.distantPast
    private var lastBatteryAt = Date.distantPast
    private var lastThermal: String?
    private var lastThermalAt = Date.distantPast

    private let supportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SysMon", isDirectory: true)
    }()
    private lazy var keysPath = supportDirectory.appendingPathComponent("smc-keys.txt")
    private lazy var logPath = supportDirectory.appendingPathComponent("latest.json")

    // MARK: lifecycle

    func start() {
        try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.sample()
            DispatchQueue.main.async {
                self.snapshot = snapshot
                self.push(&self.cpuHistory, snapshot.cpu)
                self.push(&self.gpuHistory, snapshot.gpu)
                self.push(&self.netInHistory, snapshot.netDown)
                self.push(&self.netOutHistory, snapshot.netUp)
                self.writeLog(snapshot)
            }
        }
    }

    private func push(_ series: inout [Double], _ value: Double?) {
        guard let value else { return }
        series.append(value)
        if series.count > 40 { series.removeFirst(series.count - 40) }
    }

    private func writeLog(_ snapshot: Snapshot) {
        var json: [String: Any] = ["sampledAt": ISO8601DateFormatter().string(from: snapshot.sampledAt)]
        func put(_ key: String, _ value: Double?) { if let value { json[key] = (value * 10).rounded() / 10 } }
        put("cpu", snapshot.cpu)
        put("gpu", snapshot.gpu)
        put("memPercent", snapshot.memPercent)
        put("diskPercent", snapshot.diskPercent)
        put("netDown", snapshot.netDown)
        put("netUp", snapshot.netUp)
        put("tempP", snapshot.tempP)
        put("tempE", snapshot.tempE)
        put("tempGpu", snapshot.tempGpu)
        put("tempMax", snapshot.tempMax)
        put("battery", snapshot.batteryC)
        put("pCore", snapshot.pCore)
        put("eCore", snapshot.eCore)
        put("memOther", snapshot.memOtherGiB)
        put("rxTotal", snapshot.rxTotalBytes)
        put("txTotal", snapshot.txTotalBytes)
        json["thermal"] = snapshot.thermal
        json["chipError"] = snapshot.chipError
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: logPath, options: .atomic)
    }

    // MARK: sampling

    private func sample() -> Snapshot {
        var snapshot = Snapshot(uptime: ProcessInfo.processInfo.systemUptime, sampledAt: Date())

        let loads = Monitor.loadAverages()
        snapshot.load1 = loads.0
        snapshot.load5 = loads.1
        snapshot.load15 = loads.2
        let cpu = cpuUsage()
        snapshot.cpu = cpu.total
        snapshot.pCore = cpu.p
        snapshot.eCore = cpu.e
        snapshot.hostname = ProcessInfo.processInfo.hostName

        let gpu = gpuStats()
        snapshot.gpu = gpu?.usage
        snapshot.renderer = gpu?.renderer
        snapshot.tiler = gpu?.tiler
        snapshot.gpuMemoryBytes = gpu?.memory

        let memory = memoryUsage()
        snapshot.memUsedGiB = memory.used
        snapshot.memTotalGiB = memory.total
        snapshot.memPercent = memory.percent
        snapshot.memWiredGiB = memory.wired
        snapshot.memActiveGiB = memory.active
        snapshot.memInactiveGiB = memory.inactive
        snapshot.memCompressedGiB = memory.compressed
        snapshot.memFreeGiB = memory.free
        snapshot.memOtherGiB = memory.other

        let disk = diskUsage()
        snapshot.diskPercent = disk.percent
        snapshot.diskUsedGiB = disk.used
        snapshot.diskFreeGiB = disk.free
        snapshot.diskTotalGiB = disk.total

        let net = networkRates()
        snapshot.netDown = net?.down
        snapshot.netUp = net?.up
        snapshot.rxTotalBytes = net?.rxTotal
        snapshot.txTotalBytes = net?.txTotal

        if Date().timeIntervalSince(lastSMCAt) > 4 {
            lastSMCAt = Date()
            lastSMC = readSMCTemperatures()
        }
        if Date().timeIntervalSince(lastThermalAt) > 10 {
            lastThermalAt = Date()
            lastThermal = readThermal()
        }
        snapshot.thermal = lastThermal

        if let lastSMC {
            snapshot.tempP = lastSMC.tempP
            snapshot.tempE = lastSMC.tempE
            snapshot.tempGpu = lastSMC.tempGpu
            snapshot.tempMax = lastSMC.tempMax
            snapshot.chipError = lastSMC.chipError
        }
        if Date().timeIntervalSince(lastBatteryAt) > 10 {
            lastBatteryAt = Date()
            snapshot.batteryC = readBatteryTemperature()
        } else {
            snapshot.batteryC = self.snapshot.batteryC
        }
        return snapshot
    }

    private static func loadAverages() -> (Double?, Double?, Double?) {
        var load = [Double](repeating: 0, count: 3)
        let count = getloadavg(&load, 3)
        guard count > 0 else { return (nil, nil, nil) }
        return (load[0], count > 1 ? load[1] : nil, count > 2 ? load[2] : nil)
    }

    private static let performanceLevels: (p: Int, e: Int)? = {
        func intValue(_ name: String) -> Int? {
            var value = 0
            var size = MemoryLayout<Int>.size
            guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
            return value
        }
        guard let p = intValue("hw.perflevel0.logicalcpu"),
              let e = intValue("hw.perflevel1.logicalcpu"), p > 0, e > 0 else { return nil }
        return (p, e)
    }()

    private func cpuUsage() -> (total: Double?, p: Double?, e: Double?) {
        var cpuInfo: processor_info_array_t?
        var cpuInfoCount: mach_msg_type_number_t = 0
        var cpuCount: natural_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &cpuInfoCount) == KERN_SUCCESS,
              let info = cpuInfo else { return (nil, nil, nil) }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(cpuInfoCount) * vm_size_t(MemoryLayout<integer_t>.size))
        }
        let count = Int(cpuCount) * Int(CPU_STATE_MAX)
        var current = [UInt32](repeating: 0, count: count)
        for index in 0..<count { current[index] = UInt32(bitPattern: info[index]) }
        defer { previousCPU = current }
        guard previousCPU.count == count else { return (nil, nil, nil) }
        var busy: Double = 0
        var total: Double = 0
        var cores: [Double] = []
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * Int(CPU_STATE_MAX)
            let user = Double(current[base + Int(CPU_STATE_USER)] &- previousCPU[base + Int(CPU_STATE_USER)])
            let nice = Double(current[base + Int(CPU_STATE_NICE)] &- previousCPU[base + Int(CPU_STATE_NICE)])
            let system = Double(current[base + Int(CPU_STATE_SYSTEM)] &- previousCPU[base + Int(CPU_STATE_SYSTEM)])
            let idle = Double(current[base + Int(CPU_STATE_IDLE)] &- previousCPU[base + Int(CPU_STATE_IDLE)])
            let coreBusy = user + nice + system
            let coreTotal = coreBusy + idle
            if coreTotal > 0 { cores.append(max(0, min(100, coreBusy / coreTotal * 100))) } else { cores.append(0) }
            busy += coreBusy
            total += coreTotal
        }
        guard total > 0 else { return (nil, nil, nil) }
        let overall = max(0, min(100, busy / total * 100))
        var pValue: Double?
        var eValue: Double?
        if let levels = Monitor.performanceLevels, cores.count >= levels.p + levels.e {
            let pSlice = cores[0..<levels.p]
            let eSlice = cores[levels.p..<(levels.p + levels.e)]
            pValue = pSlice.reduce(0, +) / Double(pSlice.count)
            eValue = eSlice.reduce(0, +) / Double(eSlice.count)
        }
        return (overall, pValue, eValue)
    }

    private func readThermal() -> String? {
        let output = runProcess("/usr/bin/pmset", ["-g", "therm"])
        if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "unknown" }
        if let range = output.range(of: "CPU_Speed_Limit = ") {
            let digits = output[range.upperBound...].prefix { $0.isNumber }
            if let limit = Int(digits) { return limit >= 100 ? "normal" : "limited" }
        }
        if output.contains("No thermal warning level has been recorded") { return "normal" }
        return "unknown"
    }

    private struct GPUStats {
        var usage: Double
        var renderer: Double?
        var tiler: Double?
        var memory: Double?
    }

    private func gpuStats() -> GPUStats? {
        let output = runProcess("/usr/sbin/ioreg", ["-r", "-d", "1", "-w", "0", "-c", "IOAccelerator"])
        func number(_ pattern: String) -> Double? {
            guard let range = output.range(of: "\"\(pattern)\" = ") ?? output.range(of: "\"\(pattern)\"=") else { return nil }
            let tail = output[range.upperBound...]
            let digits = tail.prefix { $0.isNumber }
            return Double(digits)
        }
        guard let usage = number("Device Utilization %") else { return nil }
        return GPUStats(usage: usage,
                        renderer: number("Renderer Utilization %"),
                        tiler: number("Tiler Utilization %"),
                        memory: number("In use system memory"))
    }

    private struct MemoryStats {
        var used: Double? = nil
        var total: Double? = nil
        var percent: Double? = nil
        var wired: Double? = nil
        var active: Double? = nil
        var inactive: Double? = nil
        var compressed: Double? = nil
        var free: Double? = nil
        var other: Double? = nil
    }

    private func memoryUsage() -> MemoryStats {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        guard result == KERN_SUCCESS else { return MemoryStats(total: totalBytes / gib) }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = Double(pageSize)
        let wired = Double(stats.wire_count) * page
        let active = Double(stats.active_count) * page
        let inactive = Double(stats.inactive_count) * page
        let compressed = Double(stats.compressor_page_count) * page
        let free = Double(stats.free_count + stats.speculative_count) * page
        let used = active + wired + compressed
        let other = max(0, totalBytes - (active + wired + compressed + inactive + free))
        return MemoryStats(used: used / gib, total: totalBytes / gib,
                           percent: totalBytes > 0 ? used / totalBytes * 100 : nil,
                           wired: wired / gib, active: active / gib, inactive: inactive / gib,
                           compressed: compressed / gib, free: free / gib, other: other / gib)
    }

    private struct DiskStats {
        var percent: Double? = nil
        var used: Double? = nil
        var free: Double? = nil
        var total: Double? = nil
    }

    private func diskUsage() -> DiskStats {
        for path in ["/System/Volumes/Data", "/"] {
            var info = statfs()
            guard statfs(path, &info) == 0 else { continue }
            let blockSize = Double(info.f_bsize)
            let total = Double(info.f_blocks) * blockSize
            let free = Double(info.f_bavail) * blockSize
            guard total > 0 else { continue }
            return DiskStats(percent: (total - free) / total * 100,
                             used: (total - free) / gib, free: free / gib, total: total / gib)
        }
        return DiskStats()
    }

    private static let ignoredInterfaces: Set<String> = ["lo0", "gif0", "stf0", "bridge0", "ap1", "awdl0", "llw0", "anpi0", "anpi1", "anpi2"]

    private func networkRates() -> (down: Double, up: Double, rxTotal: Double, txTotal: Double)? {
        let output = runProcess("/usr/sbin/netstat", ["-ibn"])
        var rx: Double = 0
        var tx: Double = 0
        for line in output.split(separator: "\n") {
            let columns = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard columns.count >= 10, columns[2].hasPrefix("<Link") else { continue }
            let name = columns[0]
            if Monitor.ignoredInterfaces.contains(name) { continue }
            if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("vmenet") || name.hasPrefix("p2p") { continue }
            let tail = columns.suffix(7)
            guard tail.count == 7,
                  let ibytes = Double(tail[tail.startIndex + 2]),
                  let obytes = Double(tail[tail.startIndex + 5]) else { continue }
            rx += ibytes
            tx += obytes
        }
        let now = Date().timeIntervalSince1970
        defer { previousNet = (rx, tx, now) }
        guard let previous = previousNet, rx >= previous.rx, tx >= previous.tx else { return (0, 0, rx, tx) }
        let seconds = max(0.2, now - previous.at)
        return (max(0, (rx - previous.rx) / seconds), max(0, (tx - previous.tx) / seconds), rx, tx)
    }

    private func readSMCTemperatures() -> Snapshot {
        var result = Snapshot(uptime: ProcessInfo.processInfo.systemUptime, sampledAt: Date())
        guard let binary = Bundle.main.path(forResource: "smc-temp", ofType: nil) else {
            result.chipError = "no-helper"
            return result
        }
        let output = runProcess(binary, [keysPath.path])
        guard let data = output.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            result.chipError = "read-failed"
            return result
        }
        if let error = object["error"] as? String {
            result.chipError = error
            return result
        }
        func number(_ key: String) -> Double? {
            if let double = object[key] as? Double { return double }
            if let integer = object[key] as? Int { return Double(integer) }
            return nil
        }
        result.tempP = number("cpuP")
        result.tempE = number("cpuE")
        result.tempGpu = number("gpu")
        let candidates = [result.tempP, result.tempE, result.tempGpu].compactMap { $0 }
        result.tempMax = candidates.max()
        if candidates.isEmpty { result.chipError = "no-sensors" }
        return result
    }

    private func readBatteryTemperature() -> Double? {
        let output = runProcess("/usr/sbin/ioreg", ["-r", "-c", "AppleSmartBattery", "-d", "1", "-w", "0"])
        guard output.contains("\"BatteryInstalled\" = Yes") else { return nil }
        guard let range = output.range(of: "\"Temperature\" = ") else { return nil }
        let tail = output[range.upperBound...]
        guard let raw = Double(tail.prefix { $0.isNumber }) else { return nil }
        let celsius = raw / 100
        return celsius >= 0 && celsius <= 120 ? celsius : nil
    }
}

private let gib = 1_073_741_824.0

@discardableResult
func runProcess(_ path: String, _ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}

// MARK: - Popover panel

struct PanelView: View {
    @ObservedObject var monitor: Monitor
    var onQuit: () -> Void
    var onClose: () -> Void

    private var s: Snapshot { monitor.snapshot }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("系统状态").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(s.hostname).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .help("关闭面板（不退出程序）")
            }
            cpuSection
            gpuSection
            temperatureSection
            memorySection
            diskSection
            networkSection
            Divider()
            HStack {
                Text("运行 \(uptimeText) · \(timeText)").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Button("退出") { onQuit() }.buttonStyle(.borderless).font(.system(size: 10))
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        }
        .frame(width: 340)
    }

    private var timeText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: s.sampledAt)
    }

    private var uptimeText: String {
        let total = Int(s.uptime)
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分" }
        return "\(minutes) 分"
    }

    private func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(value.rounded()))%"
    }

    private func temp(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f°", value)
    }

    private func gibText(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f GB", value)
    }

    private func bytesText(_ value: Double?) -> String {
        guard let value, value >= 0 else { return "—" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = value
        var unit = 0
        while size >= 1024 && unit < units.count - 1 { size /= 1024; unit += 1 }
        let digits = unit == 0 || size >= 100 ? 0 : 1
        return String(format: "%.\(digits)f %@", size, units[unit])
    }

    private func rate(_ value: Double?) -> String {
        guard let value, value >= 0 else { return "—" }
        if value < 1024 { return "\(Int(value)) B/s" }
        if value < 1_048_576 { return String(format: "%.0f KB/s", value / 1024) }
        return String(format: "%.1f MB/s", value / 1_048_576)
    }

    private func section<Content: View>(_ title: String, _ value: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text(value).font(.system(size: 13, weight: .semibold).monospacedDigit())
            }
            content()
        }
    }

    private var cpuSection: some View {
        section("CPU", percent(s.cpu)) {
            Bar(fraction: (s.cpu ?? 0) / 100, color: .blue)
            clusterRow("P 核", s.pCore, .blue)
            clusterRow("E 核", s.eCore, .green)
            HStack(spacing: 8) {
                Text("负载 \(s.load1.map { String(format: "%.2f", $0) } ?? "—") · \(s.load5.map { String(format: "%.2f", $0) } ?? "—") · \(s.load15.map { String(format: "%.2f", $0) } ?? "—")")
                Spacer()
                Text(coresText)
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            Spark(values: monitor.cpuHistory, ceiling: 100, color: .blue)
        }
    }

    private func clusterRow(_ label: String, _ value: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Text(percent(value)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
            }
            Bar(fraction: (value ?? 0) / 100, color: color)
        }
    }

    private var coresText: String {
        let count = ProcessInfo.processInfo.processorCount
        return "\(count) 核"
    }

    private var gpuSection: some View {
        section("GPU", percent(s.gpu)) {
            Bar(fraction: (s.gpu ?? 0) / 100, color: .green)
            HStack(spacing: 8) {
                if let renderer = s.renderer { Text("渲染 \(percent(renderer))") }
                if let tiler = s.tiler { Text("平铺 \(percent(tiler))") }
                if let bytes = s.gpuMemoryBytes { Text("使用中 \(bytesText(bytes))") }
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            Spark(values: monitor.gpuHistory, ceiling: 100, color: .green)
        }
    }

    private var temperatureSection: some View {
        section("温度", temp(s.tempMax)) {
            Bar(fraction: min(1, (s.tempMax ?? 0) / 110), color: (s.tempMax ?? 0) >= 85 ? .red : ((s.tempMax ?? 0) >= 70 ? .orange : .green))
            HStack(spacing: 10) {
                if let p = s.tempP { Text("P 核 \(temp(p))") }
                if let e = s.tempE { Text("E 核 \(temp(e))") }
                if let g = s.tempGpu { Text("GPU \(temp(g))") }
                if s.tempP == nil && s.tempE == nil && s.tempGpu == nil {
                    Text(s.chipError ?? "正在读取…")
                }
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            HStack {
                Text("电池传感器 \(temp(s.batteryC))")
                Spacer()
                Text("热量 \(thermalText)")
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            Text("芯片温度读取自本机 SMC。").font(.system(size: 9)).foregroundStyle(.tertiary)
        }
    }

    private var thermalText: String {
        switch s.thermal {
        case "normal": return "正常"
        case "limited": return "限速"
        default: return "未知"
        }
    }

    private var memorySection: some View {
        section("内存", "\(gibText(s.memUsedGiB)) / \(gibText(s.memTotalGiB)) · \(percent(s.memPercent))") {
            StackedBar(segments: [
                (s.memWiredGiB ?? 0, Color.gray),
                (s.memActiveGiB ?? 0, Color.blue),
                (s.memInactiveGiB ?? 0, Color.green),
                (s.memCompressedGiB ?? 0, Color.pink),
                (s.memOtherGiB ?? 0, Color.secondary.opacity(0.55)),
                (s.memFreeGiB ?? 0, Color.secondary.opacity(0.22)),
            ])
            legendRow("已锁定", s.memWiredGiB, Color.gray)
            legendRow("活跃", s.memActiveGiB, Color.blue)
            legendRow("非活跃", s.memInactiveGiB, Color.green)
            legendRow("已压缩", s.memCompressedGiB, Color.pink)
            legendRow("其他", s.memOtherGiB, Color.secondary.opacity(0.55))
            legendRow("空闲", s.memFreeGiB, Color.secondary.opacity(0.22))
            Text("已用 = 活跃 + 已锁定 + 已压缩").font(.system(size: 9)).foregroundStyle(.secondary)
        }
    }

    private func legendRow(_ label: String, _ value: Double?, _ color: Color) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            Spacer()
            Text(gibText(value)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private var diskSection: some View {
        section("磁盘", percent(s.diskPercent)) {
            Bar(fraction: (s.diskPercent ?? 0) / 100,
                color: (s.diskPercent ?? 0) >= 90 ? .red : ((s.diskPercent ?? 0) >= 75 ? .orange : .blue))
            Text("已用 \(gibText(s.diskUsedGiB)) · 可用 \(gibText(s.diskFreeGiB)) · 共 \(gibText(s.diskTotalGiB))")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private var networkSection: some View {
        section("网络", "↓ \(rate(s.netDown))") {
            Text("↑ \(rate(s.netUp))").font(.system(size: 10)).foregroundStyle(.secondary)
            SparkSeries(series: [
                (monitor.netInHistory, Color.blue),
                (monitor.netOutHistory, Color.purple),
            ])
            Text("自启动以来 ↓ \(bytesText(s.rxTotalBytes ?? 0)) · ↑ \(bytesText(s.txTotalBytes ?? 0))")
                .font(.system(size: 9)).foregroundStyle(.secondary)
        }
    }
}

struct Bar: View {
    var fraction: Double
    var color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(color).frame(width: max(2, geometry.size.width * max(0, min(1, fraction))))
            }
        }
        .frame(height: 5)
    }
}

struct StackedBar: View {
    var segments: [(Double, Color)]

    var body: some View {
        GeometryReader { geometry in
            let total = max(0.001, segments.reduce(0) { $0 + max(0, $1.0) })
            HStack(spacing: 1) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    Rectangle()
                        .fill(segment.1)
                        .frame(width: geometry.size.width * max(0, segment.0) / total)
                }
            }
            .clipShape(Capsule())
            .background(Capsule().fill(Color.secondary.opacity(0.12)))
        }
        .frame(height: 6)
    }
}

struct SparkSeries: View {
    var series: [([Double], Color)]
    var ceiling: Double? = nil

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let allValues = series.flatMap { $0.0 }
            let peak = max(ceiling ?? 1, allValues.max() ?? 1)
            ZStack(alignment: .topLeading) {
                ForEach(Array(series.enumerated()), id: \.offset) { _, item in
                    Path { path in
                        let values = item.0
                        guard values.count > 1 else { return }
                        for (index, value) in values.enumerated() {
                            let x = width * CGFloat(index) / CGFloat(values.count - 1)
                            let y = height - height * CGFloat(min(1, max(0, value / peak)))
                            if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                            else { path.addLine(to: CGPoint(x: x, y: y)) }
                        }
                    }
                    .stroke(item.1, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(height: 26)
    }
}

struct Spark: View {
    var values: [Double]
    var ceiling: Double?
    var color: Color

    var body: some View {
        GeometryReader { geometry in
            let maxValue = max(ceiling ?? 1, ceiling == nil ? (values.max() ?? 1) : (ceiling ?? 1))
            let width = geometry.size.width
            let height = geometry.size.height
            Path { path in
                guard values.count > 1 else { return }
                for (index, value) in values.enumerated() {
                    let x = width * CGFloat(index) / CGFloat(values.count - 1)
                    let y = height - height * CGFloat(min(1, max(0, value / maxValue)))
                    if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 26)
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let monitor = Monitor()
    private var dockVisible = false

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/local.lichaoci.sysmon.plist")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        monitor.start()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "状态"
        item.button?.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentSize = NSSize(width: 340, height: 680)
        let hosting = NSHostingController(rootView: PanelView(monitor: monitor, onQuit: {
            NSApp.terminate(nil)
        }, onClose: {
            self.popover?.performClose(nil)
        }))
        hosting.view.frame = NSRect(x: 0, y: 0, width: 340, height: 680)
        popover.contentViewController = hosting
        self.popover = popover
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else {
            togglePopover()
        }
    }

    private func showMenu() {
        guard let button = statusItem?.button else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false

        let open = NSMenuItem(title: "打开面板", action: #selector(openPanel), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(NSMenuItem.separator())

        let dock = NSMenuItem(title: "在程序坞中显示", action: #selector(toggleDock), keyEquivalent: "")
        dock.target = self
        dock.state = NSApp.activationPolicy() == .regular ? .on : .off
        menu.addItem(dock)

        let login = NSMenuItem(title: "开机自启", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = FileManager.default.fileExists(atPath: launchAgentURL.path) ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem.separator())

        let quit = NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func openPanel() { togglePopover() }

    @objc private func quitApp() { NSApp.terminate(nil) }

    @objc private func toggleDock() {
        if NSApp.activationPolicy() == .regular {
            NSApp.setActivationPolicy(.accessory)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func toggleLogin() {
        if FileManager.default.fileExists(atPath: launchAgentURL.path) {
            _ = runProcess("/bin/launchctl", ["unload", launchAgentURL.path])
            try? FileManager.default.removeItem(at: launchAgentURL)
            return
        }
        let directory = launchAgentURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>local.lichaoci.sysmon</string>
            <key>ProgramArguments</key>
            <array>
                <string>/usr/bin/open</string>
                <string>-a</string>
                <string>\(Bundle.main.bundlePath)</string>
            </array>
            <key>RunAtLoad</key><true/>
        </dict>
        </plist>
        """
        try? plist.write(to: launchAgentURL, atomically: true, encoding: .utf8)
        _ = runProcess("/bin/launchctl", ["load", launchAgentURL.path])
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button, let popover else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
