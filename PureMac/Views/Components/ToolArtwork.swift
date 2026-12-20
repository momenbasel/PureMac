import SwiftUI

extension Tint {
    static let iris = Color(red: 0.35, green: 0.28, blue: 0.84)
}

struct ToolArtwork: View {
    let section: AppSection
    var size: CGFloat = 48

    var body: some View {
        Image(systemName: section.tool.symbol)
            .font(.system(size: size * 0.60, weight: .regular))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

struct ToolShortcut: View {
    let section: AppSection
    let detail: LocalizedStringKey
    let open: (AppSection) -> Void
    @Environment(\.interfaceMotionEnabled) private var motion
    @State private var hovering = false

    var body: some View {
        Button {
            open(section)
        } label: {
            HStack(spacing: 12) {
                ToolArtwork(section: section, size: 36)
                    .foregroundStyle(Color.indigo)
                    .offset(y: hovering && motion ? -2 : 0)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: section.localizedToolName)
                        .font(.system(size: 14, weight: .medium))
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .background(Color.primary.opacity(hovering ? 0.07 : 0.032), in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(motion ? .easeOut(duration: 0.18) : nil, value: hovering)
        .accessibilityIdentifier("dashboard.open.\(section.tool.id)")
    }
}
