import SwiftUI

struct ScanStudio: View {
    @EnvironmentObject private var state: AppState
    let start: () -> Void

    private var scanning: Bool {
        if case .scanning = state.scanState { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                Text(scanning ? "Scanning your Mac" : "Smart Scan")
                    .font(.system(size: 38, weight: .semibold))
                    .tracking(-0.9)
                    .minimumScaleFactor(0.78)
                    .accessibilityAddTraits(.isHeader)
                if scanning {
                    Text(LocalizedStringKey(state.currentScanCategory.isEmpty ? "Preparing scan" : state.currentScanCategory))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    ProgressView(value: state.scanProgress)
                        .tint(Tint.iris)
                        .accessibilityLabel("Scanning your Mac")
                    Button(action: state.cancelScan) {
                        Label("Stop scan", systemImage: "stop.fill")
                    }
                    .buttonStyle(ScanActionStyle())
                    .accessibilityIdentifier("dashboard.stop")
                    .help("Stopping keeps the results found so far.")
                    .padding(.top, 8)
                } else {
                    Text("Check caches, logs, and other removable files without changing them.")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: start) {
                        Label("Scan this Mac", systemImage: "viewfinder")
                    }
                    .buttonStyle(ScanActionStyle())
                    .disabled(state.deviceBackupRemovalInProgress || state.restoringCleanupItem != nil)
                    .accessibilityIdentifier("dashboard.scan")
                    .padding(.top, 12)
                    if let date = state.lastScanDate {
                        HStack(spacing: 4) {
                            Text("Last scan")
                            Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxWidth: 385, alignment: .leading)
            Spacer(minLength: 0)
            ScanAperture(progress: scanning ? state.scanProgress : nil)
                .aspectRatio(1.34, contentMode: .fit)
                .frame(minWidth: 215, idealWidth: 280, maxWidth: 335)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 12)
    }
}

private struct ScanAperture: View {
    let progress: Double?
    @Environment(\.interfaceMotionEnabled) private var motion
    @Environment(\.colorScheme) private var scheme
    @State private var start = Date()
    @State private var settled = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !motion || settled)) { timeline in
            let time = motion ? max(0, timeline.date.timeIntervalSince(start)) : 0
            let phase = progress == nil ? 4 * (1 - pow(1 - min(time / 10, 1), 2)) : time * 2.4
            Canvas { context, bounds in
                let radius = min(bounds.width * 0.43, bounds.height * 0.47)
                context.translateBy(x: bounds.width / 2, y: bounds.height / 2)
                let count = 112
                for index in 0..<count {
                    let fraction = Double(index) / Double(count)
                    let a = fraction * 2 * Double.pi - Double.pi / 2
                    let fold = sin(3 * a + phase) * 0.115 + cos(2 * a - phase * 0.67) * 0.07
                    let inner = progress == nil ? 0.34 - fold * 0.62 : 0.42
                    let outer = 0.87 + fold + 0.045 * cos(a + phase)
                    let twist = 0.39 + 0.11 * sin(phase + 2 * a)
                    func point(_ angle: Double, _ r: Double) -> CGPoint {
                        CGPoint(x: cos(angle) * r * radius * 1.12, y: sin(angle) * r * radius)
                    }
                    let from = point(a, inner)
                    let to = point(a + twist, outer)
                    var path = Path()
                    path.move(to: from)
                    path.addCurve(to: to, control1: point(a + twist * 0.58, inner + 0.10),
                                  control2: point(a + twist, outer - 0.16))
                    let warmth = pow(0.5 + 0.5 * cos(a + 1.05 - 0.28 * sin(phase)), 3)
                    let depth = 0.5 + 0.5 * cos(a * 2 + phase)
                    let light = scheme == .dark ? 0.17 : 0.0
                    let base = Color(red: 0.23 + 0.54 * warmth + light, green: 0.12 + light, blue: 0.72 + 0.18 * depth)
                    let tip = Color(red: min(1, 0.43 + 0.56 * warmth + 0.23 * depth), green: 0.45 + 0.19 * depth,
                                    blue: 1.0 - 0.57 * warmth)
                    let muted = progress.map { fraction >= $0 } ?? false
                    let pigment = Gradient(colors: [base, tip])
                    context.opacity = muted ? 0.16 : 1
                    context.stroke(path, with: .linearGradient(pigment, startPoint: from, endPoint: to),
                                   style: StrokeStyle(lineWidth: radius * 0.029, lineCap: .round))
                }
            }
        }
        .task(id: motion) {
            guard motion else { return }
            start = Date()
            settled = false
            guard progress == nil else { return }
            do { try await Task.sleep(nanoseconds: 10_000_000_000) }
            catch { return }
            settled = true
        }
        .overlay {
            if let progress {
                Text(progress, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 25, weight: .semibold)).monospacedDigit()
            }
        }
    }
}

private struct ScanActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.interfaceMotionEnabled) private var motion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 23)
            .frame(minHeight: 42)
            .foregroundStyle(.white)
            .background(Tint.iris, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.52)
            .scaleEffect(motion && configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.10 : (hovering ? 0.06 : 0))
            .animation(motion ? .easeOut(duration: 0.14) : nil, value: configuration.isPressed)
            .animation(motion ? .easeOut(duration: 0.16) : nil, value: hovering)
            .onHover { hovering = $0 && enabled }
    }
}
