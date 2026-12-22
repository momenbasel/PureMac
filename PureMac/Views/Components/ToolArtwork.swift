import SwiftUI

struct ToolArtwork: View {
    let section: AppSection
    var size: CGFloat = 48
    @Environment(\.colorScheme) private var scheme

    private var shadow: Color? {
        switch section {
        case .spaceExplorer: return Color(rgb: 0x1968D7)
        case .duplicates: return Color(rgb: 0x5926BF)
        case .apps: return Color(rgb: 0xD54B16)
        case .performance: return Color(rgb: 0x008C80)
        default: return nil
        }
    }

    var body: some View {
        Group {
            if size >= 36, let shadow {
                Canvas { context, bounds in
                    context.scaleBy(x: bounds.width / 44, y: bounds.height / 44)
                    switch section {
                    case .spaceExplorer: folder(context)
                    case .duplicates: documents(context)
                    case .apps: packageBox(context)
                    case .performance: gauge(context)
                    default: break
                    }
                }
                .shadow(color: scheme == .dark ? .black.opacity(0.38) : shadow.opacity(0.26), radius: size * 0.06, y: size * 0.055)
            } else if size >= 36 {
                let color = section == .protection ? Color(rgb: scheme == .dark ? 0x66D9C1 : 0x007C70) : WorkspacePalette(scheme).blue
                Image(systemName: section.tool.symbol)
                    .font(.system(size: size * 0.50, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: size, height: size)
                    .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            } else {
                Image(systemName: section.tool.symbol)
                    .font(.system(size: size * 0.60, weight: .medium))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func paint(_ path: Path, in context: GraphicsContext, _ colors: UInt32...) {
        let rect = path.boundingRect
        let gradient = Gradient(colors: colors.map { Color(rgb: $0) })
        context.fill(path, with: .linearGradient(gradient, startPoint: rect.origin, endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
    }

    private func polygon(_ points: (CGFloat, CGFloat)...) -> Path {
        Path { path in
            path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
        }
    }

    private func folder(_ context: GraphicsContext) {
        let back = Path { path in
            path.move(to: CGPoint(x: 2, y: 33))
            path.addLine(to: CGPoint(x: 2, y: 10))
            path.addQuadCurve(to: CGPoint(x: 7, y: 5), control: CGPoint(x: 2, y: 5))
            path.addLine(to: CGPoint(x: 15, y: 5))
            path.addCurve(to: CGPoint(x: 23, y: 9), control1: CGPoint(x: 19, y: 5), control2: CGPoint(x: 19, y: 9))
            path.addLine(to: CGPoint(x: 37, y: 9))
            path.addQuadCurve(to: CGPoint(x: 42, y: 14), control: CGPoint(x: 42, y: 9))
            path.addLine(to: CGPoint(x: 42, y: 33))
            path.closeSubpath()
        }
        paint(back, in: context, 0x65CEFF, 0x1678EC, 0x1247BE)
        paint(Path(roundedRect: CGRect(x: 5, y: 12, width: 34, height: 22), cornerRadius: 3), in: context, 0xFFFFFF, 0xB6CEFF, 0x4374CD)
        let front = Path(roundedRect: CGRect(x: 1, y: 16, width: 42, height: 23), cornerRadius: 5)
        paint(front, in: context, 0xAEF1FF, 0x53BEFF, 0x308EFF, 0x126DEE)
        context.stroke(front, with: .linearGradient(Gradient(colors: [.white.opacity(0.9), .clear, .blue.opacity(0.6)]),
                                                   startPoint: CGPoint(x: 22, y: 16), endPoint: CGPoint(x: 22, y: 39)), lineWidth: 0.9)
    }

    private func documents(_ context: GraphicsContext) {
        var rear = context
        rear.translateBy(x: 7, y: 2)
        rear.rotate(by: .degrees(8))
        paint(Path(roundedRect: CGRect(x: 0, y: 0, width: 25, height: 32), cornerRadius: 4), in: rear, 0xE2C7FF, 0xAA80FF, 0x6532C3)
        var sheet = context
        sheet.translateBy(x: 14, y: 9)
        sheet.rotate(by: .degrees(-5))
        let page = Path { path in
            path.move(to: CGPoint(x: 4, y: 0))
            path.addLine(to: CGPoint(x: 17, y: 0))
            path.addLine(to: CGPoint(x: 26, y: 9))
            path.addLine(to: CGPoint(x: 26, y: 29))
            path.addQuadCurve(to: CGPoint(x: 22, y: 33), control: CGPoint(x: 26, y: 33))
            path.addLine(to: CGPoint(x: 4, y: 33))
            path.addQuadCurve(to: CGPoint(x: 0, y: 29), control: CGPoint(x: 0, y: 33))
            path.addLine(to: CGPoint(x: 0, y: 4))
            path.addQuadCurve(to: CGPoint(x: 4, y: 0), control: .zero)
        }
        paint(page, in: sheet, 0xBC9BFF, 0x9466FF, 0x6436D8)
        sheet.stroke(page, with: .color(.white.opacity(0.65)), lineWidth: 0.9)
        paint(polygon((17, 0), (26, 9), (17, 9)), in: sheet, 0xFFFFFF, 0xDCC2FF)
        for y in [14, 19, 24] {
            let line = CGRect(x: 5, y: y, width: y == 24 ? 10 : 16, height: 2)
            sheet.fill(Path(roundedRect: line, cornerRadius: 1), with: .color(.white.opacity(0.92)))
        }
    }

    private func packageBox(_ context: GraphicsContext) {
        paint(polygon((2, 11), (22, 2), (42, 11), (22, 21)), in: context, 0xFFE59B, 0xFFB343)
        paint(polygon((2, 11), (22, 20), (22, 42), (2, 32)), in: context, 0xFFB047, 0xFF7836, 0xF7553D)
        paint(polygon((22, 20), (42, 11), (42, 32), (22, 42)), in: context, 0xFF8031, 0xE3372C)
        paint(polygon((9, 8), (15, 5), (35, 14), (29, 17)), in: context, 0xFFFFFF, 0xFFE4AB)
        paint(polygon((29, 17), (35, 14), (35, 23), (32, 23), (29, 26)), in: context, 0xFFE7AF, 0xFFB482)
        paint(polygon((6, 24), (15, 28), (15, 33), (6, 29)), in: context, 0xFFF9E5, 0xFFD49F)
    }

    private func gauge(_ context: GraphicsContext) {
        paint(Path(ellipseIn: CGRect(x: 1, y: 1, width: 42, height: 42)), in: context, 0xACFFE7, 0x37E2C2, 0x008773)
        paint(Path(ellipseIn: CGRect(x: 4, y: 4, width: 36, height: 36)), in: context, 0x036669, 0x02AE9D, 0x45E1BA)
        var dial = context
        dial.translateBy(x: 22, y: 23)
        for index in 0...10 {
            var tick = dial
            tick.rotate(by: .degrees(Double(index - 5) * 24))
            let mark = CGRect(x: -1, y: -15, width: 2, height: index.isMultiple(of: 5) ? 5 : 3)
            tick.fill(Path(roundedRect: mark, cornerRadius: 1), with: .color(.white.opacity(0.94)))
        }
        paint(polygon((-2, -2), (10, -9), (2, 2), (-4, 4)), in: dial, 0xFFFFFF, 0xE7FFFB)
        dial.fill(Path(ellipseIn: CGRect(x: -3.4, y: -3.4, width: 6.8, height: 6.8)), with: .color(.white))
        dial.fill(Path(ellipseIn: CGRect(x: -1.5, y: -1.5, width: 3, height: 3)), with: .color(Color(rgb: 0x007D78)))
    }
}

struct ToolShortcut: View {
    let section: AppSection
    let detail: LocalizedStringKey
    let open: (AppSection) -> Void
    @Environment(\.interfaceMotionEnabled) private var motion
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button {
            open(section)
        } label: {
            HStack(spacing: 12) {
                ToolArtwork(section: section, size: 44)
                    .scaleEffect(hovering && motion ? 1.055 : 1)
                    .offset(y: hovering && motion ? -2 : 0)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: section.localizedToolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(WorkspacePalette(scheme).ink)
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(WorkspacePalette(scheme).secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
            .background(WorkspacePalette(scheme).blue.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 15))
            .workspacePanel()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(motion ? .easeOut(duration: 0.18) : nil, value: hovering)
        .accessibilityIdentifier("dashboard.open.\(section.tool.id)")
    }
}
