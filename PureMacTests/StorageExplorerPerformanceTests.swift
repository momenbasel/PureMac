import XCTest
@testable import PureMac

/// Timing checks for the Space Explorer scan. They print their results and
/// run only when PUREMAC_PERF=1 (TEST_RUNNER_PUREMAC_PERF=1 for xcodebuild).
/// Set PUREMAC_SCAN_PATH to also time a scan of a real folder.
final class StorageExplorerPerformanceTests: XCTestCase {
    private static let folders = 40
    private static let subfolders = 10
    private static let filesPerSubfolder = 100

    private var root: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PUREMAC_PERF"] == "1", "Set PUREMAC_PERF=1 to run")
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureMacStorageExplorerPerf-\(UUID().uuidString)", isDirectory: true)
        try makeTree()
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
    }

    func testScanFreshTree() async throws {
        _ = try await StorageExplorer().scan(at: root)
        let start = CFAbsoluteTimeGetCurrent()
        let result = try await StorageExplorer().scan(at: root)
        let seconds = CFAbsoluteTimeGetCurrent() - start
        print(String(format: "PERF explorer scan seconds=%.3f items=%d", seconds, result.scannedItemCount))
        XCTAssertEqual(result.fileCount, Self.folders * Self.subfolders * Self.filesPerSubfolder)

        if let path = ProcessInfo.processInfo.environment["PUREMAC_SCAN_PATH"] {
            let realStart = CFAbsoluteTimeGetCurrent()
            let real = try await StorageExplorer().scan(at: URL(fileURLWithPath: path))
            print(String(format: "PERF explorer real seconds=%.3f items=%d skipped=%d",
                         CFAbsoluteTimeGetCurrent() - realStart, real.scannedItemCount, real.skippedCount))
        }
    }

    private func makeTree() throws {
        let manager = FileManager.default
        let data = Data("x".utf8)
        for folder in 0..<Self.folders {
            for subfolder in 0..<Self.subfolders {
                let directory = root.appendingPathComponent("folder-\(folder)/sub-\(subfolder)", isDirectory: true)
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                for file in 0..<Self.filesPerSubfolder {
                    try data.write(to: directory.appendingPathComponent("file-\(file).txt"))
                }
            }
        }
    }
}
