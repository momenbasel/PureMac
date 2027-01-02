import ArgumentParser
import XCTest
import ArchivedSessions
@testable import puremac

final class SessionCommandTests: XCTestCase {
    func testDefaultsUseTwoDaysAndArchivedOnly() throws {
        let command = try Sessions.parse([])
        let query = SessionCommandPolicy.query(
            homeDirectory: URL(fileURLWithPath: "/tmp/session-policy"),
            now: Date(timeIntervalSince1970: 1_800_000_000),
            olderThan: command.olderThan,
            includeUnarchived: command.includeUnarchived
        )

        XCTAssertEqual(command.olderThan, 2)
        XCTAssertEqual(query.olderThanDays, 2)
        XCTAssertFalse(query.includeUnarchived)
    }

    func testOptInAndAgeFlagsReachTheQuery() throws {
        let command = try Sessions.parse(["--older-than", "30", "--include-unarchived"])
        let query = SessionCommandPolicy.query(
            homeDirectory: URL(fileURLWithPath: "/tmp/session-policy"),
            olderThan: command.olderThan,
            includeUnarchived: command.includeUnarchived
        )

        XCTAssertEqual(query.olderThanDays, 30)
        XCTAssertTrue(query.includeUnarchived)
        XCTAssertThrowsError(try Sessions.parse(["--older-than", "-1"]).validate())
        XCTAssertThrowsError(try Sessions.parse(["--older-than", "3651"]).validate())
    }

    func testJSONAndDryRunWinOverForce() {
        XCTAssertEqual(
            SessionCommandPolicy.mode(force: true, dryRun: false, json: true, plain: false, inputIsTTY: false),
            .reportOnly
        )
        XCTAssertEqual(
            SessionCommandPolicy.mode(force: true, dryRun: true, json: false, plain: false, inputIsTTY: false),
            .reportOnly
        )
    }

    func testNoninteractiveDeletionRequiresForce() {
        XCTAssertEqual(
            SessionCommandPolicy.mode(force: false, dryRun: false, json: false, plain: false, inputIsTTY: false),
            .unavailable
        )
        XCTAssertEqual(
            SessionCommandPolicy.mode(force: true, dryRun: false, json: false, plain: false, inputIsTTY: false),
            .forced
        )
    }

    func testEmptyGroupsDoNotOpenReview() {
        let empty = SessionGroup(harness: .kimi, sourcePath: "/tmp/kimi.sqlite", sessions: [])
        let record = SessionRecord(id: "old", title: "Old", modifiedAt: nil, sourcePath: "/tmp/kimi.sqlite")
        let nonempty = SessionGroup(harness: .kimi, sourcePath: "/tmp/kimi.sqlite", sessions: [record])

        XCTAssertFalse(SessionCommandPolicy.hasCandidates([]))
        XCTAssertFalse(SessionCommandPolicy.hasCandidates([empty]))
        XCTAssertTrue(SessionCommandPolicy.hasCandidates([nonempty]))
    }

    func testAnyFailedSessionProducesFailureExit() {
        let success = SessionPruneResult(attempted: 1, deleted: 1, failed: [], remaining: 0)
        let failure = SessionPruneResult(
            attempted: 1, deleted: 0,
            failed: [SessionPruneFailure(sessionID: "old", error: "changed")], remaining: 1
        )

        XCTAssertEqual(SessionCommandPolicy.exitCode(for: [success]), .success)
        XCTAssertEqual(SessionCommandPolicy.exitCode(for: [success, failure]), .failure)
    }

    func testJSONWithForceUsesRealReadOnlyCommandPath() throws {
        try withSessionFixture { home, file, now in
            let command = try Sessions.parse(["--json", "--force"])
            try command.run(homeDirectory: home, now: now)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testDryRunWithForceUsesRealReadOnlyCommandPath() throws {
        try withSessionFixture { home, file, now in
            let command = try Sessions.parse(["--dry-run", "--force"])
            try command.run(homeDirectory: home, now: now)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testFailedScanAbortsForcedCleanupBeforeRemovingReadableSessions() throws {
        try withSessionFixture { home, file, now in
            try addCorruptStore(home: home)
            let command = try Sessions.parse(["--force"])
            XCTAssertThrowsError(try command.run(homeDirectory: home, now: now))
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testIncompleteJSONReportReturnsFailureWithoutDeleting() throws {
        try withSessionFixture { home, file, now in
            try addCorruptStore(home: home)
            let command = try Sessions.parse(["--json", "--force"])
            XCTAssertThrowsError(try command.run(homeDirectory: home, now: now))
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
    }

    private func withSessionFixture(_ body: (URL, URL, Date) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("puremac-cli-session-\(UUID().uuidString)")
        let file = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/account/org/local_old.json")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let data = try JSONSerialization.data(withJSONObject: [
            "sessionId": "local_old", "isArchived": true,
            "lastActivityAt": now.addingTimeInterval(-5 * 86_400).timeIntervalSince1970,
        ])
        try data.write(to: file)
        try body(home, file, now)
    }

    private func addCorruptStore(home: URL) throws {
        let file = home.appendingPathComponent(".kimi-code/database/session-index-v5.sqlite")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a SQLite database".utf8).write(to: file)
    }
}
