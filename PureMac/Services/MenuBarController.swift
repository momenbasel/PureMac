import AppKit
import SwiftUI
import Combine

/// Captures SwiftUI's `openWindow` action so AppKit surfaces (the menu-bar
/// popover, which lives outside the scene graph and has no working `openWindow`
/// environment) can reopen the main window after it has been closed. The main
/// window records the action on appear; the closure stays valid for the app's
/// lifetime even once the window is gone.
@MainActor
final class WindowOpener {
    static let shared = WindowOpener()
    var open: ((String) -> Void)?
    weak var mainWindow: NSWindow?

    func showMainWindow() {
        // A backgrounded (Dock-less) app must regain its Dock presence first.
        AppPresence.enterForeground()
        if let mainWindow {
            // Covers a window hidden with ⌘H, minimized, or closed but retained.
            NSApp.unhide(nil)
            if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            // `open` is nil only if the window never appeared; activating the
            // app (done above) is the best that can be done then.
            open?("main")
        }
    }
    private init() {}
}

/// Moves PureMac between "foreground" (Dock icon + windows) and "background"
/// (menu-bar item only). Background mode only applies while the menu-bar item
/// is enabled; otherwise PureMac behaves like a normal app.
@MainActor
enum AppPresence {
    static var menuBarEnabled: Bool {
        UserDefaults.standard.bool(forKey: MenuBarSettings.enabledKey)
    }

    /// True while a `MenuBarController` (and so a live status item) exists.
    /// Backgrounding is gated on this rather than on the defaults key so an
    /// app without a status item can never end up with no UI at all.
    static var statusItemActive = false

    /// A real document-style window, as opposed to the popover's window,
    /// panels, or status-item windows.
    static func isRegularWindow(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && window.canBecomeMain
    }

    /// True while any regular window is on screen or minimized to the Dock.
    static var hasRegularWindow: Bool {
        NSApp.windows.contains { isRegularWindow($0) && ($0.isVisible || $0.isMiniaturized) }
    }

    /// Restore the Dock icon and, when `activate` is true (an explicit user
    /// action), bring the app forward. Pass false for passive launch-time syncs
    /// so PureMac does not steal focus.
    static func enterForeground(activate: Bool = true) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if activate { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Drop the Dock icon so PureMac lives only in the menu bar. No-op when
    /// there is no live status item.
    static func enterBackground() {
        guard statusItemActive else { return }
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Close every regular window and go to the menu bar (the ⌘Q behavior).
    static func quitToBackground() {
        for window in NSApp.windows where isRegularWindow(window) {
            window.close()
        }
        enterBackground()
    }
}

/// UserDefaults keys and defaults for the menu-bar item.
enum MenuBarSettings {
    static let enabledKey = "settings.general.menuBarMonitor"
    static let displayKey = "settings.menuBar.display"
    /// When true, alerts are ALSO sent to Notification Center (off by default;
    /// alerts normally pop out from the menu-bar icon).
    static let systemNotificationsKey = "settings.alerts.systemNotifications"
    /// Set once the status item has been force-shown on first launch with the
    /// feature, so later ⌘-drag removals by the user are respected.
    static let didInitialShowKey = "settings.menuBar.didInitialShow"

    /// The menu-bar item is on by default; an explicit opt-out is still honored.
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            enabledKey: true,
            displayKey: MenuBarDisplay.cpu.rawValue,
            MemoryAlertSettings.enabledKey: true,
            MemoryAlertSettings.thresholdKey: MemoryAlertSettings.defaultThresholdGB,
            MacHealthSettings.notifyKey: true,
            MacHealthSettings.expandedKey: false,
            systemNotificationsKey: false,
        ])
    }

    static var display: MenuBarDisplay {
        MenuBarDisplay(rawValue: UserDefaults.standard.string(forKey: displayKey) ?? "") ?? .cpu
    }
}

/// What the status item shows next to its icon.
enum MenuBarDisplay: String, CaseIterable, Identifiable {
    case icon, cpu, memory, cpuMemory, network, cpuTemp, cpuAndTemp
    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .icon: return "Icon only"
        case .cpu: return "CPU %"
        case .memory: return "Memory %"
        case .cpuMemory: return "CPU + Memory"
        case .network: return "Network"
        case .cpuTemp: return "CPU Temp"
        case .cpuAndTemp: return "CPU + Temp"
        }
    }
}

/// Number formatting shared by the status item and the popover.
enum MenuBarFormat {
    static func bytes(_ value: Int64, style: ByteCountFormatter.CountStyle = .file) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = style
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: value)
    }

    /// "1.2 MB/s" style throughput.
    static func rate(_ bytesPerSecond: Double) -> String {
        let clamped = bytesPerSecond.isFinite ? max(0, bytesPerSecond) : 0
        // Floor at KB so idle reads "0 KB/s" rather than "0 bytes/s".
        let formatter = ByteCountFormatter()
        formatter.countStyle = .decimal
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: Int64(min(clamped, Double(Int64.max / 2)))) + "/s"
    }

    /// Compact throughput for the status item, e.g. "1.2M". Padded with figure
    /// spaces (U+2007) to a fixed 4 characters so the status item keeps a
    /// stable width as the values change.
    static func compactRate(_ bytesPerSecond: Double) -> String {
        let value = bytesPerSecond.isFinite ? max(0, bytesPerSecond) : 0
        let units = ["B", "K", "M", "G"]
        var scaled = value
        var index = 0
        var text = ""
        while true {
            // One decimal below 10 (above bytes), none otherwise; decide on the
            // rounded value so 999.6 B and 9999 B promote/round correctly.
            let useDecimal = index > 0 && scaled < 9.95
            let rounded = useDecimal ? (scaled * 10).rounded() / 10 : scaled.rounded()
            if rounded >= 1000, index < units.count - 1 {
                scaled /= 1000
                index += 1
                continue
            }
            text = (useDecimal ? String(format: "%.1f", rounded) : String(format: "%.0f", rounded)) + units[index]
            break
        }
        let padding = max(0, 4 - text.count)
        return String(repeating: "\u{2007}", count: padding) + text
    }

    /// Compact status-item temperature, e.g. "48°". Follows the user's regional
    /// unit (°C/°F) and is padded with figure spaces (U+2007) to 4 characters
    /// so the status item keeps a stable width.
    static func compactTemperature(_ celsius: Double) -> String {
        let formatter = MeasurementFormatter()
        formatter.unitOptions = [.naturalScale, .temperatureWithoutUnit]
        formatter.numberFormatter.maximumFractionDigits = 0
        let text = formatter.string(from: Measurement(value: celsius, unit: UnitTemperature.celsius))
        return String(repeating: "\u{2007}", count: max(0, 4 - text.count)) + text
    }

    /// "48 °C" / "118 °F", following the user's regional settings.
    static func temperature(_ celsius: Double) -> String {
        let formatter = MeasurementFormatter()
        formatter.unitOptions = .naturalScale
        formatter.numberFormatter.maximumFractionDigits = 0
        return formatter.string(from: Measurement(value: celsius, unit: UnitTemperature.celsius))
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((max(0, min(1, fraction)) * 100).rounded()))%"
    }
}

/// Bridge that lets the AppKit menu-bar surfaces reach the single `AppState`
/// owned by the SwiftUI `App` struct, and drive the main window from the menu.
@MainActor
final class MenuBarBridge: ObservableObject {
    static let shared = MenuBarBridge()

    /// Set by `PureMacApp.makeAppState()`; nil until the app state exists. The
    /// app state lives for the whole process, so a strong reference is safe.
    @Published var appState: AppState?
    /// Installed by `MenuBarController` so views can dismiss the popover.
    var closePopover: (() -> Void)?

    private init() {}

    /// Dismiss the popover, bring PureMac forward, and show `section` (or just
    /// the window when nil) in the main window.
    func open(section: AppSection?) {
        if let section { appState?.requestedSection = section }
        closePopover?()
        AppPresence.enterForeground()
        WindowOpener.shared.showMainWindow()
    }
}

/// AppKit-backed menu-bar command center. A SwiftUI `MenuBarExtra` was avoided
/// here: a conditional `.window`-style `MenuBarExtra` fails to type-check, and
/// an unconditional one stalls the XCTest host's run loop. An `NSStatusItem`
/// driving an `NSPopover` (which hosts the SwiftUI `MenuBarMonitorView`)
/// gives the same UI with full create/destroy control and no test-host impact.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let monitor = SystemMonitor.shared
    private let monitorOwner = UUID()
    /// Second sampling request held only while the popover is on screen.
    private let popoverOwner = UUID()
    private static let idleSamplingInterval: TimeInterval = 5
    private static let popoverSamplingInterval: TimeInterval = 2
    /// Top-process sampler; only active while the popover is on screen.
    private let processMonitor = ProcessResourceMonitor()
    /// High-memory notifier; runs for as long as the menu-bar item exists.
    private let memoryAlerts = MemoryAlertMonitor()
    private var cancellables = Set<AnyCancellable>()
    private var isScanning = false
    private var currentSymbol = ""
    private var currentTitle = ""
    private var currentAccessibilityLabel = ""
    private var attention: MenuBarAlert.Kind?
    /// Pops alerts out of the status item; created right after `super.init()`.
    private var alertPresenter: MenuBarAlertPresenter?

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        // Persist the user's show/hide choice. The item is only force-shown once
        // (first launch with this feature) so a ⌘-drag removal by the user sticks.
        statusItem.autosaveName = "PureMacSystemMonitor"
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: MenuBarSettings.didInitialShowKey) {
            if !statusItem.isVisible { statusItem.isVisible = true }
            defaults.set(true, forKey: MenuBarSettings.didInitialShowKey)
        }
        AppPresence.statusItemActive = true

        monitor.start(owner: monitorOwner, interval: Self.idleSamplingInterval)

        alertPresenter = MenuBarAlertPresenter(
            button: { [weak self] in self?.statusItem.button },
            isMainPopoverShown: { [weak self] in self?.popover.isShown ?? false },
            onAttention: { [weak self] kind in
                self?.attention = kind
                self?.refreshStatusItem()
            })

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.delegate = self
        MenuBarBridge.shared.closePopover = { [weak self] in self?.closePopover() }

        // Refresh the readout each time the monitor samples, when the display
        // preference changes, and when a scan starts or stops.
        monitor.$latestReading
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshStatusItem() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshStatusItem() }
            .store(in: &cancellables)
        MenuBarBridge.shared.$appState
            .map { state -> AnyPublisher<ScanState, Never> in
                state?.$scanState.eraseToAnyPublisher() ?? Just(ScanState.idle).eraseToAnyPublisher()
            }
            .switchToLatest()
            .receive(on: RunLoop.main)
            .sink { [weak self] scanState in
                if case .scanning = scanState { self?.isScanning = true } else { self?.isScanning = false }
                self?.refreshStatusItem()
            }
            .store(in: &cancellables)
        refreshStatusItem()
        memoryAlerts.start()
        MacHealthMonitor.shared.start()

        // Test hook: PUREMAC_ALERT_DEMO=1 shows one demo memory alert and one
        // demo health alert 3 seconds after launch.
        if ProcessInfo.processInfo.environment["PUREMAC_ALERT_DEMO"] == "1" {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard self != nil else { return }
                MenuBarAlertCenter.shared.present(.memory(
                    appName: "Demo App", path: Bundle.main.bundlePath, bytes: 3_435_973_837))
                MenuBarAlertCenter.shared.present(.health(HealthCheck(
                    kind: .storage, status: .poor, value: "5% free",
                    tip: String(localized: "Run Smart Scan or open Space Explorer"))))
            }
        }
    }

    /// Remove the status item and release every observer and sampler. Called by
    /// AppDelegate before dropping the controller so teardown runs on the main
    /// actor (a `@MainActor` deinit cannot touch isolated state safely).
    func teardown() {
        AppPresence.statusItemActive = false
        cancellables.removeAll()
        memoryAlerts.stop()
        MacHealthMonitor.shared.stop()
        alertPresenter?.teardown()
        alertPresenter = nil
        if popover.isShown { popover.performClose(nil) }
        popover.contentViewController = nil
        processMonitor.setActive(false)
        MenuBarBridge.shared.closePopover = nil
        NSStatusBar.system.removeStatusItem(statusItem)
        monitor.stop(owner: popoverOwner)
        monitor.stop(owner: monitorOwner)
    }

    // MARK: - Status item

    private func refreshStatusItem() {
        guard let button = statusItem.button else { return }

        // Scanning wins while it runs; otherwise an unacknowledged alert shows
        // an orange attention symbol.
        let symbol: String
        let tinted: Bool
        if isScanning {
            symbol = "sparkles"; tinted = false
        } else if let attention {
            symbol = attention == .memory ? "memorychip" : "heart.text.square"; tinted = true
        } else {
            symbol = "gauge.with.dots.needle.67percent"; tinted = false
        }
        let symbolKey = "\(symbol)|\(tinted)"
        if symbolKey != currentSymbol {
            currentSymbol = symbolKey
            let base = NSImage(
                systemSymbolName: symbol,
                accessibilityDescription: String(localized: "PureMac")
            )
            if tinted {
                let colored = base?.withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
                colored?.isTemplate = false
                button.image = colored ?? base
            } else {
                button.image = base
            }
        }

        let accessibilityLabel: String
        switch attention {
        case .memory?: accessibilityLabel = String(localized: "PureMac — memory alert")
        case .health?: accessibilityLabel = String(localized: "PureMac — Mac health alert")
        case nil:
            accessibilityLabel = String(localized: "PureMac, CPU \(MenuBarFormat.percent(monitor.cpuUsage))")
        }
        if accessibilityLabel != currentAccessibilityLabel {
            currentAccessibilityLabel = accessibilityLabel
            button.setAccessibilityLabel(accessibilityLabel)
            button.image?.accessibilityDescription = accessibilityLabel
        }

        // Each part carries the level of the metric it shows; `.normal` keeps
        // the default label color.
        let parts: [(String, MetricLevel)]
        switch MenuBarSettings.display {
        case .icon: parts = []
        case .cpu: parts = [(MenuBarFormat.percent(monitor.cpuUsage), monitor.cpuLevel)]
        case .memory: parts = [(MenuBarFormat.percent(monitor.memoryFraction), monitor.memoryLevel)]
        case .cpuMemory:
            parts = [(MenuBarFormat.percent(monitor.cpuUsage), monitor.cpuLevel),
                     (MenuBarFormat.percent(monitor.memoryFraction), monitor.memoryLevel)]
        case .cpuTemp:
            if let temp = monitor.cpuTemperature {
                parts = [(MenuBarFormat.compactTemperature(temp), monitor.temperatureLevel)]
            } else { parts = [(MenuBarFormat.percent(monitor.cpuUsage), monitor.cpuLevel)] }
        case .cpuAndTemp:
            if let temp = monitor.cpuTemperature {
                parts = [(MenuBarFormat.percent(monitor.cpuUsage), monitor.cpuLevel),
                         (MenuBarFormat.compactTemperature(temp), monitor.temperatureLevel)]
            } else { parts = [(MenuBarFormat.percent(monitor.cpuUsage), monitor.cpuLevel)] }
        case .network:
            parts = [("\u{2193}\(MenuBarFormat.compactRate(monitor.networkDownRate)) \u{2191}\(MenuBarFormat.compactRate(monitor.networkUpRate))", .normal)]
        }
        let text = parts.map(\.0).joined(separator: " ")
        let titleKey = parts.map { "\($0.0)#\($0.1.rawValue)" }.joined(separator: "|")
        guard titleKey != currentTitle else { return }
        currentTitle = titleKey
        if text.isEmpty {
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")
        } else {
            button.imagePosition = .imageLeading
            // Monospaced digits keep the item from jittering as values change.
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
            let title = NSMutableAttributedString(string: " ", attributes: [.font: font])
            for (index, part) in parts.enumerated() {
                if index > 0 { title.append(NSAttributedString(string: " ", attributes: [.font: font])) }
                var attributes: [NSAttributedString.Key: Any] = [.font: font]
                switch part.1 {
                case .normal: break
                case .elevated: attributes[.foregroundColor] = NSColor.systemOrange
                case .critical: attributes[.foregroundColor] = NSColor.systemRed
                }
                title.append(NSAttributedString(string: part.0, attributes: attributes))
            }
            button.attributedTitle = title
        }
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if isSecondary {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func showContextMenu() {
        if popover.isShown { popover.performClose(nil) }
        let menu = NSMenu()
        menu.addItem(menuItem(String(localized: "Open PureMac"), #selector(openApp)))
        let scan = menuItem(String(localized: "Run Smart Scan"), #selector(runSmartScan))
        scan.isEnabled = MenuBarBridge.shared.appState != nil
        menu.addItem(scan)
        menu.addItem(menuItem(String(localized: "Settings…"), #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(menuItem(String(localized: "Quit PureMac"), #selector(quitApp), key: "q"))
        // Attaching the menu only for this click keeps left-click on the popover.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func menuItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openApp() { MenuBarBridge.shared.open(section: nil) }
    @objc private func openSettings() { MenuBarBridge.shared.open(section: .settings) }
    @objc private func quitApp() { NSApp.terminate(nil) }
    @objc private func runSmartScan() { MenuBarBridge.shared.appState?.startSmartScan() }

    // MARK: - Popover

    private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // Built per presentation and released on close so nothing observes
            // AppState or the process sampler while the popover is hidden.
            let hosting = NSHostingController(rootView: MenuBarMonitorView(processes: processMonitor))
            hosting.sizingOptions = .preferredContentSize
            popover.contentViewController = hosting
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func closePopover() {
        if popover.isShown { popover.performClose(nil) }
    }

    func popoverWillShow(_ notification: Notification) {
        alertPresenter?.mainPopoverWillShow()
        monitor.start(owner: popoverOwner, interval: Self.popoverSamplingInterval)
        processMonitor.setActive(true)
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.stop(owner: popoverOwner)
        processMonitor.setActive(false)
        popover.contentViewController = nil
        alertPresenter?.mainPopoverDidClose()
    }
}
