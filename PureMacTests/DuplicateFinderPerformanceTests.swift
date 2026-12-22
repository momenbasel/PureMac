import AppKit
import SwiftUI
import XCTest
@testable import PureMac

/// Hosts the real results list and times what one click costs the main thread.
final class DuplicateFinderPerformanceTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        // Slow (about 40 s). Run with: TEST_RUNNER_PUREMAC_PERF=1 xcodebuild test ...
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PUREMAC_PERF"] == "1", "Set PUREMAC_PERF=1 to run timing tests")
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureMac-DuplicatePerf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    @MainActor func testClick500() async throws { try await measureClicks(groups: 500) }
    @MainActor func testClick2000() async throws { try await measureClicks(groups: 2_000) }
    @MainActor func testClick8000() async throws { try await measureClicks(groups: 8_000) }

    @MainActor func testTrash2000() async throws { try await measureTrash(groups: 2_000) }
    @MainActor func testTrash8000() async throws { try await measureTrash(groups: 8_000) }

    /// Times Move to Trash for every copy. The trash step itself is a no-op recorder.
    @MainActor
    private func measureTrash(groups: Int) async throws {
        try makeGroups(groups)
        let recorder = TrashRecorder()
        let model = DuplicateFinderViewModel(finder: DuplicateFinder(trashHandler: { recorder.record($0) }))
        model.startScan(folder)
        await model.scanTask?.value
        XCTAssertEqual(model.result?.groups.count, groups)
        model.selectAllCopies()
        let start = CFAbsoluteTimeGetCurrent()
        model.moveSelectedToTrash()
        await model.trashTask?.value
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertEqual(recorder.count, groups * 2)
        XCTAssertEqual(model.result?.groups.count, 0)
        print(String(format: "PERF trash groups=%d files=%d seconds=%.2f", groups, groups * 2, elapsed))
    }

    private func makeGroups(_ groups: Int) throws {
        for index in 0..<groups {
            let data = Data("payload-\(index)".utf8)
            for copy in 0..<3 {
                try data.write(to: folder.appendingPathComponent("f\(index)-\(copy).txt"))
            }
        }
    }

    @MainActor
    private func measureClicks(groups: Int) async throws {
        try makeGroups(groups)
        let model = DuplicateFinderViewModel()
        let scanTime = await time { model.startScan(self.folder); await model.scanTask?.value }
        let found = try XCTUnwrap(model.result?.groups)
        XCTAssertEqual(found.count, groups)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DuplicateFinderView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        let show = render(window) {}
        let selectOne = render(window) { model.toggleGroupSelection(found[0]) }
        let clearOne = render(window) { model.toggleGroupSelection(found[0]) }
        let expand = render(window) { model.expandedGroupIDs.insert(found[5].id) }
        let selectAll = render(window) { model.selectAllCopies() }
        let oneMore = render(window) { model.toggleGroupSelection(found[1]) }
        print(String(format: "PERF groups=%d scan=%.2f show=%.3f selectOne=%.3f clearOne=%.3f expand=%.3f selectAll=%.3f oneWithAllSelected=%.3f",
                     groups, scanTime, show, selectOne, clearOne, expand, selectAll, oneMore))
    }

    @MainActor
    private func render(_ window: NSWindow, _ change: () -> Void) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        change()
        // Wait until the main thread goes idle: five passes in a row under 5 ms.
        var idlePasses = 0
        var lastBusy = start
        while idlePasses < 5, CFAbsoluteTimeGetCurrent() - start < 60 {
            let passStart = CFAbsoluteTimeGetCurrent()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            let passEnd = CFAbsoluteTimeGetCurrent()
            if passEnd - passStart < 0.005 { idlePasses += 1 } else { idlePasses = 0; lastBusy = passEnd }
        }
        return lastBusy - start
    }

    private func time(_ work: () async -> Void) async -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        await work()
        return CFAbsoluteTimeGetCurrent() - start
    }
}

private final class TrashRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    var count: Int { lock.withLock { urls.count } }
    func record(_ url: URL) { lock.withLock { urls.append(url) } }
}
