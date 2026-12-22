import SwiftUI

struct ScanStudio: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.interfaceMotionEnabled) private var motion
    let start: () -> Void
    let headingFocused: AccessibilityFocusState<Bool>.Binding

    private var scanning: Bool {
        if case .scanning = state.scanState { return true }
        return false
    }

    var body: some View {
        let secondary = Color(rgb: 0xD5E4FF)
        ZStack(alignment: .leading) {
            Color.clear.aspectRatio(3.34, contentMode: .fit)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(scanning ? "Scanning your Mac" : "Smart Scan")
                        .font(.system(size: scanning ? 31 : 39, weight: .bold))
                        .foregroundStyle(.white)
                        .tracking(-1.2)
                        .minimumScaleFactor(0.78)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused(headingFocused)
                    if scanning {
                        Text(LocalizedStringKey(state.currentScanCategory.isEmpty ? "Preparing scan" : state.currentScanCategory))
                            .font(.title3)
                            .foregroundStyle(secondary)
                        HStack(spacing: 12) {
                            GeometryReader { proxy in
                                Capsule()
                                    .fill(.white.opacity(0.22))
                                    .overlay(alignment: .leading) {
                                        Capsule()
                                            .fill(LinearGradient(colors: [Color(rgb: 0x66D5FF), Color(rgb: 0x80FFE5)],
                                                                 startPoint: .leading, endPoint: .trailing))
                                            .frame(width: proxy.size.width * state.scanProgress)
                                    }
                                    .animation(motion ? .easeOut(duration: 0.32) : nil, value: state.scanProgress)
                            }
                            .frame(height: 8)
                            .accessibilityRepresentation {
                                ProgressView(value: state.scanProgress).accessibilityLabel("Scanning your Mac")
                            }
                            Text(state.scanProgress, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit().font(.headline)
                                .foregroundStyle(.white)
                                .accessibilityHidden(true)
                        }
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
                            .foregroundStyle(secondary)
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
                            .foregroundStyle(secondary)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .frame(maxWidth: 302, alignment: .leading)
                Spacer(minLength: 235)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 20)
        }
        .background { ScanDisplay(progress: scanning ? state.scanProgress : nil) }
        .clipped()
    }
}

private struct ScanDisplay: View {
    let progress: Double?
    @Environment(\.layoutDirection) private var direction
    @Environment(\.interfaceMotionEnabled) private var motion
    @State private var start = Date()
    @State private var settled = false
    @State private var replay = 0

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let scale = min(size.width / 780, size.height / 250)
            ZStack {
                Canvas { context, bounds in
                    let frame = Path(CGRect(origin: .zero, size: bounds))
                    context.fill(frame, with: .linearGradient(Gradient(colors: [
                        Color(rgb: 0x0C1C46), Color(rgb: 0x153994), Color(rgb: 0x4234C0)
                    ]), startPoint: .zero, endPoint: CGPoint(x: bounds.width, y: bounds.height)))
                    context.scaleBy(x: bounds.width / 840, y: bounds.height / 250)
                    let field = Path(CGRect(x: 0, y: 0, width: 840, height: 250))
                    context.fill(field, with: .radialGradient(Gradient(colors: [Color(rgb: 0x16EEFA), .clear]),
                                                            center: CGPoint(x: 732, y: 0), startRadius: 0, endRadius: 332))
                    context.fill(field, with: .radialGradient(Gradient(colors: [Color(rgb: 0xBC62FF), .clear]),
                                                            center: CGPoint(x: 505, y: 291), startRadius: 0, endRadius: 255))
                    for index in 0..<38 {
                        let t = CGFloat(index) / 37
                        var arc = Path()
                        arc.move(to: CGPoint(x: 224, y: 233 + t * 114))
                        arc.addCurve(to: CGPoint(x: 866, y: -12 + t * 206),
                                     control1: CGPoint(x: 432, y: 242 - t * 352),
                                     control2: CGPoint(x: 673, y: 10 + t * 342))
                        context.stroke(arc, with: .linearGradient(Gradient(colors: [
                            .clear, .white.opacity(0.39 - t * 0.22), .cyan.opacity(0.65)
                        ]), startPoint: CGPoint(x: 300, y: 0), endPoint: CGPoint(x: 840, y: 0)), lineWidth: 0.8)
                    }
                }
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !motion || settled)) { tick in
                    let time = motion && !settled ? max(0, tick.date.timeIntervalSince(start)) : 0
                    MacArtwork(time: time, progress: progress)
                        .animation(motion ? .easeOut(duration: 0.32) : nil, value: progress)
                }
                .frame(width: 380 * scale, height: 250 * scale)
                .offset(x: size.width * 0.222)
                .task(id: motion ? replay : nil) { await animate() }
            }
            .scaleEffect(x: direction == .rightToLeft ? -1 : 1)
        }
        .environment(\.layoutDirection, .leftToRight)
        .onHover { inside in
            if inside && settled && motion && progress == nil { replay += 1 }
        }
        .accessibilityHidden(true)
    }

    private func animate() async {
        guard motion else { return }
        settled = false
        start = Date()
        guard progress == nil else { return }
        do { try await Task.sleep(nanoseconds: 4_000_000_000) }
        catch { return }
        settled = true
    }
}

private struct MacArtwork: View, Animatable {
    let time: Double
    var progress: Double?

    var animatableData: Double {
        get { progress ?? 1 }
        set { if progress != nil { progress = newValue } }
    }

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 380, y: size.height / 250)
            context.translateBy(x: 190, y: 0)
            drawEnclosure(in: &context)
            drawScreen(in: context)
            let pulse = sin(time * .pi)
            glint(in: &context, at: CGPoint(x: 105, y: 43), radius: 34 + 5 * pulse)
            glint(in: &context, at: CGPoint(x: 145, y: 68), radius: 12 - 3 * pulse)
            glint(in: &context, at: CGPoint(x: -139, y: 142), radius: 11 - 3 * pulse)
        }
    }

    private func drawEnclosure(in context: inout GraphicsContext) {
        var shadow = context
        shadow.translateBy(x: 0, y: 225)
        shadow.scaleBy(x: 1, y: 0.12)
        shadow.fill(Path(ellipseIn: CGRect(x: -112, y: -112, width: 224, height: 224)),
                    with: .radialGradient(Gradient(colors: [Color(rgb: 0x080840).opacity(0.92), .clear]),
                                          center: .zero, startRadius: 0, endRadius: 112))
        var stand = Path()
        stand.move(to: CGPoint(x: -26, y: 173))
        stand.addLine(to: CGPoint(x: 26, y: 173))
        stand.addCurve(to: CGPoint(x: 44, y: 222), control1: CGPoint(x: 26, y: 221), control2: CGPoint(x: 34, y: 219))
        stand.addLine(to: CGPoint(x: -44, y: 222))
        stand.addCurve(to: CGPoint(x: -26, y: 173), control1: CGPoint(x: -34, y: 219), control2: CGPoint(x: -26, y: 221))
        context.fill(stand, with: gradient([0x1B2652, 0x6482B9, 0xE9F9FF, 0x8995D6], from: (0, 184), to: (0, 222)))
        let foot = Path(roundedRect: CGRect(x: -45, y: 221, width: 90, height: 4), cornerRadius: 2)
        context.fill(foot, with: gradient([0x8D8CD3, 0xFFF9FF, 0xACD6FF], from: (-45, 0), to: (45, 0)))
        let metal = Path(roundedRect: CGRect(x: -127, y: 24, width: 254, height: 166), cornerRadius: 13)
        context.fill(metal.offsetBy(dx: 0, dy: 2), with: .color(Color(rgb: 0x5555AB)))
        context.fill(metal, with: gradient([0xA3A6FF, 0xFAFAFF, 0xA0BEFF, 0xDEFAFF], from: (-120, 25), to: (115, 200)))
        context.stroke(metal, with: .color(.white.opacity(0.8)), lineWidth: 1.4)
        let glass = Path(roundedRect: CGRect(x: -125, y: 26, width: 250, height: 145), cornerRadius: 11)
        context.fill(Path(CGRect(x: -125, y: 157, width: 250, height: 14)), with: .color(Color(rgb: 0x131429)))
        context.fill(glass, with: gradient([0x131429, 0x071125, 0x304979], from: (0, 148), to: (0, 22)))
        context.fill(Path(ellipseIn: CGRect(x: -2, y: 28, width: 4, height: 4)), with: .color(Color(rgb: 0x000B23)))
        context.fill(Path(ellipseIn: CGRect(x: -0.5, y: 29, width: 1.5, height: 1.5)), with: .color(.blue))
    }

    private func drawScreen(in source: GraphicsContext) {
        var context = source
        let screen = Path(roundedRect: CGRect(x: -118, y: 34, width: 236, height: 130), cornerRadius: 5)
        context.clip(to: screen)
        context.fill(screen, with: gradient([0x60FDFD, 0x00AEFF, 0x3035EB, 0x9617ED], from: (-93, 34), to: (102, 160)))
        let wave = 15 * sin(time * .pi / 2)
        func ribbon(_ start: CGFloat, _ first: CGPoint, _ second: CGPoint, _ end: CGFloat, _ colors: [UInt32]) {
            var path = Path()
            path.move(to: CGPoint(x: -135, y: start))
            path.addCurve(to: CGPoint(x: 135, y: end), control1: first, control2: second)
            path.addLine(to: CGPoint(x: 135, y: 200))
            path.addLine(to: CGPoint(x: -135, y: 200))
            path.closeSubpath()
            context.fill(path, with: gradient(colors, from: (-38, min(start, end)), to: (5, 177)))
            context.stroke(path, with: .color(.white.opacity(0.66)), lineWidth: 1)
        }
        ribbon(49, CGPoint(x: -60, y: 23 + wave), CGPoint(x: 6 + wave, y: 150), 17,
               [0xD6FFFF, 0x02E8F7, 0x1069EA, 0x171888])
        ribbon(156, CGPoint(x: -48 + wave, y: 156), CGPoint(x: 4, y: 29 + wave), 60,
               [0xB6F7FF, 0x7394FF, 0x663FF2, 0x1F1575])
        ribbon(172, CGPoint(x: -24, y: 158 + wave), CGPoint(x: 47 + wave, y: 13), 99,
               [0xDD99FF, 0x7B3FFF, 0x3D0CBB])
        ribbon(184, CGPoint(x: -5, y: 166), CGPoint(x: 42, y: 61 + wave), 109,
               [0x737AFF, 0x2937EE, 0x3E17A4])
        ribbon(209, CGPoint(x: 8 + wave, y: 175), CGPoint(x: 66, y: 87 + wave), 131,
               [0xB56FFB, 0x5930EB, 0x180C97])
        let fraction = progress ?? (0.5 - 0.5 * cos(min(time / 2.2, 1) * .pi))
        let x = -118 + fraction * 236
        if progress != nil {
            let dim = Path(CGRect(x: x, y: 34, width: 118 - x, height: 130))
            context.fill(dim, with: .color(Color(rgb: 0x10133F).opacity(0.53)))
            var grid = context
            grid.clip(to: dim)
            grid.fill(Self.dots, with: .color(.white.opacity(0.40)))
        }
        if fraction > 0 && fraction < 1 {
            context.fill(screen, with: .linearGradient(Gradient(colors: [.clear, .cyan.opacity(0.58), .clear]),
                                                      startPoint: CGPoint(x: x - 38, y: 0), endPoint: CGPoint(x: x + 38, y: 0)))
            context.fill(Path(CGRect(x: x - 1, y: 34, width: 2, height: 130)), with: .color(.white))
            for i in 0..<18 {
                let t = time * 0.85 + Double(i) * 0.618
                let phase = t - floor(t)
                let y = 99 + sin(Double(i) * 7.24) * 61
                let point = CGPoint(x: x - phase * 39, y: y - phase * 7)
                glint(in: &context, at: point, radius: (1 - phase) * (i.isMultiple(of: 4) ? 6 : 2))
            }
        }
    }

    private static let dots = Path { path in
        for column in 0..<30 {
            for row in 0..<16 {
                let x = CGFloat(column * 8 - 115)
                let y = CGFloat(row * 8 + 37)
                path.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
            }
        }
    }

    private func gradient(_ colors: [UInt32], from a: (CGFloat, CGFloat), to b: (CGFloat, CGFloat)) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors.map { Color(rgb: $0) }),
                        startPoint: CGPoint(x: a.0, y: a.1), endPoint: CGPoint(x: b.0, y: b.1))
    }

    private func glint(in context: inout GraphicsContext, at point: CGPoint, radius: CGFloat) {
        if radius > 7 {
            let glow = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            context.fill(glow, with: .radialGradient(Gradient(colors: [.white.opacity(0.85), .clear]),
                                                    center: point, startRadius: 0, endRadius: radius))
        }
        var star = Path()
        star.move(to: CGPoint(x: 0, y: -1))
        for (x, y): (CGFloat, CGFloat) in [(1, 0), (0, 1), (-1, 0), (0, -1)] {
            star.addQuadCurve(to: CGPoint(x: x, y: y), control: .zero)
        }
        let transform = CGAffineTransform(translationX: point.x, y: point.y).scaledBy(x: radius * 0.84, y: radius)
        context.fill(star.applying(transform), with: .color(.white))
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
            .foregroundStyle(Color(rgb: 0x142752))
            .background(LinearGradient(colors: [.white, Color(rgb: 0xD8F4FF)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.52)
            .scaleEffect(motion && configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.10 : (hovering ? 0.06 : 0))
            .animation(motion ? .easeOut(duration: 0.14) : nil, value: configuration.isPressed)
            .animation(motion ? .easeOut(duration: 0.16) : nil, value: hovering)
            .onHover { hovering = $0 && enabled }
    }
}
