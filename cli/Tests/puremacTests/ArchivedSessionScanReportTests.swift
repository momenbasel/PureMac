import Foundation
import XCTest
@testable import ArchivedSessions

final class ArchivedSessionScanReportTests: XCTestCase {
    private var home: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("puremac-scan-report-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    func testAbsentStoresAreNotFailures() {
        let report = SessionCatalog.scanReport(SessionQuery(homeDirectory: home, now: now))
        XCTAssertTrue(report.groups.isEmpty)
        XCTAssertTrue(report.failures.isEmpty)
    }

    func testCorruptStoreIsReportedAlongsideReadableGroups() throws {
        let database = home.appendingPathComponent(".kimi-code/database/session-index-v5.sqlite")
        try write("not a SQLite database", to: database)
        let session = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/account/org/local_old.json")
        let data = try JSONSerialization.data(withJSONObject: [
            "sessionId": "local_old", "isArchived": true,
            "lastActivityAt": now.addingTimeInterval(-5 * 86_400).timeIntervalSince1970,
        ])
        try write(String(decoding: data, as: UTF8.self), to: session)
        let report = SessionCatalog.scanReport(SessionQuery(homeDirectory: home, now: now))
        XCTAssertEqual(report.groups.map(\.harness), [.claudeDesktop])
        XCTAssertEqual(report.failures.map(\.harness), [.kimi])
        XCTAssertFalse(try XCTUnwrap(report.failures.first).error.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.path))
    }

    func testDefaultScanExcludesProviderManagedCodex() throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        let report = SessionCatalog.scanReport(SessionQuery(homeDirectory: home, now: now))
        XCTAssertFalse(report.groups.contains { $0.harness == .codex })
        XCTAssertFalse(report.failures.contains { $0.harness == .codex })
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
}
