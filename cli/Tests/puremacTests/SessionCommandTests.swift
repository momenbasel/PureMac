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
}
