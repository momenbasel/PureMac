import SwiftUI

/// Settings tab for the menu-bar item and its alerts. Uses the same
/// UserDefaults keys as before the settings moved out of General.
struct MenuBarSettingsView: View {
    @AppStorage(MenuBarSettings.enabledKey) private var menuBarMonitor = true
    @AppStorage(MenuBarSettings.displayKey) private var menuBarDisplayRaw = MenuBarDisplay.cpu.rawValue
    @AppStorage(MemoryAlertSettings.enabledKey) private var memoryAlertsEnabled = true
    @AppStorage(MacHealthSettings.notifyKey) private var healthNotify = true
    @AppStorage(MenuBarSettings.systemNotificationsKey) private var systemNotifications = false
    @AppStorage(MemoryAlertSettings.thresholdKey) private var memoryAlertThresholdGB = MemoryAlertSettings.defaultThresholdGB

    var body: some View {
        Form {
            Section {
                Toggle("Show PureMac in menu bar", isOn: menuBarMonitorBinding)
                Picker("Menu bar display", selection: $menuBarDisplayRaw) {
                    ForEach(MenuBarDisplay.allCases) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }
                .disabled(!menuBarMonitor)
            } header: {
                Text("Menu Bar")
            } footer: {
                Text("Closing the window or pressing ⌘Q keeps PureMac in the menu bar. Choose Quit from the menu bar icon, or press ⌥⌘Q, to quit completely.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Notify when an app uses high memory", isOn: $memoryAlertsEnabled)
                    .disabled(!menuBarMonitor)
                Picker("Memory threshold", selection: $memoryAlertThresholdGB) {
                    ForEach(MemoryAlertSettings.thresholdOptionsGB, id: \.self) { gigabytes in
                        Text("\(Int(gigabytes)) GB").tag(gigabytes)
                    }
                }
                .disabled(!menuBarMonitor || !memoryAlertsEnabled)
                Toggle("Notify about Mac health issues", isOn: $healthNotify)
                    .disabled(!menuBarMonitor)
                Toggle("Also send macOS notifications", isOn: $systemNotifications)
                    .disabled(!menuBarMonitor)
            } header: {
                Text("Alerts")
            } footer: {
                Text("Alerts pop out silently from the menu bar icon. Turn on macOS notifications to also get them in Notification Center.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// Posts `.pureMacMenuBarMonitorChanged` so the status item is added or
    /// removed without a relaunch.
    private var menuBarMonitorBinding: Binding<Bool> {
        Binding(
            get: { menuBarMonitor },
            set: { newValue in
                menuBarMonitor = newValue
                NotificationCenter.default.post(name: .pureMacMenuBarMonitorChanged, object: nil)
            }
        )
    }
}
