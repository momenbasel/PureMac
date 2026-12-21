import AppKit
import SwiftUI
import XCTest
@testable import PureMac

/// Times a duplicate scan over a mixed folder: many same-size files that
/// differ, a few large ones, real duplicates, and thousands of tiny files.
final class DuplicateScanPerformanceTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        // Slow. Run with: TEST_RUNNER_PUREMAC_PERF=1 xcodebuild test ...
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PUREMAC_PERF"] == "1", "Set PUREMAC_PERF=1 to run timing tests")
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureMac-ScanPerf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try makeMixedFolder()
    }

    override func tearDownWithError() throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// The finder alone, with progress updates ignored.
    func testScanFinderOnly() async throws {
        let start = CFAbsoluteTimeGetCurrent()
        let hashingStarted = PhaseClock()
        let result = try await DuplicateFinder().scan(folder: folder) { update in
            if update.phase == .hashing { hashingStarted.markOnce() }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertEqual(result.groups.count, Self.duplicatePairs)
        print(String(format: "PERF scan finderOnly seconds=%.2f discovery=%.2f inspected=%d",
                     elapsed, hashingStarted.time - start, result.filesInspected))
    }

    /// The whole path the app takes: view model plus the results view in a window.
    @MainActor
    func testScanThroughTheWindow() async throws {
        let model = DuplicateFinderViewModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DuplicateFinderView(model: model))
        window.orderBack(nil)
        defer { window.close() }
        let start = CFAbsoluteTimeGetCurrent()
        model.startScan(folder)
        await model.scanTask?.value
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertEqual(model.result?.groups.count, Self.duplicatePairs)
        print(String(format: "PERF scan window seconds=%.2f", elapsed))
    }

    private static let duplicatePairs = 300

    private func makeMixedFolder() throws {
        var noise = [UInt8](repeating: 0, count: 4 << 20)
        var generator = SystemRandomNumberGenerator()
        for index in noise.indices { noise[index] = UInt8.random(in: 0...255, using: &generator) }
        func write(_ name: String, size: Int, tag: Int) throws {
            var bytes = Array(noise[0..<size])
            withUnsafeBytes(of: tag) { tagBytes in
                for (offset, byte) in tagBytes.enumerated() where offset < size { bytes[offset] = byte }
            }
            try Data(bytes).write(to: folder.appendingPathComponent(name))
        }
        // Same size, different content from the first bytes on.
        for index in 0..<2_000 { try write("same-\(index).bin", size: 64 << 10, tag: index) }
        // Large files of one size, all different.
        for index in 0..<200 { try write("large-\(index).bin", size: 4 << 20, tag: 10_000 + index) }
        // Real duplicates.
        for index in 0..<Self.duplicatePairs {
            try write("dup-\(index)-a.bin", size: 256 << 10, tag: 20_000 + index)
            try write("dup-\(index)-b.bin", size: 256 << 10, tag: 20_000 + index)
        }
        // Thousands of tiny files whose sizes collide.
        let tiny = folder.appendingPathComponent("tiny", isDirectory: true)
        try FileManager.default.createDirectory(at: tiny, withIntermediateDirectories: true)
        for index in 0..<10_000 {
            var bytes = Array(noise[0..<(16 + index % 200)])
            withUnsafeBytes(of: 30_000 + index) { tagBytes in
                for (offset, byte) in tagBytes.enumerated() { bytes[offset] = byte }
            }
            try Data(bytes).write(to: tiny.appendingPathComponent("t-\(index).txt"))
        }
    }
}

private final class PhaseClock: @unchecked Sendable {
    private let lock = NSLock()
    private var marked: CFAbsoluteTime?
    var time: CFAbsoluteTime { lock.withLock { marked ?? 0 } }
    func markOnce() { lock.withLock { if marked == nil { marked = CFAbsoluteTimeGetCurrent() } } }
}
