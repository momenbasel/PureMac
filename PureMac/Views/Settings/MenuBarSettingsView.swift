import SwiftUI
import UserNotifications

struct MenuBarSettingsView: View {
    @AppStorage(MenuBarMetrics.enabledKey) private var enabled = false
    @AppStorage(MenuBarMetrics.displayKey) private var display = MenuDisplay.cpu.rawValue
    @AppStorage(MenuBarMetrics.alertsKey) private var alerts = false
    @AppStorage(MenuBarMetrics.notifyKey) private var notify = false
    @AppStorage(MenuBarMetrics.appLimitKey) private var appLimit = 0
    @State private var denied = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Toggle("Show system monitor in menu bar", isOn: Binding(
                    get: { enabled },
                    set: { value in
                        enabled = value
                        NotificationCenter.default.post(name: .pureMacMenuBarMonitorChanged, object: nil)
                    }
                ))
                Picker("Menu bar display", selection: $display) {
                    ForEach(MenuDisplay.allCases, id: \.self) { value in
                        Text(LocalizedStringKey(value.rawValue)).tag(value.rawValue)
                    }
                }
                .disabled(!enabled)
            } header: {
                Text("System Monitor")
            } footer: {
                Text("Live CPU, memory, and disk meters in the menu bar. PureMac keeps running in the background while this is on.")
            }
            Section("Thresholds") {
                ForEach(MenuMetric.allCases) { metric in
                    MetricLimitRow(metric: metric)
                }
            }
            .disabled(!enabled)

            Section {
                Toggle("Usage alerts", isOn: $alerts)
                Picker("Notify when an app exceeds", selection: $appLimit) {
                    Text("Off").tag(0)
                    ForEach([1, 2, 4, 8, 12, 16, 24, 32, 64, 128], id: \.self) { limit in
                        Text(ByteCountFormatter.string(fromByteCount: Int64(limit) << 30, countStyle: .memory))
                            .tag(limit)
                    }
                }
                .disabled(!alerts)
                Toggle("Show alerts in Notification Center", isOn: $notify)
                    .disabled(!alerts)
                    .onChange(of: notify) { value in
                        guard value else { return }
                        Task {
                            do {
                                denied = try await !UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                                error = nil
                                if denied { notify = false }
                            } catch {
                                self.error = error.localizedDescription
                                notify = false
                            }
                        }
                    }
                if denied && alerts {
                    Text("Notifications are off in System Settings.")
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        Link("Open Notification Settings", destination: url)
                    }
                }
                if let error { Text(error) }
            } footer: {
                Text("Alerts appear in the menu bar after sustained high usage.")
            }
            .disabled(!enabled)
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshPermission() }
        }
        .task { await refreshPermission() }
    }

    private func refreshPermission() async {
        guard notify || denied else { return }
        denied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        if denied { notify = false }
    }
}

private struct MetricLimitRow: View {
    let metric: MenuMetric
    @AppStorage private var limit: Int

    init(metric: MenuMetric) {
        self.metric = metric
        _limit = AppStorage(wrappedValue: metric.defaultLimit, metric.limitKey)
    }

    var body: some View {
        Stepper(value: $limit, in: metric.range) {
            HStack {
                Text(metric.name)
                Spacer()
                Text(metric.format(Double(limit))).monospacedDigit()
            }
        }
        .accessibilityValue(metric.format(Double(limit)))
    }
}
