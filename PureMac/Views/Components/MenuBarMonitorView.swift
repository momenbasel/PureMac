import SwiftUI
import AppKit

/// Zero-size helper that captures SwiftUI's `openWindow` action into
/// `WindowOpener.shared` when the main window appears, so the AppKit menu-bar
/// popover can reopen the window after it's been closed.
struct WindowOpenerCapture: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                WindowOpener.shared.appState = appState
                WindowOpener.shared.open = { id in openWindow(id: id) }
            }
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

extension AppState {
    var menuScanAction: LocalizedStringKey {
        switch scanState {
        case .idle: return allResults.isEmpty ? "Scan this Mac" : "Review scan results"
        case .scanning: return "Scanning your Mac"
        case .completed: return "Review scan results"
        case .cleaning: return "Cleaning selected items"
        case .cleaned: return "Cleanup receipt"
        }
    }

    var menuScanAvailable: Bool {
        !showCleanConfirmation && !isRemovingAppFiles && appRemovalReview == nil && !deviceBackupRemovalInProgress &&
            restoringCleanupItem == nil && !isScanningAppFiles && !PermissionCoordinator.shared.isRequesting
    }

    func performMenuScanAction() {
        guard menuScanAvailable, scanState == .idle else { return }
        if allResults.isEmpty { startSmartScan() }
        else { scanState = .completed }
    }
}

struct MenuBarMonitorView: View {
    @ObservedObject var metrics: MenuBarMetrics
    @ObservedObject var processes: ProcessResourceMonitor
    let appState: AppState?
    let open: (AppSection?, Bool) -> Void
    @State private var sort: ProcessResourceSort = .cpu

    private var sample: MenuBarSample { metrics.sample }
    private let tools: [AppSection] = [.apps, .orphans, .spaceExplorer, .duplicates, .appUpdates, .protection]

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 29, height: 29)
                    .accessibilityHidden(true)
                Text("System Monitor").font(.headline)
                Spacer()
                Button { open(.settings, false) } label: {
                    Image(systemName: "gearshape").frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .help("Settings")
                .accessibilityLabel("Settings")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    status
                    ForEach(MenuMetric.allCases) { metric in
                        if metric != .temperature || sample.values[metric] != nil {
                            MenuBarMeter(metric: metric, sample: sample, history: metrics.history[metric] ?? [])
                        } else if metrics.display == .temperature || metrics.display == .cpuTemperature {
                            Text("Temperature unavailable").foregroundStyle(.secondary)
                        }
                    }
                    if let rate = sample.network {
                        LabeledContent("Network", value: rate)
                    }
                    if let battery = sample.battery {
                        LabeledContent("Battery", value: battery)
                    }
                    Divider()
                    topProcesses
                }
                .font(.callout.monospacedDigit())
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
            }
            if let appState {
                MenuScanButton(state: appState) { open(.cleaning(.smartScan), true) }
            }
            Divider()
            HStack {
                Button("Open PureMac") { open(nil, false) }
                Menu("Tools") {
                    ForEach(tools, id: \.self) { section in
                        Button { open(section, false) } label: {
                            Label(LocalizedStringKey(section.tool.name), systemImage: section.tool.symbol)
                        }
                    }
                }
                .fixedSize()
                Spacer()
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power").frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("Quit PureMac")
                .accessibilityLabel("Quit PureMac")
            }
        }
        .padding(15)
    }

    private var status: some View {
        let count = sample.values.count
        let passing = sample.inRangeCount
        let elevated = !sample.exceeded.isEmpty || sample.alert != nil
        let tint = elevated ? Tint.orange : Tint.teal
        return Button {
            open(.performance, false)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(tint.opacity(0.17), lineWidth: 4)
                    Circle().trim(from: 0, to: CGFloat(passing) / CGFloat(max(count, 1)))
                        .stroke(tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(verbatim: count == 0 ? "–" : "\(passing)/\(count)").font(.callout.bold())
                }
                .frame(width: 44, height: 44)
                .accessibilityLabel("Measurements within limits")
                .accessibilityValue(Text(verbatim: "\(passing)/\(count)"))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        if elevated { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint) }
                        if count == 0 { Text("Unavailable") }
                        else if elevated { Text("High usage") }
                        else { Text("Within limits") }
                    }
                    .font(.headline)
                    if let detail = sample.alert ?? (elevated ? sample.exceeded.joined(separator: " · ") : nil) {
                        Text(verbatim: detail).lineLimit(2).help(detail)
                    } else {
                        Text("Performance")
                    }
                }
                Spacer()
                Image(systemName: "chevron.forward").font(.caption).accessibilityHidden(true)
            }
            .padding(12)
            .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Performance")
    }

    private var topProcesses: some View {
        let rows = ProcessResourceMath.sorted(processes.consumers, by: sort).prefix(3)
        return VStack(spacing: 7) {
            HStack {
                Text("Apps and processes").font(.headline)
                Spacer()
                Picker("Review by", selection: $sort) {
                    Text("CPU").tag(ProcessResourceSort.cpu)
                    Text("Memory").tag(ProcessResourceSort.memory)
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            if processes.samplingFailed {
                Text("Process information is unavailable. Try Activity Monitor for more detail.")
            } else if processes.isWarmingUp && sort == .cpu {
                Text("Measuring apps and processes…").foregroundStyle(.secondary)
            } else {
                ForEach(rows) { row in
                    HStack(spacing: 7) {
                        if let icon = processes.icon(for: row) {
                            Image(nsImage: icon).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                        }
                        Text(verbatim: row.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if sort == .cpu {
                            Text(verbatim: MenuMetric.cpu.format(row.cpuFraction.map { $0 * 100 }))
                        } else {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: row.residentBytes), countStyle: .memory))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct MenuScanButton: View {
    @ObservedObject var state: AppState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(state.menuScanAction, systemImage: "viewfinder")
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .controlSize(.large)
        .buttonStyle(.borderedProminent)
        .disabled(!state.menuScanAvailable)
    }
}

private struct MenuBarMeter: View {
    let metric: MenuMetric
    let sample: MenuBarSample
    let history: [Double]

    private var tint: Color {
        switch metric {
        case .cpu: return Tint.blue
        case .memory: return Tint.purple
        case .disk: return Tint.teal
        case .temperature: return Tint.orange
        }
    }

    private var detail: String {
        if metric == .memory { return sample.memoryDetail ?? "" }
        if metric == .disk { return sample.diskDetail ?? "" }
        return ""
    }

    var body: some View {
        let high = sample.aboveLimit(metric)
        let fraction = min(1, max(0, (sample.values[metric] ?? 0) / 100))
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(metric.name).fontWeight(.medium)
                if high {
                    Image(systemName: "arrow.up.circle.fill")
                        .foregroundStyle(Tint.orange)
                        .accessibilityLabel("Above threshold")
                }
                Spacer()
                if detail.isEmpty || metric == .memory {
                    Canvas { context, size in
                        guard history.count > 1 else { return }
                        var path = Path()
                        for (index, value) in history.enumerated() {
                            let point = CGPoint(x: size.width * CGFloat(index) / CGFloat(history.count - 1),
                                                y: size.height * (1 - min(1, value / 100)))
                            if index == 0 { path.move(to: point) }
                            else { path.addLine(to: point) }
                        }
                        context.stroke(path, with: .color(tint), lineWidth: 1.5)
                    }
                    .frame(maxWidth: metric == .memory ? 54 : 94, maxHeight: 16)
                    .frame(height: 16)
                    .accessibilityHidden(true)
                }
                if !detail.isEmpty {
                    Text(detail).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                }
                Text(sample.detail(metric)).fontWeight(.semibold).frame(minWidth: 42, alignment: .trailing)
            }
            GeometryReader { proxy in
                Capsule().fill(Color.primary.opacity(0.09))
                    .overlay(alignment: .leading) {
                        Capsule().fill(tint).frame(width: proxy.size.width * fraction)
                    }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .combine)
    }
}
