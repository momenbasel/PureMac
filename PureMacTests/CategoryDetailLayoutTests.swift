import AppKit
import SwiftUI
import XCTest
@testable import PureMac

/// The Review removal bar sits at the bottom of every cleanup page. If a page
/// needs more height than the window has, SwiftUI pushes that bar out of view.
final class CategoryDetailLayoutTests: XCTestCase {
    /// MainWindow's minimum (960 × 640) less the sidebar and the toolbar.
    private static let smallestDetailSize = NSSize(width: 748, height: 588)

    @MainActor
    func testEveryCleanupPageFitsTheSmallestWindow() async throws {
        let categories = CleaningCategory.allCases.filter { $0 != .smartScan }
        for category in categories {
            let height = try await minimumHeight(of: category)
            XCTAssertLessThanOrEqual(
                height, Self.smallestDetailSize.height,
                "\(category.rawValue) needs \(height) pt, so its Review removal bar is hidden in a small window"
            )
        }
    }

    /// Hosts the page in a window too short for it and reads back how tall
    /// the page's minimum size forced the window to become. No forced layout
    /// pass: that pins the window at its first size and hides the growth.
    @MainActor
    private func minimumHeight(of category: CleaningCategory) async throws -> CGFloat {
        let state = AppState(performStartupTasks: false)
        let items = (0..<4).map { index in
            CleanableItem(name: "Item \(index)", path: "/tmp/puremac-layout-\(index)", size: 1_000_000,
                          category: category, isSelected: true, lastModified: Date())
        }
        state.categoryResults[category] = CategoryResult(category: category, items: items, totalSize: 4_000_000)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.smallestDetailSize.width, height: 200),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CategoryDetailView(category: category).environmentObject(state))
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(nanoseconds: 300_000_000)
        return window.contentLayoutRect.height
    }
}
