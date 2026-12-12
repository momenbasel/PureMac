import Foundation
import Darwin
import IOKit.ps

/// Lightweight live system telemetry for the menu-bar monitor (CPU / memory /
/// disk). Each visible consumer owns a sampling request. The fastest request
/// determines the interval; releasing the last request stops sampling. The
/// enabled menu-bar monitor can continue independently of the Performance page.
///
/// All readings use public Mach / Foundation APIs (no sandbox-incompatible
/// shelling out), so this stays valid under the app's hardened-runtime,
/// notarized build.
@MainActor
final class SystemMonitor: ObservableObject {
    struct Reading: Identifiable {
        let date: Date
        let cpu: Double?
        let usedMemory: Int64?
        let totalMemory: Int64
        var id: Date { date }
        var memory: Double? {
            guard let usedMemory, totalMemory > 0 else { return nil }
            return min(1, max(0, Double(usedMemory) / Double(totalMemory)))
        }
    }

    static let shared = SystemMonitor()
    @Published private(set) var latestReading: Reading?

    /// 0.0 - 1.0 fraction of total CPU time spent non-idle since the last sample.
    @Published private(set) var cpuUsage: Double = 0
    @Published private(set) var memoryUsed: Int64 = 0
    @Published private(set) var memoryTotal: Int64 = 0
    @Published private(set) var diskUsed: Int64 = 0
    @Published private(set) var diskTotal: Int64 = 0

    /// Network throughput in bytes per second, summed over active non-loopback
    /// interfaces. Zero until a second sample provides a baseline.
    @Published private(set) var networkDownRate: Double = 0
    @Published private(set) var networkUpRate: Double = 0
    /// Battery charge 0.0 - 1.0, or nil on Macs without an internal battery.
    @Published private(set) var batteryFraction: Double?
    @Published private(set) var batteryIsCharging = false
    /// True while the Mac runs on AC power (charging or fully charged).
    @Published private(set) var batteryOnAC = false
    /// Most recent CPU / memory fractions (oldest first) for sparklines.
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var memoryHistory: [Double] = []
    /// Average CPU die temperature in °C, or nil when the Mac exposes no
    /// readable sensor (the UI then hides temperature). Only republished when
    /// it moves by at least `temperatureDelta`.
    @Published private(set) var cpuTemperature: Double?
    /// Recent CPU temperatures in °C (oldest first), sampled with the CPU.
    @Published private(set) var cpuTemperatureHistory: [Double] = []
    /// Kernel memory pressure: 1 normal, 2 warn, 4 critical (0 when unreadable).
    @Published private(set) var memoryPressureLevel: Int = 0
    /// Limit levels with hysteresis, see `MetricThresholds`.
    @Published private(set) var cpuLevel: MetricLevel = .normal
    @Published private(set) var memoryLevel: MetricLevel = .normal
    @Published private(set) var temperatureLevel: MetricLevel = .normal
    /// Number of samples retained in the history buffers.
    static let historyLength = 60

    var memoryFraction: Double {
        guard memoryTotal > 0 else { return 0 }
        return Double(memoryUsed) / Double(memoryTotal)
    }

    var diskFraction: Double {
        guard diskTotal > 0 else { return 0 }
        return Double(diskUsed) / Double(diskTotal)
    }

    private var timer: Timer?
    /// Previous per-interface byte counters and the time they were read, used
    /// to turn the kernel's running totals into a per-second rate.
    private var previousNetwork: [String: (inBytes: UInt32, outBytes: UInt32)] = [:]
    private var previousNetworkTime: UInt64?
    /// Monotonic time of the last disk / battery read; those only refresh every
    /// `slowSampleInterval` seconds since they change slowly.
    private var lastSlowSampleTime: UInt64?
    private static let slowSampleInterval: TimeInterval = 30
    private static let temperatureDelta = 0.5
    /// Temperature reads touch ~25 HID sensors, so they run off the main thread.
    private static let temperatureQueue = DispatchQueue(label: "puremac.cpu-temperature", qos: .utility)
    private var temperatureReadInFlight = false
    /// Deltas above this are counter resets, not real traffic.
    private static let maxPlausibleRate: Double = 10_000_000_000
    /// Previous CPU tick counters, kept to turn the kernel's monotonically
    /// increasing totals into a per-interval delta.
    private var previousBusy: UInt64 = 0
    private var previousTotal: UInt64 = 0
    // Idempotent subscriptions prevent repeated view activation from leaking a
    // timer. Each consumer releases only its own request.
    private var requests: [UUID: TimeInterval] = [:]
    private var timerGeneration = UUID()
    private let sampleAction: (() -> Void)?
    private(set) var samplingInterval: TimeInterval?
    var isSampling: Bool { timer != nil }

    init(sampleAction: (() -> Void)? = nil) {
        self.sampleAction = sampleAction
    }

    func start(owner: UUID, interval: TimeInterval = 2.0) {
        requests[owner] = interval.isFinite ? max(0.1, interval) : 2
        configureTimer()
    }

    func stop(owner: UUID) {
        requests.removeValue(forKey: owner)
        configureTimer()
    }

    private func configureTimer() {
        let interval = requests.values.min()
        guard interval != samplingInterval else { return }
        let wasStopped = timer == nil
        timer?.invalidate()
        timer = nil
        timerGeneration = UUID()
        samplingInterval = interval
        guard let interval else {
            previousBusy = 0
            previousTotal = 0
            previousNetwork = [:]
            previousNetworkTime = nil
            lastSlowSampleTime = nil
            return
        }
        if wasStopped {
            memoryTotal = Int64(ProcessInfo.processInfo.physicalMemory)
            cpuUsage = 0
            cpuHistory = []
            memoryHistory = []
            cpuTemperature = nil
            cpuTemperatureHistory = []
            memoryPressureLevel = 0
            cpuLevel = .normal
            memoryLevel = .normal
            temperatureLevel = .normal
            networkDownRate = 0
            networkUpRate = 0
            sample()
        }
        let generation = timerGeneration
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.timerGeneration == generation, !self.requests.isEmpty else { return }
                self.sample()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func sample() {
        if let sampleAction {
            sampleAction()
        } else {
            let cpu = sampleCPU()
            let memory = sampleMemory()
            sampleSlowMetrics()
            sampleNetwork()
            appendHistory(cpu: cpu, memory: memory)
            updateCPULevel()
            latestReading = Reading(date: Date(), cpu: cpu, usedMemory: memory, totalMemory: memoryTotal)
            sampleTemperature()
        }
    }

    // MARK: - Temperature

    private func sampleTemperature() {
        guard !temperatureReadInFlight else { return }
        temperatureReadInFlight = true
        let generation = timerGeneration
        Self.temperatureQueue.async { [weak self] in
            let value = CPUTemperatureReader.shared.read()
            Task { @MainActor in
                guard let self else { return }
                self.temperatureReadInFlight = false
                // Drop results that arrive after sampling stopped or restarted.
                guard self.timerGeneration == generation, self.timer != nil else { return }
                self.applyTemperature(value)
            }
        }
    }

    private func applyTemperature(_ value: Double?) {
        guard let value else { return }
        let level = MetricThresholds.temperature(value, previous: temperatureLevel)
        if level != temperatureLevel { temperatureLevel = level }
        cpuTemperatureHistory.append(value)
        if cpuTemperatureHistory.count > Self.historyLength {
            cpuTemperatureHistory.removeFirst(cpuTemperatureHistory.count - Self.historyLength)
        }
        if let current = cpuTemperature, abs(current - value) < Self.temperatureDelta { return }
        cpuTemperature = value
    }

    /// Disk and battery barely move, so read them at most every 30 s (and
    /// immediately on the first sample after sampling starts).
    private func sampleSlowMetrics() {
        let now = DispatchTime.now().uptimeNanoseconds
        if let last = lastSlowSampleTime,
           Double(now &- last) / 1_000_000_000 < Self.slowSampleInterval { return }
        lastSlowSampleTime = now
        sampleDisk()
        sampleBattery()
    }

    deinit { timer?.invalidate() }

    // MARK: - History

    private func appendHistory(cpu: Double?, memory: Int64?) {
        if let cpu {
            cpuHistory.append(cpu)
            if cpuHistory.count > Self.historyLength { cpuHistory.removeFirst(cpuHistory.count - Self.historyLength) }
        }
        if memory != nil {
            memoryHistory.append(memoryFraction)
            if memoryHistory.count > Self.historyLength { memoryHistory.removeFirst(memoryHistory.count - Self.historyLength) }
        }
    }

    // MARK: - Network

    /// Reads per-interface byte counters via `getifaddrs` (AF_LINK entries carry
    /// an `if_data`). Only physical `en*` interfaces are summed: tunnels, bridges
    /// and AWDL re-carry the same traffic and would double count it. The
    /// counters are 32-bit and wrap, so a smaller value than the previous
    /// sample is treated as a wrap; an implausibly large delta is a reset.
    private func sampleNetwork() {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return }
        defer { freeifaddrs(list) }

        var current: [String: (inBytes: UInt32, outBytes: UInt32)] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr,
                  Int32(address.pointee.sa_family) == AF_LINK,
                  let data = entry.pointee.ifa_data else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            current[name] = (counters.ifi_ibytes, counters.ifi_obytes)
        }

        let now = DispatchTime.now().uptimeNanoseconds
        defer { previousNetwork = current; previousNetworkTime = now }
        guard let previousTime = previousNetworkTime, now > previousTime else { return }
        let elapsed = Double(now - previousTime) / 1_000_000_000

        func delta(_ new: UInt32, _ old: UInt32) -> UInt64 {
            let value = new >= old
                ? UInt64(new - old)
                : UInt64(new) + (UInt64(UInt32.max) - UInt64(old)) + 1
            return Double(value) / elapsed > Self.maxPlausibleRate ? 0 : value
        }
        var inDelta: UInt64 = 0
        var outDelta: UInt64 = 0
        for (name, counters) in current {
            guard let old = previousNetwork[name] else { continue }
            inDelta += delta(counters.inBytes, old.inBytes)
            outDelta += delta(counters.outBytes, old.outBytes)
        }
        let down = Double(inDelta) / elapsed
        let up = Double(outDelta) / elapsed
        if down != networkDownRate { networkDownRate = down }
        if up != networkUpRate { networkUpRate = up }
    }

    // MARK: - Battery

    private func sampleBattery() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            setBattery(fraction: nil, charging: false, onAC: false)
            return
        }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            setBattery(
                fraction: min(1, max(0, Double(current) / Double(maximum))),
                charging: description[kIOPSIsChargingKey] as? Bool ?? false,
                onAC: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
            return
        }
        setBattery(fraction: nil, charging: false, onAC: false)
    }

    private func setBattery(fraction: Double?, charging: Bool, onAC: Bool) {
        if batteryFraction != fraction { batteryFraction = fraction }
        if batteryIsCharging != charging { batteryIsCharging = charging }
        if batteryOnAC != onAC { batteryOnAC = onAC }
    }

    // MARK: - CPU

    private func sampleCPU() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let busy = user &+ system &+ nice
        let total = busy &+ idle

        defer { previousBusy = busy; previousTotal = total }
        // First sample has no prior baseline to diff against.
        guard previousTotal != 0, total > previousTotal else { return nil }

        let busyDelta = Double(busy &- previousBusy)
        let totalDelta = Double(total &- previousTotal)
        guard totalDelta > 0 else { return nil }
        let usage = min(1, max(0, busyDelta / totalDelta))
        if usage != cpuUsage { cpuUsage = usage }
        return usage
    }

    // MARK: - Memory

    private func sampleMemory() -> Int64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let pageSize = Int64(vm_kernel_page_size)
        // "App Memory" + wired + compressed mirrors what Activity Monitor counts
        // as memory pressure; free + purgeable + most file-backed pages are not
        // pressure, so they're excluded.
        let used = (Int64(stats.active_count)
            + Int64(stats.wire_count)
            + Int64(stats.compressor_page_count)) * pageSize
        if used != memoryUsed { memoryUsed = used }
        let pressure = Self.readMemoryPressure()
        if pressure != memoryPressureLevel { memoryPressureLevel = pressure }
        let level = MetricThresholds.memory(fraction: memoryFraction, pressure: pressure, previous: memoryLevel)
        if level != memoryLevel { memoryLevel = level }
        return used
    }

    private func updateCPULevel() {
        let level = MetricThresholds.cpu(history: cpuHistory, current: cpuUsage, previous: cpuLevel)
        if level != cpuLevel { cpuLevel = level }
    }

    private static func readMemoryPressure() -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else { return 0 }
        return Int(value)
    }

    // MARK: - Disk

    private func sampleDisk() {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ]) else { return }

        if let total = values.volumeTotalCapacity, Int64(total) != diskTotal {
            diskTotal = Int64(total)
        }
        if let available = values.volumeAvailableCapacityForImportantUsage {
            let used = max(0, diskTotal - available)
            if used != diskUsed { diskUsed = used }
        }
    }
}
