import SwiftUI
import AppKit

/// Zero-size helper that captures SwiftUI's `openWindow` action into
/// `WindowOpener.shared` when the main window appears, so the AppKit menu-bar
/// popover can reopen the window after it's been closed.
struct WindowOpenerCapture: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear { WindowOpener.shared.open = { id in openWindow(id: id) } }
            .background(MainWindowReference())
    }
}

private struct MainWindowReference: NSViewRepresentable {
    func makeNSView(context: Context) -> ReferenceView { ReferenceView() }
    func updateNSView(_ nsView: ReferenceView, context: Context) {}

    final class ReferenceView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { WindowOpener.shared.mainWindow = window }
        }
    }
}

/// Contrast-boosted text styles for content over the popover's translucent
/// material, where `.secondary` can wash out against a bright wallpaper.
enum MenuBarInk {
    /// Labels and section headers.
    static let label = Color.primary.opacity(0.72)
    /// Footnotes and captions; still well above `.tertiary`.
    static let caption = Color.primary.opacity(0.64)
    /// Empty track behind a meter bar.
    static let track = Color.primary.opacity(0.18)
}

/// Layout direction for menu-bar surfaces, mirroring the main app's rule: the
/// forced-RTL default wins, otherwise the preferred localization decides.
enum MenuBarLayout {
    static let direction: LayoutDirection = {
        if UserDefaults.standard.bool(forKey: "NSForceRightToLeftWritingDirection") { return .rightToLeft }
        let language = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }()
}

/// Reports a view's height up the tree.
private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private extension View {
    /// Publishes this view's laid-out height through `HeightKey`.
    func reportHeight() -> some View {
        background(GeometryReader { Color.clear.preference(key: HeightKey.self, value: $0.size.height) })
    }
}

/// Command-center panel hosted in the menu-bar `NSPopover` (via
/// `NSHostingController`): live system stats, top processes, Smart Scan status
/// and quick access to PureMac's tools. Scan state comes from the shared
/// `AppState` through `MenuBarBridge`; sections that need it appear once it exists.
struct MenuBarMonitorView: View {
    @ObservedObject var processes: ProcessResourceMonitor
    @ObservedObject private var monitor = SystemMonitor.shared
    @ObservedObject private var bridge = MenuBarBridge.shared

    private static let tools: [AppSection] = [
        .apps, .orphans, .spaceExplorer, .duplicates, .appUpdates, .protection,
    ]

    /// Measured height of the scrollable middle; nil until first layout.
    @State private var contentHeight: CGFloat?
    /// Measured height of the pinned header, dividers and footer.
    @State private var chromeHeight: CGFloat = 110

    /// Tallest the whole popover may be: the visible screen minus a margin, capped.
    private var maxPopoverHeight: CGFloat {
        min((NSScreen.main?.visibleFrame.height ?? 800) - 60, 820)
    }

    var body: some View {
        let maxScroll = max(120, maxPopoverHeight - chromeHeight - 28)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                MenuBarHeader(appState: bridge.appState)
                Divider()
            }
            .reportHeight()
            .onPreferenceChange(HeightKey.self) { headerHeight = $0 }

            ScrollView(.vertical, showsIndicators: false) {
                scrollContent
                    .fixedSize(horizontal: false, vertical: true)
                    .reportHeight()
                    .onPreferenceChange(HeightKey.self) { contentHeight = $0 }
            }
            .frame(height: min(contentHeight ?? maxScroll, maxScroll))

            VStack(alignment: .leading, spacing: 12) {
                Divider()
                footer
            }
            .reportHeight()
            .onPreferenceChange(HeightKey.self) { footerHeight = $0 }
        }
        .padding(14)
        .frame(width: 320)
        .environment(\.layoutDirection, MenuBarLayout.direction)
        .onChange(of: headerHeight) { _ in chromeHeight = headerHeight + footerHeight + 24 }
        .onChange(of: footerHeight) { _ in chromeHeight = headerHeight + footerHeight + 24 }
        // The owning MenuBarController keeps telemetry alive for the status
        // item and popover together, and releases it explicitly on teardown.
    }

    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    private var scrollContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            MacHealthCard()

            stats

            Divider()
            topProcesses

            if let appState = bridge.appState {
                Divider()
                MenuBarScanCard(appState: appState)
            }

            Divider()
            toolsGrid
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Stats

    private var stats: some View {
        VStack(spacing: 10) {
            MeterRow(title: "CPU", tint: MetricTint.cpu, level: monitor.cpuLevel,
                     fraction: monitor.cpuUsage,
                     detail: MenuBarFormat.percent(monitor.cpuUsage),
                     history: monitor.cpuHistory)
            if let temperature = monitor.cpuTemperature {
                MeterRow(title: "CPU Temperature", tint: MetricTint.temperature, level: monitor.temperatureLevel,
                         fraction: (temperature - 30) / (100 - 30),
                         detail: MenuBarFormat.temperature(temperature),
                         history: monitor.cpuTemperatureHistory.map { ($0 - 30) / (100 - 30) })
            }
            MeterRow(title: "Memory", tint: MetricTint.memory, level: monitor.memoryLevel,
                     fraction: monitor.memoryFraction,
                     detail: "\(MenuBarFormat.bytes(monitor.memoryUsed, style: .memory)) / \(MenuBarFormat.bytes(monitor.memoryTotal, style: .memory))",
                     history: monitor.memoryHistory)
            MeterRow(title: "Disk", tint: MetricTint.disk,
                     fraction: monitor.diskFraction,
                     detail: String(localized: "\(MenuBarFormat.bytes(max(0, monitor.diskTotal - monitor.diskUsed))) free of \(MenuBarFormat.bytes(monitor.diskTotal))"))
            HStack {
                Text("Network")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MenuBarInk.label)
                Spacer()
                HStack(spacing: 10) {
                    Label(MenuBarFormat.rate(monitor.networkDownRate), systemImage: "arrow.down")
                    Label(MenuBarFormat.rate(monitor.networkUpRate), systemImage: "arrow.up")
                }
                .labelStyle(.titleAndIcon)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
            }
            if let battery = monitor.batteryFraction {
                MeterRow(title: "Battery", tint: battery <= 0.2 && !monitor.batteryIsCharging && !monitor.batteryOnAC ? Tint.red : MetricTint.battery,
                         fraction: battery,
                         detail: MenuBarFormat.percent(battery),
                         chargingIndicator: monitor.batteryIsCharging)
            }
        }
    }

    // MARK: Top processes

    private var topConsumers: [ProcessResourceConsumer] {
        Array(ProcessResourceMath.sorted(processes.consumers, by: .cpu).prefix(3))
    }

    /// True until the sampler has produced its first consumers.
    private var isWarmingUp: Bool { topConsumers.isEmpty }

    private var topProcesses: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Top Processes")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MenuBarInk.label)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    bridge.open(section: .performance)
                } label: {
                    HStack(spacing: 3) {
                        Text("Performance")
                        Image(systemName: "chevron.forward").font(.system(size: 10, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .frame(minHeight: 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
            }
            if isWarmingUp {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 4).frame(width: 16, height: 16)
                        Text("Placeholder app")
                            .font(.system(size: 12))
                        Spacer(minLength: 8)
                        Text("00%")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                    .redacted(reason: .placeholder)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Measuring…"))
            } else {
                ForEach(topConsumers) { consumer in
                    HStack(spacing: 8) {
                        if let icon = processes.icon(for: consumer) {
                            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                        } else {
                            Image(systemName: "gearshape")
                                .frame(width: 16, height: 16)
                                .foregroundStyle(MenuBarInk.label)
                        }
                        Text(consumer.name)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 8)
                        Text(consumer.cpuFraction.map { MenuBarFormat.percent($0) } ?? "–")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(MenuBarInk.label)
                    }
                }
            }
        }
    }

    // MARK: Tools

    private var toolsGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(Self.tools, id: \.self) { section in
                Button {
                    bridge.open(section: section)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: section.tool.symbol)
                            .font(.system(size: 15))
                            .frame(height: 18)
                        Text(LocalizedStringKey(section.tool.name))
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MenuBarTileStyle())
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button {
                bridge.open(section: nil)
            } label: {
                Text("Open PureMac")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Spacer()

            Button {
                NSApp.terminate(nil)
            } label: {
                Text("Quit PureMac")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

// MARK: - Header

private struct MenuBarHeader: View {
    let appState: AppState?

    var body: some View {
        HStack(spacing: 7) {
            if let appIcon = NSImage(named: "AppIcon") {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }
            Text("PureMac")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            Spacer()
            if let appState {
                MenuBarStatusText(appState: appState)
            }
            Button {
                MenuBarBridge.shared.open(section: .settings)
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(MenuBarInk.label)
            .help("Settings")
            .accessibilityLabel(Text("Settings"))
        }
    }
}

/// "Scanning…" / "Cleaning…" while work is active; empty otherwise.
private struct MenuBarStatusText: View {
    @ObservedObject var appState: AppState

    var body: some View {
        switch appState.scanState {
        case .scanning:
            status(Text("Scanning…"))
        case .cleaning:
            status(Text("Cleaning…"))
        default:
            EmptyView()
        }
    }

    private func status(_ text: Text) -> some View {
        text
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(MenuBarInk.label)
    }
}

// MARK: - Smart Scan card

/// Smart Scan status and actions. Cleaning is never started from here: finished
/// scans hand off to the main window's review flow.
private struct MenuBarScanCard: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var scheduler: SchedulerService

    init(appState: AppState) {
        self.appState = appState
        _scheduler = ObservedObject(wrappedValue: appState.scheduler)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Smart Scan", systemImage: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MenuBarInk.label)
                .accessibilityAddTraits(.isHeader)

            switch appState.scanState {
            case .idle:
                Button { appState.startSmartScan() } label: {
                    Text("Run Smart Scan").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            case .scanning(let progress, let category):
                ProgressView(value: max(0, min(1, progress)))
                HStack {
                    Text(category.isEmpty ? String(localized: "Scanning…") : category)
                        .font(.system(size: 11))
                        .foregroundStyle(MenuBarInk.label)
                        .lineLimit(1)
                    Spacer()
                    Button("Cancel") { appState.cancelScan() }
                        .controlSize(.small)
                }
            case .completed:
                Text(appState.totalJunkSize > 0
                     ? String(localized: "\(MenuBarFormat.bytes(appState.totalJunkSize)) of junk found")
                     : String(localized: "No junk found"))
                    .font(.system(size: 13, weight: .semibold))
                HStack {
                    Button {
                        MenuBarBridge.shared.open(section: .cleaning(.smartScan))
                    } label: {
                        Text("Review & Clean")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("Scan again") { appState.startSmartScan() }
                        .controlSize(.small)
                }
            case .cleaning(let progress):
                ProgressView(value: max(0, min(1, progress)))
                Text("Cleaning…")
                    .font(.system(size: 11))
                    .foregroundStyle(MenuBarInk.label)
            case .cleaned:
                Text(String(localized: "Freed \(MenuBarFormat.bytes(appState.totalFreedSpace))"))
                    .font(.system(size: 13, weight: .semibold))
                Button("Scan again") { appState.startSmartScan() }
                    .controlSize(.small)
            }

            if let last = appState.lastScanDate {
                // Re-evaluated every 30 s so the relative time stays fresh while open.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text("Last scan: \(Self.relative(last, now: context.date))")
                        .font(.system(size: 11))
                        .foregroundStyle(MenuBarInk.caption)
                }
            }
            if scheduler.config.isEnabled, let next = scheduler.config.nextRunDate {
                Text("Next scheduled cleaning: \(next.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 11))
                    .foregroundStyle(MenuBarInk.caption)
            }
            if !appState.hasFullDiskAccess {
                Button {
                    MenuBarBridge.shared.open(section: .settings)
                } label: {
                    Label("Full Disk Access needed for a complete scan", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(MetricTint.elevatedText)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private static func relative(_ date: Date, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        // Within the last minute (or a clock that reads slightly ahead) the
        // formatter says "in 0 sec"; say "just now" instead.
        if now.timeIntervalSince(date) < 60 { return String(localized: "just now") }
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

// MARK: - Components

private struct MenuBarTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : 0.06))
            )
    }
}

/// Tiny line chart of 0...1 samples, oldest first.
private struct Sparkline: View {
    let values: [Double]
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            Path { path in
                guard values.count > 1 else { return }
                let step = geo.size.width / CGFloat(max(1, SystemMonitor.historyLength - 1))
                let startX = geo.size.width - step * CGFloat(values.count - 1)
                for (index, value) in values.enumerated() {
                    let point = CGPoint(
                        x: startX + step * CGFloat(index),
                        y: geo.size.height * (1 - CGFloat(max(0, min(1, value))))
                    )
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
            .stroke(tint, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// One labeled meter: title on the left, a thin tinted progress bar, and a
/// trailing numeric detail. Every row reserves the same trailing slot (a
/// sparkline for CPU/Memory, empty otherwise) so all bars share one width.
private struct MeterRow: View {
    let title: LocalizedStringKey
    let tint: Color
    var level: MetricLevel = .normal
    let fraction: Double
    let detail: String
    var history: [Double]?
    var chargingIndicator = false

    @Environment(\.interfaceMotionEnabled) private var motionEnabled

    /// Text-weight form of `displayTint`; the bar fill alone is too light for text.
    private var displayText: Color {
        switch level {
        case .normal: return .primary
        case .elevated: return MetricTint.elevatedText
        case .critical: return MetricTint.criticalText
        }
    }

    private var displayTint: Color {
        switch level {
        case .normal: return tint
        case .elevated: return Tint.orange
        case .critical: return Tint.red
        }
    }

    private var accessibleDetail: String {
        switch level {
        case .normal: return detail
        case .elevated: return detail + ", " + String(localized: "high")
        case .critical: return detail + ", " + String(localized: "critical")
        }
    }

    private static let trailingSlot: CGFloat = 64

    private var clamped: Double { max(0, min(1, fraction)) }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MenuBarInk.label)
                Spacer()
                if chargingIndicator {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(MenuBarInk.label)
                        .accessibilityLabel(Text("Charging"))
                }
                // Shape as well as hue: circle = high, triangle = critical.
                if level != .normal {
                    Image(systemName: level == .critical ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(displayText)
                }
                Text(detail)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(displayText)
            }
            HStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(MenuBarInk.track)
                        Capsule()
                            .fill(displayTint)
                            .frame(width: max(2, geo.size.width * clamped))
                    }
                }
                .frame(height: 6)
                Group {
                    if let history {
                        Sparkline(values: history, tint: displayTint)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: Self.trailingSlot, height: 14)
            }
        }
        .animation(motionEnabled ? .easeInOut(duration: 0.3) : nil, value: level)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(accessibleDetail + (chargingIndicator ? ", " + String(localized: "Charging") : "")))
    }
}

/// Compact "Mac Health" summary with an expandable list of individual checks.
private struct MacHealthCard: View {
    @ObservedObject private var health = MacHealthMonitor.shared
    @AppStorage(MacHealthSettings.expandedKey) private var expanded = false

    private func tint(_ status: HealthStatus) -> Color {
        switch status {
        case .good: return Tint.green
        case .fair: return Tint.orange
        case .poor: return Tint.red
        }
    }

    private func statusWord(_ status: HealthStatus) -> String {
        switch status {
        case .good: return String(localized: "good")
        case .fair: return String(localized: "fair")
        case .poor: return String(localized: "poor")
        }
    }

    private var overallTint: Color {
        switch health.label {
        case .good: return Tint.green
        case .fair: return Tint.orange
        case .needsAttention: return Tint.red
        }
    }

    /// Text-weight form of `overallTint` for the status label.
    private var overallText: Color {
        switch health.label {
        case .good: return MetricTint.goodText
        case .fair: return MetricTint.elevatedText
        case .needsAttention: return MetricTint.criticalText
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(MotionTokens.snappy) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        // Inset by half the line width so the stroke stays inside
                        // the frame; a centered stroke gets clipped flat at the edges.
                        Circle().inset(by: 1.5).stroke(MenuBarInk.track, lineWidth: 3)
                        Circle()
                            .inset(by: 1.5)
                            .trim(from: 0, to: CGFloat(health.score) / 100)
                            .stroke(overallTint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 16, height: 16)
                    Text("Mac Health")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MenuBarInk.label)
                    Spacer()
                    Text("\(health.label.title) \u{00B7} \(health.score)")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(overallText)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(MenuBarInk.label)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .frame(minHeight: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Mac Health, \(health.label.title), score \(health.score)"))
            .accessibilityValue(Text(expanded ? "Expanded" : "Collapsed"))
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(health.checks) { check in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Image(systemName: check.symbol)
                                    .font(.system(size: 11))
                                    .frame(width: 14)
                                    .foregroundStyle(MenuBarInk.label)
                                Text(check.name).font(.system(size: 11))
                                Spacer(minLength: 6)
                                Text(check.value)
                                    .font(.system(size: 11))
                                    .foregroundStyle(MenuBarInk.label)
                                    .lineLimit(1)
                                Circle().fill(tint(check.status)).frame(width: 7, height: 7)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text("\(check.name): \(check.value), \(statusWord(check.status))"))
                            if let tip = check.tip {
                                tipRow(check, tip: tip)
                            }
                        }
                    }
                }
                .padding(.leading, 2)
            }
        }
        .onAppear { health.refresh() }
    }

    @ViewBuilder
    private func tipRow(_ check: HealthCheck, tip: String) -> some View {
        if let destination = check.destination {
            Button {
                MenuBarBridge.shared.open(section: destination)
            } label: {
                HStack(spacing: 3) {
                    Text(tip)
                    Image(systemName: "chevron.forward").font(.system(size: 10, weight: .semibold))
                }
                .font(.system(size: 11))
                .fontWeight(.medium)
                .frame(minHeight: 20, alignment: .leading)
                .contentShape(Rectangle())
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .padding(.leading, 20)
        } else {
            Text(tip)
                .font(.system(size: 11))
                .foregroundStyle(MenuBarInk.caption)
                .padding(.leading, 20)
        }
    }
}
