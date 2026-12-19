import SwiftUI
import AppKit

// PureMac uses system colors exclusively.
// The app respects the user's system appearance (light/dark/accent color).

extension View {
    func cardBackground() -> some View {
        self
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Identity hues for the menu-bar meters. One color means one thing:
/// - each hue below names exactly one metric and is used nowhere else;
/// - orange and red (`Tint.orange`, `Tint.red`) mean "elevated" and "critical"
///   and replace a meter's hue while it is in that state;
/// - green (`Tint.green`) means "healthy" (Mac Health status) and is never a meter hue.
///
/// Every hue is an adaptive system color, so light, dark and Increase Contrast
/// follow the system. Where a system hue falls under 3:1 against the popover
/// surface in one appearance, it is nudged toward black or white in that
/// appearance only (see `docs/menubar-design-review.md`).
enum MetricTint {
    static let cpu = Tint.blue
    static let temperature = adaptive(.systemIndigo, lightenInDark: 0.2)
    static let memory = Tint.purple
    static let disk = adaptive(.systemTeal, deepenInLight: 0.25)
    static let battery = adaptive(.systemBrown, deepenInLight: 0.12)

    // Text-weight variants of the signal colors. The fill colors above are
    // 1.9:1 against the light popover surface, far under the 4.5:1 text needs,
    // so numbers and status words use these deeper (light) / lighter (dark) forms.
    static let goodText = adaptive(.systemGreen, deepenInLight: 0.45, lightenInDark: 0.1)
    static let elevatedText = adaptive(.systemOrange, deepenInLight: 0.45, lightenInDark: 0.1)
    static let criticalText = adaptive(.systemRed, deepenInLight: 0.3, lightenInDark: 0.2)

    /// Wraps `base` in a dynamic color that is darkened by `deepenInLight` in
    /// light appearances and lightened by `lightenInDark` in dark ones.
    private static func adaptive(_ base: NSColor, deepenInLight: CGFloat = 0,
                                 lightenInDark: CGFloat = 0) -> Color {
        let dynamic = NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            var result = base
            appearance.performAsCurrentDrawingAppearance {
                if isDark, lightenInDark > 0 {
                    result = base.blended(withFraction: lightenInDark, of: .white) ?? base
                } else if !isDark, deepenInLight > 0 {
                    result = base.blended(withFraction: deepenInLight, of: .black) ?? base
                }
            }
            return result
        }
        return Color(nsColor: dynamic)
    }
}
