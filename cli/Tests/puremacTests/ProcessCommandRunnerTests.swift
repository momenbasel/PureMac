import Foundation
import XCTest
@testable import ArchivedSessions

final class ProcessCommandRunnerTests: XCTestCase {
    func testCapturesOutputAndExitStatus() throws {
        let result = try ProcessCommandRunner(timeout: 5).run(
            executable: "/bin/sh",
            arguments: ["-c", "printf output; printf diagnostic >&2; exit 7"]
        )

        XCTAssertEqual(result.status, 7)
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "output")
        XCTAssertEqual(String(decoding: result.stderr, as: UTF8.self), "diagnostic")
    }

    func testTimeoutDoesNotWaitForInheritedOutputHandles() {
        let started = Date()
        XCTAssertThrowsError(try ProcessCommandRunner(timeout: 0.1).run(
            executable: "/bin/sh", arguments: ["-c", "sleep 4 & wait"]
        )) { error in
            guard case CommandRunnerError.timeout = error else {
                return XCTFail("Expected a timeout, got \(error)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
    }

    func testTimeoutIsBoundedWhenTerminationIsIgnored() {
        let started = Date()
        XCTAssertThrowsError(try ProcessCommandRunner(timeout: 0.1).run(
            executable: "/bin/sh", arguments: ["-c", "trap '' TERM; exec sleep 4"]
        )) { error in
            guard case CommandRunnerError.timeout = error else {
                return XCTFail("Expected a timeout, got \(error)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
    }
}
