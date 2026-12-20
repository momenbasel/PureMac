import Foundation
import IOKit.ps

enum MenuMetric: String, CaseIterable, Identifiable {
    case cpu = "CPU"
    case memory = "Memory"
    case disk = "Disk"
    case temperature = "CPU temperature"

    var id: String { rawValue }
    var name: String { NSLocalizedString(rawValue, comment: "") }
    var defaultLimit: Int { self == .disk ? 95 : 90 }
    var limitKey: String { "settings.menuBar.limit." + rawValue }
    var range: ClosedRange<Int> { self == .temperature ? 60...105 : 50...100 }

    func limit(in defaults: UserDefaults) -> Int {
        let saved = defaults.integer(forKey: limitKey)
        return range.contains(saved) ? saved : defaultLimit
    }

    func format(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "–" }
        return "\(Int(value.rounded()))" + (self == .temperature ? "°C" : "%")
    }
}

enum MenuDisplay: String, CaseIterable {
    case icon = "Icon only"
    case cpu = "CPU"
    case memory = "Memory"
    case combined = "CPU - Memory"
    case network = "Network"
    case temperature = "CPU temperature"
    case cpuTemperature = "CPU + °C"
    case disk = "Disk"

    var symbol: String {
        switch self {
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .temperature, .cpuTemperature: return "thermometer.medium"
        case .network: return "arrow.up.arrow.down"
        default: return "gauge.with.dots.needle.67percent"
        }
    }

    func text(for sample: MenuBarSample) -> String {
        switch self {
        case .icon: return ""
        case .cpu: return sample.detail(.cpu)
        case .memory: return sample.detail(.memory)
        case .combined: return sample.detail(.cpu) + " · " + sample.detail(.memory)
        case .temperature: return sample.detail(.temperature)
        case .cpuTemperature: return sample.detail(.cpu) + " · " + sample.detail(.temperature)
        case .disk: return sample.detail(.disk)
        case .network: return sample.network ?? "–"
        }
    }
}

struct MenuBarSample {
    var values: [MenuMetric: Double] = [:]
    var limits: [MenuMetric: Int] = [:]
    var memoryDetail: String?
    var diskDetail: String?
    var network: String?
    var battery: String?
    var memoryPressure = false
    var alert: String?

    func detail(_ metric: MenuMetric) -> String { metric.format(values[metric]) }

    func aboveLimit(_ metric: MenuMetric) -> Bool {
        guard let value = values[metric] else { return false }
        return value >= Double(limits[metric] ?? metric.defaultLimit) || (metric == .memory && memoryPressure)
    }

    var exceeded: [String] {
        var labels = MenuMetric.allCases.filter { aboveLimit($0) }.map(\.name)
        if memoryPressure {
            labels.removeAll { $0 == MenuMetric.memory.name }
            labels.append(String(localized: "Memory pressure"))
        }
        return labels
    }

    var inRangeCount: Int { values.keys.filter { !aboveLimit($0) }.count }
}

@MainActor
final class MenuBarMetrics: ObservableObject {
    static let enabledKey = "settings.general.menuBarMonitor"
    static let displayKey = "settings.menuBar.display"
    static let alertsKey = "settings.menuBar.alerts"
    static let notifyKey = "settings.menuBar.notify"
    static let appLimitKey = "settings.menuBar.appLimit"

    @Published private(set) var sample = MenuBarSample()
    private(set) var history: [MenuMetric: [Double]] = [:]
    private let alerts = UsageAlerts()
    private var temperatureTask: Task<Void, Never>?
    private var temperature: Double?
    private var previousNetwork: [String: (UInt32, UInt32)] = [:]
    private var previousTime: TimeInterval?
    var visible = false

    var display: MenuDisplay {
        MenuDisplay(rawValue: UserDefaults.standard.string(forKey: Self.displayKey) ?? "") ?? .cpu
    }

    func record(_ reading: SystemMonitor.Reading, diskUsed: Int64, diskTotal: Int64) {
        let defaults = UserDefaults.standard
        let enabled = defaults.bool(forKey: Self.alertsKey)
        let showTemp = visible || enabled || display == .temperature || display == .cpuTemperature
        if showTemp {
            if temperatureTask == nil {
                temperatureTask = Task { [weak self] in
                    let result = await Task.detached(priority: .utility) { CPUTemperatureReader.shared.read() }.value
                    guard !Task.isCancelled else { return }
                    self?.temperature = result
                    self?.temperatureTask = nil
                }
            }
        } else {
            temperature = nil
        }

        var next = MenuBarSample()
        next.values[.cpu] = reading.cpu.map { $0 * 100 }
        next.values[.memory] = reading.memory.map { $0 * 100 }
        next.values[.temperature] = showTemp ? temperature : nil
        if let memory = reading.usedMemory, reading.totalMemory > 0 {
            next.memoryDetail = Self.bytes(memory, .memory) + " / " + Self.bytes(reading.totalMemory, .memory)
        }
        if diskTotal > 0 {
            next.values[.disk] = min(100, max(0, Double(diskUsed) / Double(diskTotal) * 100))
            next.diskDetail = Self.bytes(diskUsed, .file) + " / " + Self.bytes(diskTotal, .file)
        }
        if visible || display == .network {
            next.network = networkRate()
        } else {
            previousTime = nil
        }
        if visible { next.battery = Self.battery() }
        var pressure: Int32 = 0
        var size = MemoryLayout.size(ofValue: pressure)
        next.memoryPressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) == 0 && pressure >= 2
        for metric in MenuMetric.allCases {
            next.limits[metric] = metric.limit(in: defaults)
            guard let value = next.values[metric] else {
                history[metric] = nil
                continue
            }
            history[metric, default: []].append(value)
            if history[metric, default: []].count > 30 { history[metric]?.removeFirst() }
        }
        if enabled {
            next.alert = alerts.update(exceeded: next.exceeded, appLimitGB: defaults.integer(forKey: Self.appLimitKey),
                                       notify: defaults.bool(forKey: Self.notifyKey))
        } else {
            alerts.stop()
        }
        sample = next
    }

    func stop() {
        temperatureTask?.cancel()
        temperatureTask = nil
        alerts.stop()
    }

    private static func bytes(_ value: Int64, _ style: ByteCountFormatter.CountStyle) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: style)
    }

    private func networkRate() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(first) }
        var current: [String: (UInt32, UInt32)] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            guard Int32(entry.ifa_flags) & IFF_UP != 0,
                  let address = entry.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK,
                  let data = entry.ifa_data else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            current[name] = (counters.ifi_ibytes, counters.ifi_obytes)
        }
        let now = ProcessInfo.processInfo.systemUptime
        defer { previousNetwork = current; previousTime = now }
        guard let previousTime, (0.25...8).contains(now - previousTime) else { return nil }
        var incoming: Int64 = 0
        var outgoing: Int64 = 0
        var measured = false
        for (name, bytes) in current {
            guard let previous = previousNetwork[name] else { continue }
            incoming += Int64(bytes.0 &- previous.0)
            outgoing += Int64(bytes.1 &- previous.1)
            measured = true
        }
        guard measured else { return nil }
        func rate(_ delta: Int64) -> String {
            Self.bytes(Int64(Double(delta) / (now - previousTime)), .file) + "/s"
        }
        return "↓ " + rate(incoming) + "  ↑ " + rate(outgoing)
    }

    private static func battery() -> String? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let data = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let used = data[kIOPSCurrentCapacityKey] as? Int,
                  let capacity = data[kIOPSMaxCapacityKey] as? Int, capacity > 0 else { continue }
            return (Double(used) / Double(capacity)).formatted(.percent.precision(.fractionLength(0)))
        }
        return nil
    }
}
