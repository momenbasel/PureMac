import AppKit
import SwiftUI

/// One alert shown as a bubble under the menu-bar icon.
struct MenuBarAlert: Identifiable {
    enum Kind { case memory, health }

    /// A button on the bubble. The handler runs on the main actor.
    struct Action {
        let title: String
        let handler: @MainActor () -> Void
    }

    /// Stable identity used to de-duplicate (a newer alert replaces an older
    /// one with the same id, e.g. the same app).
    let id: String
    let kind: Kind
    let title: String
    let message: String
    /// App icon; wins over `symbolName` when present.
    var icon: NSImage?
    var symbolName: String?
    var tint: Color = .orange
    var primary: Action?
    var secondary: Action?
}

extension MenuBarAlert {
    /// A high-memory alert for the app bundle at `path`.
    @MainActor
    static func memory(appName: String, path: String, bytes: UInt64) -> MenuBarAlert {
        let gigabytes = Double(bytes) / 1_073_741_824
        let totalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        let percent = totalGB > 0 ? Int((gigabytes / totalGB * 100).rounded()) : 0
        let used = String(format: "%.1f", gigabytes)
        let total = Int(totalGB.rounded())
        return MenuBarAlert(
            id: "memory:\(path)",
            kind: .memory,
            title: String(localized: "\(appName) is using a lot of memory"),
            message: String(localized: "\(appName) is using \(used) GB of memory (\(percent)% of your Mac's \(total) GB)."),
            icon: NSWorkspace.shared.icon(forFile: path),
            primary: Action(title: String(localized: "Quit \(appName)")) {
                // Graceful terminate only; the app may still prompt to save work.
                for app in NSWorkspace.shared.runningApplications where app.bundleURL?.path == path {
                    app.terminate()
                }
            },
            secondary: Action(title: String(localized: "Show Performance")) {
                MenuBarBridge.shared.open(section: .performance)
            })
    }

    /// A health alert for the worst failing check.
    @MainActor
    static func health(_ check: HealthCheck) -> MenuBarAlert {
        var primary: Action?
        if let destination = check.destination {
            let title: String
            switch destination {
            case .spaceExplorer: title = String(localized: "Open Space Explorer")
            case .performance: title = String(localized: "Open Performance")
            case .settings: title = String(localized: "Open Settings")
            default: title = String(localized: "Open PureMac")
            }
            primary = Action(title: title) { MenuBarBridge.shared.open(section: destination) }
        }
        return MenuBarAlert(
            id: "health:\(check.kind.rawValue)",
            kind: .health,
            title: String(localized: "Your Mac needs attention"),
            message: "\(check.name): \(check.value). \(check.tip ?? "")"
                .trimmingCharacters(in: .whitespaces),
            symbolName: check.symbol,
            tint: check.status == .poor ? .red : .orange,
            primary: primary)
    }
}

/// Hook the monitors use to raise alerts. The presenter registers itself as
/// the handler, so monitors never reference the menu-bar controller.
@MainActor
final class MenuBarAlertCenter {
    static let shared = MenuBarAlertCenter()
    var handler: ((MenuBarAlert) -> Void)?
    private init() {}

    func present(_ alert: MenuBarAlert) { handler?(alert) }

    /// Whether alerts should ALSO go to macOS Notification Center.
    static var systemNotificationsEnabled: Bool {
        UserDefaults.standard.bool(forKey: MenuBarSettings.systemNotificationsKey)
    }
}

/// Hosting view that reacts to the first click even though the bubble's window
/// is never key (the bubble must not steal focus from whatever is being typed).
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows alerts in a second, non-activating popover anchored to the status
/// item. One bubble at a time; extra alerts wait in a small FIFO queue.
@MainActor
final class MenuBarAlertPresenter: NSObject, NSPopoverDelegate {
    static let displayDuration: TimeInterval = 12
    static let queueCapacity = 5

    private let buttonProvider: () -> NSStatusBarButton?
    private let isMainPopoverShown: () -> Bool
    private let onAttentionChange: (MenuBarAlert.Kind?) -> Void

    private var current: MenuBarAlert?
    private var queue: [MenuBarAlert] = []
    private var bubble: NSPopover?
    private var timer: Timer?
    private var isHovering = false
    private var mainPopoverOpen = false
    private var lastAttention: MenuBarAlert.Kind?

    /// - Parameters:
    ///   - button: the status item's button, or nil when it is gone.
    ///   - isMainPopoverShown: whether the main popover is currently on screen.
    ///   - onAttention: called with the kind to flag on the status item, or nil to clear it.
    init(button: @escaping () -> NSStatusBarButton?,
         isMainPopoverShown: @escaping () -> Bool,
         onAttention: @escaping (MenuBarAlert.Kind?) -> Void) {
        self.buttonProvider = button
        self.isMainPopoverShown = isMainPopoverShown
        self.onAttentionChange = onAttention
        super.init()
        MenuBarAlertCenter.shared.handler = { [weak self] in self?.present($0) }
    }

    /// Queue `alert` and show it as soon as nothing else is in the way.
    func present(_ alert: MenuBarAlert) {
        if current?.id == alert.id {
            // Same subject as the visible bubble: refresh it in place.
            current = alert
            display(alert)
            return
        }
        queue.removeAll { $0.id == alert.id }
        queue.append(alert)
        while queue.count > Self.queueCapacity { queue.removeFirst() }
        updateAttention()
        showNextIfPossible()
    }

    /// The main popover is about to open: the user is looking at PureMac, so
    /// whatever was pending counts as acknowledged.
    func mainPopoverWillShow() {
        mainPopoverOpen = true
        queue.removeAll()
        closeBubble()
        current = nil
        updateAttention()
    }

    /// The main popover closed: release anything that arrived meanwhile.
    func mainPopoverDidClose() {
        mainPopoverOpen = false
        showNextIfPossible()
    }

    /// Drop everything; used when the status item goes away.
    func teardown() {
        MenuBarAlertCenter.shared.handler = nil
        queue.removeAll()
        current = nil
        closeBubble()
    }

    // MARK: - Showing

    private func showNextIfPossible() {
        guard current == nil, !queue.isEmpty else { return }
        guard !mainPopoverOpen, !isMainPopoverShown() else { return }
        guard buttonProvider()?.window != nil else {
            // Nothing to anchor to (item hidden or removed); don't keep a stale badge.
            queue.removeAll()
            updateAttention()
            return
        }
        let next = queue.removeFirst()
        current = next
        display(next)
        updateAttention()
    }

    private func display(_ alert: MenuBarAlert) {
        guard let button = buttonProvider(), button.window != nil else {
            current = nil
            closeBubble()
            updateAttention()
            return
        }
        closeBubble()
        isHovering = false

        let view = MenuBarAlertView(
            alert: alert,
            onAction: { [weak self] action in
                action.handler()
                self?.dismissCurrent()
            },
            onDismiss: { [weak self] in self?.dismissCurrent() },
            onHover: { [weak self] inside in self?.setHovering(inside) })
        let hosting = FirstMouseHostingView(rootView: view)
        let controller = NSViewController()
        controller.view = hosting

        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = controller
        popover.contentSize = hosting.fittingSize
        bubble = popover
        // No NSApp.activate / makeKey: the user may be typing in another app.
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        announce(alert)
        // Alerts are silent by design: the bubble and the orange icon are enough.
        startTimer()
    }

    /// Tells VoiceOver about the alert; the bubble never takes focus, so it
    /// would otherwise go unnoticed.
    private func announce(_ alert: MenuBarAlert) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: "\(alert.title). \(alert.message)",
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    private func closeBubble() {
        stopTimer()
        if let bubble {
            bubble.delegate = nil
            bubble.close()
        }
        bubble = nil
    }

    private func dismissCurrent() {
        guard current != nil else { return }
        current = nil
        closeBubble()
        updateAttention()
        // Let the close animation finish before the next bubble appears.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            self?.showNextIfPossible()
        }
    }

    // MARK: - Timer

    private func setHovering(_ inside: Bool) {
        isHovering = inside
        if inside { stopTimer() } else if current != nil { startTimer() }
    }

    private func startTimer() {
        stopTimer()
        guard !isHovering else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.displayDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissCurrent() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Attention

    private func updateAttention() {
        let kind = current?.kind ?? queue.first?.kind
        guard kind != lastAttention else { return }
        lastAttention = kind
        onAttentionChange(kind)
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        // The system closed the bubble on its own; treat it as dismissed.
        guard let closed = notification.object as? NSPopover, closed === bubble else { return }
        bubble = nil
        dismissCurrent()
    }
}

/// SwiftUI content of the alert bubble.
struct MenuBarAlertView: View {
    let alert: MenuBarAlert
    let onAction: (MenuBarAlert.Action) -> Void
    let onDismiss: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                icon
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(alert.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(alert.message)
                        .font(.subheadline)
                        .foregroundStyle(MenuBarInk.label)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if let primary = alert.primary {
                    Button(primary.title) { onAction(primary) }
                        .buttonStyle(.borderedProminent)
                }
                if let secondary = alert.secondary {
                    Button(secondary.title) { onAction(secondary) }
                        .buttonStyle(.bordered)
                }
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(MenuBarInk.label)
                .help(Text("Dismiss"))
                .accessibilityLabel(Text("Dismiss"))
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 300)
        .environment(\.layoutDirection, MenuBarLayout.direction)
        .onHover(perform: onHover)
    }

    @ViewBuilder
    private var icon: some View {
        if let image = alert.icon {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: alert.symbolName ?? "exclamationmark.triangle.fill")
                .font(.system(size: 26))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(alert.tint)
        }
    }
}
