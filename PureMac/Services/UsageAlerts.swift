import Foundation
import UserNotifications

struct UsageAlertTracker {
    private var since: [String: Date] = [:]
    private var lastNotification: [String: Date] = [:]
    private var previous: Date?
    private(set) var active = Set<String>()

    mutating func update(_ sources: Set<String>, now: Date) -> Bool {
        if let previous, !(0...8).contains(now.timeIntervalSince(previous)) {
            since.removeAll()
            active.removeAll()
        }
        previous = now
        since = since.filter { sources.contains($0.key) }
        lastNotification = lastNotification.filter { now.timeIntervalSince($0.value) < 600 }
        for source in sources where since[source] == nil { since[source] = now }
        let sustained = Set(since.compactMap { now.timeIntervalSince($0.value) >= 30 ? $0.key : nil })
        let newAlerts = sustained.subtracting(active).filter { lastNotification[$0] == nil }
        active = sustained
        for source in newAlerts { lastNotification[source] = now }
        return !newAlerts.isEmpty
    }
}

@MainActor
final class UsageAlerts {
    private var tracker = UsageAlertTracker()
    private var appTask: Task<Void, Never>?
    private var notificationTask: Task<Void, Never>?
    private var appLimit = 0
    private var apps: [String: String] = [:]
    private var appSampleDate: Date?

    func update(exceeded: [String], appLimitGB: Int, notify: Bool, now: Date = Date()) -> String? {
        if appLimit != appLimitGB { observeApps(limit: appLimitGB) }
        var values = Dictionary(uniqueKeysWithValues: exceeded.map { ($0, $0) })
        if let appSampleDate, (0...20).contains(now.timeIntervalSince(appSampleDate)) {
            values.merge(apps) { first, _ in first }
        }
        if !notify { notificationTask?.cancel() }
        if tracker.update(Set(values.keys), now: now), notify {
            sendNotification()
        }
        let names = tracker.active.compactMap { values[$0] }.sorted()
        return names.isEmpty ? nil : names.joined(separator: " · ")
    }

    func stop() {
        observeApps(limit: 0)
        notificationTask?.cancel()
        tracker = UsageAlertTracker()
    }

    private func observeApps(limit: Int) {
        appTask?.cancel()
        apps.removeAll()
        appSampleDate = nil
        appLimit = limit
        guard (1...128).contains(limit) else { return }
        let sampler = ProcessResourceSampler()
        appTask = Task { [weak self] in
            while !Task.isCancelled {
                let sample = await sampler.sample()
                guard !Task.isCancelled, self != nil else { return }
                self?.apps = Self.highMemoryApps(sample.consumers, limit: limit)
                self?.appSampleDate = Date()
                do { try await Task.sleep(nanoseconds: 15_000_000_000) }
                catch { return }
            }
        }
    }

    static func highMemoryApps(_ consumers: [ProcessResourceConsumer], limit: Int) -> [String: String] {
        guard (1...128).contains(limit) else { return [:] }
        return consumers.reduce(into: [:]) { result, app in
            guard app.applicationPath != nil, app.residentBytes > UInt64(limit) << 30 else { return }
            let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: app.residentBytes), countStyle: .memory)
            result[app.id] = "\(app.name) (\(size))"
        }
    }

    private func sendNotification() {
        notificationTask?.cancel()
        notificationTask = Task {
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard !Task.isCancelled, status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "High usage")
            content.body = String(localized: "Open PureMac") + " · " + String(localized: "Performance")
            let request = UNNotificationRequest(identifier: "PureMac.Usage", content: content, trigger: nil)
            do { try await center.add(request) }
            catch { Logger.shared.log("Usage notification: \(error.localizedDescription)", level: .error) }
        }
    }

    deinit {
        appTask?.cancel()
        notificationTask?.cancel()
    }
}
