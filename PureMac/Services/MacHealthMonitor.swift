import Darwin
import Foundation
import IOKit
import UserNotifications

/// UserDefaults keys for Mac health.
enum MacHealthSettings {
    static let notifyKey = "settings.health.notify"
    static let expandedKey = "settings.menuBar.healthExpanded"
    /// `[String: Double]` of check kind to the last alert time (seconds since
    /// 1970), so the notification cooldown survives relaunches.
    static let lastAlertsKey = "settings.health.lastAlerts"
}

/// Severity of a single health check.
enum HealthStatus: Int, Comparable, Sendable {
    case good = 0, fair, poor

    static func < (lhs: HealthStatus, rhs: HealthStatus) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One evaluated health check.
struct HealthCheck: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case memory, storage, thermal, battery, uptime, cpu, fullDiskAccess
    }

    let kind: Kind
    let status: HealthStatus
    /// Short value text, e.g. "Normal" or "12% free".
    let value: String
    /// One-line advice, present only when `status` is not good.
    let tip: String?

    var id: Kind { kind }

    var name: String {
        switch kind {
        case .memory: return String(localized: "Memory pressure")
        case .storage: return String(localized: "Storage")
        case .thermal: return String(localized: "Thermal")
        case .battery: return String(localized: "Battery health")
        case .uptime: return String(localized: "Uptime")
        case .cpu: return String(localized: "CPU load")
        case .fullDiskAccess: return String(localized: "Full Disk Access")
        }
    }

    var symbol: String {
        switch kind {
        case .memory: return "memorychip"
        case .storage: return "internaldrive"
        case .thermal: return "thermometer.medium"
        case .battery: return "battery.75percent"
        case .uptime: return "clock"
        case .cpu: return "cpu"
        case .fullDiskAccess: return "lock.shield"
        }
    }

    /// Where tapping the tip leads, when there is a natural destination.
    var destination: AppSection? {
        switch kind {
        case .storage: return .spaceExplorer
        case .fullDiskAccess: return .settings
        case .memory, .cpu: return .performance
        case .thermal, .battery, .uptime: return nil
        }
    }

    /// Points subtracted from the overall score. Memory pressure and storage weigh most.
    var penalty: Int {
        let weights: (fair: Int, poor: Int)
        switch kind {
        case .memory, .storage: weights = (15, 30)
        case .thermal: weights = (10, 20)
        case .battery: weights = (6, 12)
        case .cpu: weights = (8, 12)
        case .uptime: weights = (4, 8)
        case .fullDiskAccess: weights = (4, 4)
        }
        switch status {
        case .good: return 0
        case .fair: return weights.fair
        case .poor: return weights.poor
        }
    }
}

/// Overall verdict derived from the score.
enum HealthLabel: Sendable {
    case good, fair, needsAttention

    init(score: Int) {
        self = score >= 85 ? .good : (score >= 60 ? .fair : .needsAttention)
    }

    var title: String {
        switch self {
        case .good: return String(localized: "Good")
        case .fair: return String(localized: "Fair")
        case .needsAttention: return String(localized: "Needs attention")
        }
    }
}

/// Raw inputs for one evaluation; separated so the rules are testable.
struct HealthInputs {
    var pressureLevel: Int?
    var swapUsedBytes: UInt64?
    var freeFraction: Double?
    var thermalState: ProcessInfo.ThermalState
    var batteryCapacityFraction: Double?
    var batteryCycles: Int?
    var uptime: TimeInterval
    var cpuMinuteAverage: Double?
    /// Average CPU temperature (°C) over roughly the last minute, if readable.
    var cpuTemperatureMinuteAverage: Double? = nil
    var hasFullDiskAccess: Bool?
}

/// Periodically evaluates overall Mac health from cheap public APIs and
/// publishes a 0-100 score plus the individual checks.
@MainActor
final class MacHealthMonitor: ObservableObject {
    static let shared = MacHealthMonitor()
    static let categoryIdentifier = "HEALTH_ALERT"
    static let threadIdentifier = "mac-health"
    static let evaluationInterval: TimeInterval = 30
    static let notificationCooldown: TimeInterval = 6 * 3600

    @Published private(set) var checks: [HealthCheck] = []
    @Published private(set) var score: Int = 100
    @Published private(set) var label: HealthLabel = .good
    @Published private(set) var hasEvaluated = false

    private var task: Task<Void, Never>?
    private var previousStatuses: [HealthCheck.Kind: HealthStatus] = [:]
    private var previousLabel: HealthLabel = .good
    private var lastNotified: [HealthCheck.Kind: Date] = [:]
    /// False until the first periodic evaluation after `start()` has recorded
    /// its statuses as a baseline (no alert for problems that already existed).
    private var hasBaseline = false

    private init() {
        let stored = UserDefaults.standard.dictionary(forKey: MacHealthSettings.lastAlertsKey) as? [String: Double] ?? [:]
        for (key, seconds) in stored {
            if let kind = HealthCheck.Kind(rawValue: key) {
                lastNotified[kind] = Date(timeIntervalSince1970: seconds)
            }
        }
    }

    /// Begin evaluating every 30 seconds. Safe to call repeatedly.
    func start() {
        guard task == nil else { return }
        hasBaseline = false
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.evaluateNow(notify: true)
                do { try await Task.sleep(nanoseconds: UInt64(Self.evaluationInterval * 1_000_000_000)) } catch { return }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Evaluate now (also used when the popover opens). Publishes only; never
    /// raises an alert, so opening the panel cannot pop one up mid-read.
    func refresh() {
        evaluateNow(notify: false)
    }

    private func evaluateNow(notify: Bool) {
        let result = Self.evaluate(Self.gatherInputs())
        checks = result.checks
        score = result.score
        label = result.label
        hasEvaluated = true
        if notify {
            notifyIfNeeded(result.checks, label: result.label)
        }
    }

    // MARK: - Evaluation

    /// Pure scoring rules.
    static func evaluate(_ inputs: HealthInputs) -> (checks: [HealthCheck], score: Int, label: HealthLabel) {
        var checks: [HealthCheck] = []

        // Memory pressure + swap
        if inputs.pressureLevel != nil || inputs.swapUsedBytes != nil {
            var status = HealthStatus.good
            var value = String(localized: "Normal")
            switch inputs.pressureLevel {
            case .some(let level) where level >= 4:
                status = .poor; value = String(localized: "Critical")
            case .some(let level) where level >= 2:
                status = .fair; value = String(localized: "Elevated")
            default: break
            }
            if let swap = inputs.swapUsedBytes {
                let gigabytes = Double(swap) / 1_073_741_824
                let swapStatus: HealthStatus = gigabytes > 8 ? .poor : (gigabytes > 4 ? .fair : .good)
                if swapStatus > .good {
                    let text = String(format: "%.1f", gigabytes)
                    value = status == .good
                        ? String(localized: "\(text) GB swap")
                        : String(localized: "\(value), \(text) GB swap")
                }
                status = max(status, swapStatus)
            }
            checks.append(HealthCheck(
                kind: .memory, status: status, value: value,
                tip: status == .good ? nil : String(localized: "Quit memory-heavy apps. See Top Processes.")))
        }

        // Storage
        if let free = inputs.freeFraction {
            let status: HealthStatus = free < 0.07 ? .poor : (free < 0.15 ? .fair : .good)
            let percent = Int((free * 100).rounded())
            checks.append(HealthCheck(
                kind: .storage, status: status, value: String(localized: "\(percent)% free"),
                tip: status == .good ? nil : String(localized: "Run Smart Scan or open Space Explorer")))
        }

        // Thermal
        do {
            var status: HealthStatus
            var value: String
            switch inputs.thermalState {
            case .nominal, .fair: status = .good; value = String(localized: "Normal")
            case .serious: status = .fair; value = String(localized: "Running hot")
            case .critical: status = .poor; value = String(localized: "Overheating")
            @unknown default: status = .good; value = String(localized: "Normal")
            }
            if let temperature = inputs.cpuTemperatureMinuteAverage {
                if temperature > 98 { status = .poor } else if temperature > 90, status == .good { status = .fair }
                value += " · " + MenuBarFormat.temperature(temperature)
            }
            checks.append(HealthCheck(
                kind: .thermal, status: status, value: value,
                tip: status == .good ? nil : String(localized: "Close heavy apps or improve airflow")))
        }

        // Battery
        if let capacity = inputs.batteryCapacityFraction {
            let status: HealthStatus = capacity >= 0.8 ? .good : (capacity >= 0.7 ? .fair : .poor)
            // A new battery can read slightly above its design capacity; show 100% max.
            let percent = min(100, Int((capacity * 100).rounded()))
            var value = String(localized: "\(percent)% capacity")
            if let cycles = inputs.batteryCycles { value += " · " + (cycles == 1 ? String(localized: "1 cycle") : String(localized: "\(cycles) cycles")) }
            checks.append(HealthCheck(
                kind: .battery, status: status, value: value,
                tip: status == .good ? nil : String(localized: "Battery capacity has dropped. Consider a battery service.")))
        }

        // Uptime
        do {
            let days = inputs.uptime / 86_400
            let status: HealthStatus = days > 30 ? .poor : (days > 14 ? .fair : .good)
            let value = days >= 1 ? (Int(days) == 1 ? String(localized: "1 day") : String(localized: "\(Int(days)) days")) : String(localized: "Under a day")
            checks.append(HealthCheck(
                kind: .uptime, status: status, value: value,
                tip: status == .good ? nil : String(localized: "Restart to clear caches and apply updates")))
        }

        // CPU load
        if let average = inputs.cpuMinuteAverage {
            let status: HealthStatus = average > 0.85 ? .fair : .good
            checks.append(HealthCheck(
                kind: .cpu, status: status, value: MenuBarFormat.percent(average) + " " + String(localized: "avg"),
                tip: status == .good ? nil : String(localized: "CPU has been busy. Check Top Processes.")))
        }

        // Full Disk Access
        if let hasAccess = inputs.hasFullDiskAccess {
            checks.append(HealthCheck(
                kind: .fullDiskAccess, status: hasAccess ? .good : .fair,
                value: hasAccess ? String(localized: "Granted") : String(localized: "Limited"),
                tip: hasAccess ? nil : String(localized: "PureMac has limited access")))
        }

        let score = max(0, 100 - checks.reduce(0) { $0 + $1.penalty })
        return (checks, score, HealthLabel(score: score))
    }

    private static func gatherInputs() -> HealthInputs {
        let battery = readBattery()
        // Cover roughly the last minute regardless of the sampling interval.
        let interval = SystemMonitor.shared.samplingInterval ?? 5
        let window = max(5, Int((60 / max(0.1, interval)).rounded()))
        let history = SystemMonitor.shared.cpuHistory.suffix(window)
        let temperatures = SystemMonitor.shared.cpuTemperatureHistory.suffix(window)
        return HealthInputs(
            pressureLevel: readInt32("kern.memorystatus_vm_pressure_level"),
            swapUsedBytes: readSwapUsed(),
            freeFraction: readFreeFraction(),
            thermalState: ProcessInfo.processInfo.thermalState,
            batteryCapacityFraction: battery.capacity,
            batteryCycles: battery.cycles,
            uptime: readUptime(),
            cpuMinuteAverage: history.count >= 5 ? history.reduce(0, +) / Double(history.count) : nil,
            cpuTemperatureMinuteAverage: temperatures.isEmpty ? nil : temperatures.reduce(0, +) / Double(temperatures.count),
            hasFullDiskAccess: MenuBarBridge.shared.appState?.hasFullDiskAccess)
    }

    /// Wall-clock time since boot (includes sleep), from `kern.boottime`.
    private static func readUptime() -> TimeInterval {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else {
            return ProcessInfo.processInfo.systemUptime
        }
        let bootDate = Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000)
        return max(0, Date().timeIntervalSince(bootDate))
    }

    private static func readInt32(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    private static func readSwapUsed() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return usage.xsu_used
    }

    private static func readFreeFraction() -> Double? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let values = try? home.resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ]), let total = values.volumeTotalCapacity, total > 0,
        let available = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return min(1, max(0, Double(available) / Double(total)))
    }

    /// Battery capacity (max / design) and cycle count from the AppleSmartBattery registry entry.
    private static func readBattery() -> (capacity: Double?, cycles: Int?) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return (nil, nil) }
        defer { IOObjectRelease(service) }
        // Newer systems keep capacity keys only inside the "BatteryData" dictionary.
        let batteryData = IORegistryEntryCreateCFProperty(service, "BatteryData" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        func number(_ key: String) -> Double? {
            if let raw = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber {
                return raw.doubleValue
            }
            return (batteryData?[key] as? NSNumber)?.doubleValue
        }
        let cycles = number("CycleCount").map { Int($0) }
        guard let design = number("DesignCapacity"), design > 0,
              let maximum = number("AppleRawMaxCapacity") ?? number("NominalChargeCapacity"), maximum > 0 else {
            return (nil, cycles)
        }
        return (min(1.2, maximum / design), cycles)
    }

    // MARK: - Notifications

    private func notifyIfNeeded(_ checks: [HealthCheck], label: HealthLabel) {
        defer {
            previousStatuses = Dictionary(uniqueKeysWithValues: checks.map { ($0.kind, $0.status) })
            previousLabel = label
            hasBaseline = true
        }
        // First evaluation only records the baseline; problems that existed
        // before this launch are not news.
        guard hasBaseline else { return }
        guard UserDefaults.standard.bool(forKey: MacHealthSettings.notifyKey) else { return }
        let newlyPoor = checks.contains { $0.status == .poor && previousStatuses[$0.kind] != .poor }
        let enteredAttention = label == .needsAttention && previousLabel != .needsAttention
        guard newlyPoor || enteredAttention else { return }
        // Worst issue: highest status, then highest penalty.
        let candidates = checks.filter { $0.status != .good }
            .sorted { ($0.status, $0.penalty) > ($1.status, $1.penalty) }
        guard let worst = candidates.first else { return }
        let now = Date()
        if let last = lastNotified[worst.kind], now.timeIntervalSince(last) < Self.notificationCooldown { return }
        lastNotified[worst.kind] = now
        persistLastAlerts()
        MenuBarAlertCenter.shared.present(.health(worst))
        if MenuBarAlertCenter.systemNotificationsEnabled { postSystemNotification(worst) }
    }

    private func persistLastAlerts() {
        var stored: [String: Double] = [:]
        for (kind, date) in lastNotified { stored[kind.rawValue] = date.timeIntervalSince1970 }
        UserDefaults.standard.set(stored, forKey: MacHealthSettings.lastAlertsKey)
    }

    private func postSystemNotification(_ check: HealthCheck) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Your Mac needs attention")
        let tip = check.tip ?? ""
        content.body = "\(check.name): \(check.value). \(tip)"
        content.threadIdentifier = Self.threadIdentifier
        content.categoryIdentifier = Self.categoryIdentifier
        let request = UNNotificationRequest(identifier: "health-alert:\(check.kind.rawValue)", content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert])
            }
            try? await center.add(request)
        }
    }
}
