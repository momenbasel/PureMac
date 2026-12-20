import XCTest
@testable import PureMac

final class MenuBarTests: XCTestCase {
    func testAlertsRequireSustainedUsageAndRecoverIndependently() {
        var tracker = UsageAlertTracker()
        let start = Date()
        for second in stride(from: 0, through: 70, by: 2) {
            var labels = Set<String>()
            if second < 34 || second >= 38 { labels.insert("CPU") }
            if second >= 10 { labels.insert("Memory") }
            XCTAssertEqual(tracker.update(labels, now: start.addingTimeInterval(Double(second))),
                           second == 30 || second == 40)
            XCTAssertEqual(tracker.active.contains("CPU"), (30...32).contains(second) || second >= 68)
            XCTAssertEqual(tracker.active.contains("Memory"), second >= 40)
        }
        XCTAssertFalse(tracker.update(["CPU"], now: start.addingTimeInterval(750)))
        XCTAssertTrue(tracker.active.isEmpty)
        for second in stride(from: 752, through: 780, by: 2) {
            XCTAssertEqual(tracker.update(["CPU"], now: start.addingTimeInterval(Double(second))), second == 780)
        }
    }

    func testLimitsIgnoreUnknownMeasurementsAndReflectPressure() {
        var sample = MenuBarSample(values: [.cpu: 78, .memory: 51, .disk: 95], limits: [.cpu: 75])
        XCTAssertEqual(sample.inRangeCount, 1)
        XCTAssertEqual(sample.exceeded, [MenuMetric.cpu.name, MenuMetric.disk.name])
        XCTAssertFalse(sample.aboveLimit(.temperature))
        XCTAssertEqual(MenuDisplay.combined.text(for: sample), "78% · 51%")
        XCTAssertEqual(MenuDisplay.temperature.text(for: sample), "–")
        sample.memoryPressure = true
        XCTAssertEqual(sample.inRangeCount, 0)
        XCTAssertTrue(sample.exceeded.contains(String(localized: "Memory pressure")))
        sample.values[.temperature] = 92
        XCTAssertEqual(MenuDisplay.cpuTemperature.text(for: sample), "78% · 92°C")
        XCTAssertTrue(sample.aboveLimit(.temperature))
    }

    @MainActor
    func testAppAlertLimitSkipsNonAppsAndDisabledAlerts() {
        let app = ProcessResourceConsumer(id: "app", name: "Example", applicationPath: "/Fixture.app",
                                          residentBytes: 2 << 30, processCount: 2)
        let other = ProcessResourceConsumer(id: "exe", name: "Other", applicationPath: nil,
                                            residentBytes: 5 << 30, processCount: 1)
        XCTAssertTrue(UsageAlerts.highMemoryApps([app, other], limit: 0).isEmpty)
        XCTAssertTrue(UsageAlerts.highMemoryApps([app, other], limit: 2).isEmpty)
        XCTAssertEqual(Array(UsageAlerts.highMemoryApps([app, other], limit: 1).keys), ["app"])
    }

    @MainActor
    func testMenuScanNeverReplacesReviewOrReceiptAndBindingsAreIdempotent() {
        let state = AppState(performStartupTasks: false)
        let item = CleanableItem(name: "Cache", path: "/fixture", size: 1024, category: .userCache, isSelected: true, lastModified: nil)
        state.categoryResults[.userCache] = CategoryResult(category: .userCache, items: [item], totalSize: item.size)
        let binding = state.itemBinding(for: item)
        binding.wrappedValue = false
        binding.wrappedValue = false
        XCTAssertFalse(binding.wrappedValue)
        state.performMenuScanAction()
        XCTAssertEqual(state.scanState, .completed)
        state.performMenuScanAction()
        XCTAssertEqual(state.totalItemCount, 1)
        XCTAssertFalse(binding.wrappedValue)
        state.scanState = .cleaned
        state.performMenuScanAction()
        XCTAssertEqual(state.scanState, .cleaned)
        state.scanState = .idle
        state.deviceBackupRemovalInProgress = true
        XCTAssertFalse(state.menuScanAvailable)
        state.performMenuScanAction()
        XCTAssertEqual(state.scanState, .idle)
    }

    @MainActor
    func testMonitorHistoryIsBoundedAndDropsMissingValues() {
        let metrics = MenuBarMetrics()
        defer { metrics.stop() }
        for index in 0...45 {
            metrics.record(.init(date: Date(), cpu: Double(index) / 100, usedMemory: 1, totalMemory: 2), diskUsed: 2, diskTotal: 4)
        }
        XCTAssertEqual(metrics.history[.cpu]?.count, 30)
        XCTAssertEqual(metrics.history[.cpu]?.last, 45)
        metrics.record(.init(date: Date(), cpu: nil, usedMemory: nil, totalMemory: 2), diskUsed: 0, diskTotal: 0)
        XCTAssertNil(metrics.history[.cpu])
        XCTAssertNil(metrics.sample.values[.memory])
        XCTAssertNil(metrics.sample.diskDetail)
    }
}
