import AppKit
import Darwin
import Foundation
import UserNotifications

/// UserDefaults keys for high-memory alerts.
enum MemoryAlertSettings {
    static let enabledKey = "settings.memoryAlerts.enabled"
    static let thresholdKey = "settings.memoryAlerts.thresholdGB"
    static let defaultThresholdGB = 3.0
    static let thresholdOptionsGB: [Double] = [1, 2, 3, 4, 6, 8]

    /// Test hook: when the `PUREMAC_MEMORY_ALERT_TEST_MB` environment variable
    /// holds a positive number (e.g. 200), that many megabytes replaces the
    /// configured threshold and sampling runs every 5 seconds instead of 15, so
    /// the alert path can be verified without a multi-gigabyte app.
    static var testThresholdBytes: UInt64? {
        guard let raw = ProcessInfo.processInfo.environment["PUREMAC_MEMORY_ALERT_TEST_MB"],
              let megabytes = Double(raw), megabytes > 0, megabytes.isFinite else { return nil }
        return UInt64(megabytes * 1_048_576)
    }

    static var sampleInterval: TimeInterval { testThresholdBytes == nil ? 15 : 5 }

    static var thresholdBytes: UInt64 {
        if let test = testThresholdBytes { return test }
        let stored = UserDefaults.standard.double(forKey: thresholdKey)
        let gigabytes = stored > 0 ? stored : defaultThresholdGB
        return UInt64(gigabytes * 1_073_741_824)
    }
}

/// One application's summed memory footprint at a single sample.
struct AppMemoryReading: Sendable {
    let applicationPath: String
    let footprintBytes: UInt64
    let pids: [Int32]
}

/// Pure alert bookkeeping, separated from sampling so the rule is easy to reason about.
struct MemoryAlertTracker {
    static let requiredConsecutiveSamples = 2
    static let cooldown: TimeInterval = 3600
    static let regrowthFactor = 1.5

    private struct State {
        var consecutive = 0
        var lastAlertedBytes: UInt64?
        var lastAlertDate: Date?
    }
    private var states: [String: State] = [:]

    /// Feeds one sample and returns the readings that should raise an alert now.
    mutating func evaluate(_ readings: [AppMemoryReading], threshold: UInt64, now: Date = Date()) -> [AppMemoryReading] {
        // An app that quit (no longer sampled) starts fresh next time.
        let present = Set(readings.map(\.applicationPath))
        states = states.filter { present.contains($0.key) }
        var alerts: [AppMemoryReading] = []
        for reading in readings {
            var state = states[reading.applicationPath] ?? State()
            if reading.footprintBytes >= threshold {
                state.consecutive += 1
            } else {
                state.consecutive = 0
            }
            if state.consecutive >= Self.requiredConsecutiveSamples {
                var shouldAlert = state.lastAlertedBytes == nil || state.lastAlertDate == nil
                if let last = state.lastAlertedBytes, let date = state.lastAlertDate {
                    shouldAlert = now.timeIntervalSince(date) >= Self.cooldown
                        || Double(reading.footprintBytes) >= Double(last) * Self.regrowthFactor
                }
                if shouldAlert {
                    state.lastAlertedBytes = reading.footprintBytes
                    state.lastAlertDate = now
                    alerts.append(reading)
                }
            }
            states[reading.applicationPath] = state
        }
        return alerts
    }

    mutating func reset() { states.removeAll() }
}

/// Reads per-application physical footprint with libproc, off the main thread.
/// Only processes inside an `.app` bundle are grouped; bare daemons are skipped.
private actor MemoryAlertSampler {
    func sample() -> [AppMemoryReading] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 256)
        let capacityBytes = Int32(pids.count * MemoryLayout<Int32>.stride)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, capacityBytes) }
        guard count > 0 else { return [] }

        var totals: [String: (bytes: UInt64, pids: [Int32])] = [:]
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(min(Int(count), pids.count)) where pid > 0 {
            if Task.isCancelled { return [] }
            let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            guard length > 0,
                  let application = ProcessResourceMath.applicationPath(for: String(cString: buffer)),
                  let bytes = Self.footprint(of: pid) else { continue }
            var entry = totals[application] ?? (0, [])
            entry.bytes = entry.bytes.addingReportingOverflow(bytes).overflow ? UInt64.max : entry.bytes + bytes
            entry.pids.append(pid)
            totals[application] = entry
        }
        return totals.map { AppMemoryReading(applicationPath: $0.key, footprintBytes: $0.value.bytes, pids: $0.value.pids) }
    }

    /// Physical footprint (Activity Monitor's "Memory"), falling back to resident size.
    private static func footprint(of pid: Int32) -> UInt64? {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        if status == 0 { return usage.ri_phys_footprint }
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        return info.pti_resident_size
    }
}

/// Watches per-app memory every 15 seconds and posts a notification when an
/// app stays above the configured threshold. Runs only while the menu-bar item
/// and the "Notify when an app uses high memory" setting are both on.
@MainActor
final class MemoryAlertMonitor {
    static let categoryIdentifier = "MEMORY_ALERT"
    static let quitActionIdentifier = "QUIT_APP"
    static let showActionIdentifier = "SHOW_PERFORMANCE"
    static let threadIdentifier = "memory-alerts"

    private var task: Task<Void, Never>?
    private var tracker = MemoryAlertTracker()
    private var observer: NSObjectProtocol?
    private var didRequestAuthorization = false

    var isRunning: Bool { observer != nil }

    /// Begin observing settings and sample whenever alerts are enabled.
    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        reconcile()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        cancelSampling()
    }

    private var alertsEnabled: Bool {
        UserDefaults.standard.bool(forKey: MemoryAlertSettings.enabledKey)
            || MemoryAlertSettings.testThresholdBytes != nil
    }

    private func reconcile() {
        if alertsEnabled, task == nil {
            beginSampling()
        } else if !alertsEnabled, task != nil {
            cancelSampling()
        }
    }

    private func cancelSampling() {
        task?.cancel()
        task = nil
        tracker.reset()
    }

    private func beginSampling() {
        let sampler = MemoryAlertSampler()
        let interval = UInt64(MemoryAlertSettings.sampleInterval * 1_000_000_000)
        task = Task { [weak self, sampler] in
            while !Task.isCancelled {
                let readings = await sampler.sample()
                guard !Task.isCancelled, let self else { return }
                self.process(readings)
                do { try await Task.sleep(nanoseconds: interval) } catch { return }
            }
        }
    }

    private func requestAuthorizationIfNeeded() {
        guard !didRequestAuthorization else { return }
        didRequestAuthorization = true
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert])
            }
        }
    }

    private func process(_ allReadings: [AppMemoryReading]) {
        // An empty result means the sampler failed (or was cancelled); keep the
        // tracker's state instead of treating every app as having quit.
        guard !allReadings.isEmpty else { return }
        // PureMac never alerts about itself.
        let ownPath = Bundle.main.bundlePath
        let readings = allReadings.filter { $0.applicationPath != ownPath }
        let alerts = tracker.evaluate(readings, threshold: MemoryAlertSettings.thresholdBytes)
        for alert in alerts { raise(alert) }
    }

    private func displayName(for path: String) -> String {
        if let name = NSWorkspace.shared.runningApplications
            .first(where: { $0.bundleURL?.path == path })?.localizedName, !name.isEmpty {
            return name
        }
        let display = FileManager.default.displayName(atPath: path)
        let stripped = display.lowercased().hasSuffix(".app") ? String(display.dropLast(4)) : display
        return stripped.isEmpty ? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent : stripped
    }

    /// Pops the alert out of the menu-bar icon and, when the user opted in,
    /// also posts it to Notification Center.
    private func raise(_ reading: AppMemoryReading) {
        let name = displayName(for: reading.applicationPath)
        MenuBarAlertCenter.shared.present(
            .memory(appName: name, path: reading.applicationPath, bytes: reading.footprintBytes))
        if MenuBarAlertCenter.systemNotificationsEnabled {
            requestAuthorizationIfNeeded()
            postSystemNotification(reading, name: name)
        }
    }

    private func postSystemNotification(_ reading: AppMemoryReading, name: String) {
        let gigabytes = Double(reading.footprintBytes) / 1_073_741_824
        let totalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        let percent = totalGB > 0 ? Int((gigabytes / totalGB * 100).rounded()) : 0
        let used = String(format: "%.1f", gigabytes)
        let total = Int(totalGB.rounded())

        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(name) is using a lot of memory")
        content.body = String(localized: "\(name) is using \(used) GB of memory (\(percent)% of your Mac's \(total) GB).")
        content.threadIdentifier = Self.threadIdentifier
        content.categoryIdentifier = Self.categoryIdentifier
        var userInfo: [String: Any] = [
            "appPath": reading.applicationPath,
            "pids": reading.pids.map { Int($0) },
        ]
        if let bundleID = Bundle(path: reading.applicationPath)?.bundleIdentifier {
            userInfo["bundleID"] = bundleID
        }
        content.userInfo = userInfo

        // Same identifier per app, so a new alert replaces the previous one.
        let request = UNNotificationRequest(identifier: "memory-alert:\(reading.applicationPath)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

/// Owns the notification-center delegate so memory-alert actions work even when
/// the app was launched by tapping a notification.
final class PureMacNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = PureMacNotificationDelegate()

    /// Install as delegate and register the memory-alert category. Call early.
    @MainActor
    func install() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let quit = UNNotificationAction(identifier: MemoryAlertMonitor.quitActionIdentifier,
                                        title: String(localized: "Quit App"), options: [.destructive])
        let show = UNNotificationAction(identifier: MemoryAlertMonitor.showActionIdentifier,
                                        title: String(localized: "Show Performance"), options: [.foreground])
        let category = UNNotificationCategory(identifier: MemoryAlertMonitor.categoryIdentifier,
                                              actions: [quit, show], intentIdentifiers: [], options: [])
        let health = UNNotificationCategory(identifier: MacHealthMonitor.categoryIdentifier,
                                            actions: [], intentIdentifiers: [], options: [])
        center.setNotificationCategories([category, health])
    }

    /// Show banners even while PureMac is frontmost — silently, never with sound.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let path = response.notification.request.content.userInfo["appPath"] as? String
        switch response.actionIdentifier {
        case MemoryAlertMonitor.quitActionIdentifier:
            guard let path else { return }
            await MainActor.run {
                // Graceful terminate only; the app may still prompt to save work.
                for app in NSWorkspace.shared.runningApplications where app.bundleURL?.path == path {
                    app.terminate()
                }
            }
        case UNNotificationDefaultActionIdentifier
            where response.notification.request.content.categoryIdentifier == MacHealthMonitor.categoryIdentifier:
            await MainActor.run { MenuBarBridge.shared.open(section: .performance) }
        case MemoryAlertMonitor.showActionIdentifier, UNNotificationDefaultActionIdentifier:
            guard response.notification.request.content.categoryIdentifier == MemoryAlertMonitor.categoryIdentifier else { return }
            await MainActor.run { MenuBarBridge.shared.open(section: .performance) }
        default:
            break
        }
    }
}
