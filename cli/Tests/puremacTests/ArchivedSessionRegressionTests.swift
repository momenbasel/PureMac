import Foundation
import XCTest
@testable import ArchivedSessions

final class ArchivedSessionRegressionTests: XCTestCase {
    private var home: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let manager = FileManager.default

    override func setUpWithError() throws {
        home = manager.temporaryDirectory.appendingPathComponent("puremac-session-regression-\(UUID().uuidString)")
        try manager.createDirectory(at: home, withIntermediateDirectories: true)
        home = home.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        if let home { try manager.removeItem(at: home) }
    }

    func testCodexPruningFailsClosedBeforeScanningOrLaunchingTransport() throws {
        let record = SessionRecord(id: "reviewed", title: "Reviewed", modifiedAt: oldDate, sourcePath: home.path + "/.codex")
        let group = SessionGroup(harness: .codex, sourcePath: record.sourcePath, sessions: [record])
        var scans = 0

        XCTAssertThrowsError(try SessionCleaner.prune(group: group, query: query, trash: false, scan: { _, _ in
            scans += 1
            return group
        }))
        XCTAssertEqual(scans, 0)
    }

    func testAntigravityPruningFailsClosedBeforeScanningOrLaunchingCommand() throws {
        let record = SessionRecord(id: "reviewed", title: "Reviewed", modifiedAt: oldDate, sourcePath: home.path + "/.local/bin/agy")
        let group = SessionGroup(harness: .antigravity, sourcePath: record.sourcePath, sessions: [record])
        var scans = 0

        XCTAssertThrowsError(try SessionCleaner.prune(
            group: group, query: SessionQuery(homeDirectory: home, now: now, includeUnarchived: true),
            trash: false, scan: { _, _ in
                scans += 1
                return group
            }
        ))
        XCTAssertEqual(scans, 0)
    }

    func testChangedButStillOldRecordSurvivesReviewRevalidation() throws {
        let file = try desktop(id: "local_old", ageDays: 8)
        let group = try SessionCatalog.scan(.claudeDesktop, query: query)
        _ = try desktop(id: "local_old", ageDays: 5)

        let result = try SessionCleaner.prune(group: group, query: query, trash: false)

        XCTAssertEqual(result.deleted, 0)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertTrue(manager.fileExists(atPath: file.path))
    }

    func testEachSessionIsRevalidatedBeforeItsOwnRemoval() throws {
        _ = try desktop(id: "local_first", ageDays: 8)
        let second = try desktop(id: "local_second", ageDays: 5)
        let group = try SessionCatalog.scan(.claudeDesktop, query: query)
        var scans = 0

        let result = try SessionCleaner.prune(group: group, query: query, trash: false, scan: { _, _ in
            scans += 1
            let sessions = scans == 1 ? group.sessions : group.sessions.filter { $0.id != "local_second" }
            return SessionGroup(harness: group.harness, sourcePath: group.sourcePath, sessions: sessions)
        })

        XCTAssertEqual(result.deleted, 1)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertTrue(manager.fileExists(atPath: second.path))
    }

    func testGooseRechecksTimestampInsideTransaction() throws {
        let path = try gooseDatabase()
        let group = try SessionCatalog.scan(.goose, query: query)
        let database = try SQLiteStore(path: path.path, readOnly: false)
        try database.execute("UPDATE sessions SET updated_at = ? WHERE id = 'old'", bindings: [.integer(Int64(now.timeIntervalSince1970))])

        let result = try SessionCleaner.prune(group: group, query: query, trash: false, scan: { _, _ in group })

        XCTAssertEqual(result.deleted, 0)
        XCTAssertEqual(try database.query("SELECT * FROM sessions").count, 1)
        XCTAssertEqual(try database.query("SELECT * FROM messages").count, 1)
    }

    func testGooseCreatedDateFallbackAgreesWithCleanup() throws {
        let database = try createDatabase(".local/share/goose/sessions/sessions.db")
        try database.execute("CREATE TABLE sessions (id TEXT PRIMARY KEY, created_at INTEGER, archived_at INTEGER)")
        try database.execute("INSERT INTO sessions VALUES ('chat', ?, ?)", bindings: [
            .integer(Int64(now.timeIntervalSince1970 * 1_000)), .integer(oldMilliseconds),
        ])
        XCTAssertTrue(try SessionCatalog.scan(.goose, query: query).sessions.isEmpty)
        try database.execute("UPDATE sessions SET created_at = ?", bindings: [.integer(oldMilliseconds - 86_400_000)])
        let group = try SessionCatalog.scan(.goose, query: query)
        XCTAssertEqual(group.sessions.count, 1)
        let result = try SessionCleaner.prune(group: group, query: query, trash: false)
        XCTAssertEqual(result.deleted, 1)
        XCTAssertTrue(result.failed.isEmpty)
    }

    func testCursorActiveHeaderOverridesArchivedComposer() throws {
        let database = try cursorDatabase()
        try database.execute("INSERT INTO composerHeaders VALUES ('chat', ?, 0)", bindings: [.integer(oldMilliseconds)])
        try composer(database, id: "chat", date: oldMilliseconds)

        XCTAssertTrue(try SessionCatalog.scan(.cursor, query: query).sessions.isEmpty)
    }

    func testCursorRecentComposerOverridesArchivedHeader() throws {
        let database = try cursorDatabase()
        try database.execute("INSERT INTO composerHeaders VALUES ('chat', ?, 1)", bindings: [.integer(oldMilliseconds)])
        try composer(database, id: "chat", date: Int64(now.timeIntervalSince1970 * 1_000))

        XCTAssertTrue(try SessionCatalog.scan(.cursor, query: query).sessions.isEmpty)
    }

    func testCursorComposerOnlySchemaCanPruneExactRows() throws {
        let database = try cursorDatabase(withHeaders: false)
        try composer(database, id: "chat", date: oldMilliseconds)
        try database.execute("INSERT INTO cursorDiskKV VALUES ('bubbleId:chat:one', 'old')")
        try database.execute("INSERT INTO cursorDiskKV VALUES ('bubbleId:sibling:one', 'keep')")
        let group = try SessionCatalog.scan(.cursor, query: query)

        let result = try SessionCleaner.prune(group: group, query: query, trash: false)

        XCTAssertEqual(result.deleted, 1)
        XCTAssertTrue(result.failed.isEmpty)
        XCTAssertEqual(try database.query("SELECT key FROM cursorDiskKV").map { $0["key"]?.text }, ["bubbleId:sibling:one"])
    }

    func testOpenCodeActiveRepresentationExcludesSession() throws {
        let database = try openCodeDatabase()
        try database.execute("INSERT INTO session_v2 VALUES ('old', ?, NULL)", bindings: [.integer(oldMilliseconds)])

        XCTAssertTrue(try SessionCatalog.scan(.openCode, query: query).sessions.isEmpty)
    }

    func testOpenCodeRechecksEveryRepresentationBeforeRemovingChildren() throws {
        let database = try openCodeDatabase()
        let group = try SessionCatalog.scan(.openCode, query: query)
        try database.execute("INSERT INTO session_v2 VALUES ('old', ?, NULL)", bindings: [.integer(oldMilliseconds)])

        let result = try SessionCleaner.prune(group: group, query: query, trash: false, scan: { _, _ in group })

        XCTAssertEqual(result.deleted, 0)
        XCTAssertEqual(try database.query("SELECT * FROM session").count, 1)
        XCTAssertEqual(try database.query("SELECT * FROM message").count, 1)
    }

    func testSQLiteTextRoundTripPreservesAllBytes() throws {
        let database = try createDatabase("text.sqlite")
        try database.execute("CREATE TABLE text_values (value TEXT)")
        let text = "first\0last — café"
        try database.execute("INSERT INTO text_values VALUES (?)", bindings: [.text(text)])

        XCTAssertEqual(try database.query("SELECT value FROM text_values").first?["value"]?.text, text)
    }

    func testBooleanTimestampIsRejectedButNumericTimestampsRemainValid() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(#"{"flag":true,"number":1700000000}"#.utf8)) as? [String: Any])
        XCTAssertNil(sessionDate(object["flag"]))
        XCTAssertEqual(sessionDate(object["number"]), Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(sessionDate("1700000000"), Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testMalformedBooleanProviderTimestampIsNotEligible() throws {
        let file = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/account/org/local_bad.json")
        try write(#"{"sessionId":"local_bad","isArchived":true,"lastActivityAt":true}"#, to: file)
        XCTAssertTrue(try SessionCatalog.scan(.claudeDesktop, query: query).sessions.isEmpty)
        XCTAssertTrue(manager.fileExists(atPath: file.path))
    }

    func testWriteModeDoesNotRecreateMissingProviderDatabase() throws {
        let path = home.appendingPathComponent("missing.sqlite").path
        XCTAssertThrowsError(try SQLiteStore(path: path, readOnly: false))
        XCTAssertFalse(manager.fileExists(atPath: path))
    }

    func testKimiSQLFailurePreservesSessionFiles() throws {
        let database = try createDatabase(".kimi-code/database/session-index-v5.sqlite")
        try database.execute("CREATE TABLE session_summary (id TEXT PRIMARY KEY, updated_at INTEGER, archived INTEGER)")
        try database.execute("INSERT INTO session_summary VALUES ('old', ?, 1)", bindings: [.integer(oldMilliseconds)])
        try database.execute("CREATE TRIGGER refuse_delete BEFORE DELETE ON session_summary BEGIN SELECT RAISE(ABORT, 'fixture failure'); END")
        let session = home.appendingPathComponent(".kimi-code/sessions/work/old")
        let transcript = session.appendingPathComponent("transcript.json")
        try write("keep", to: transcript)
        let journalData = try JSONSerialization.data(withJSONObject: ["sessionId": "old", "sessionDir": session.path])
        try write(String(decoding: journalData, as: UTF8.self) + "\n", to: home.appendingPathComponent(".kimi-code/session_index.jsonl"))
        let group = try SessionCatalog.scan(.kimi, query: query)

        let result = try SessionCleaner.prune(group: group, query: query, trash: false)

        XCTAssertEqual(result.deleted, 0)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertEqual(try database.query("SELECT * FROM session_summary").count, 1)
        XCTAssertTrue(manager.fileExists(atPath: transcript.path))
    }

    func testKimiJournalFailureIsDetectedBeforeDeletingDatabaseRows() throws {
        let database = try createDatabase(".kimi-code/database/session-index-v5.sqlite")
        try database.execute("CREATE TABLE session_summary (id TEXT PRIMARY KEY, updated_at INTEGER, archived INTEGER)")
        try database.execute("INSERT INTO session_summary VALUES ('old', ?, 1)", bindings: [.integer(oldMilliseconds)])
        try manager.createDirectory(at: home.appendingPathComponent(".kimi-code/session_index.jsonl"), withIntermediateDirectories: true)
        let group = try SessionCatalog.scan(.kimi, query: query)

        let result = try SessionCleaner.prune(group: group, query: query, trash: false)

        XCTAssertEqual(result.deleted, 0)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertEqual(try database.query("SELECT * FROM session_summary").count, 1)
    }

    func testSQLBackupIsPrivate() throws {
        _ = try gooseDatabase()
        let group = try SessionCatalog.scan(.goose, query: query)
        let result = try SessionCleaner.prune(group: group, query: query, trash: false)
        XCTAssertEqual(result.deleted, 1)
        let root = home.appendingPathComponent(".local/share/puremac/session-backups")
        let enumerator = try XCTUnwrap(manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "json" }
        XCTAssertEqual(files.count, 1)
        let file = try XCTUnwrap(files.first)
        XCTAssertEqual((try manager.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((try manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let backup = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(backup["formatVersion"] as? Int, 1)
        XCTAssertEqual(backup["harness"] as? String, "goose")
        XCTAssertEqual(backup["sourcePath"] as? String, group.sessions.first?.sourcePath)
        XCTAssertEqual((backup["rows"] as? [[String: Any]])?.count, 2)
    }

    private var query: SessionQuery { SessionQuery(homeDirectory: home, now: now) }
    private var oldDate: Date { now.addingTimeInterval(-5 * 86_400) }
    private var oldMilliseconds: Int64 { Int64(oldDate.timeIntervalSince1970 * 1_000) }

    private func createDatabase(_ relativePath: String) throws -> SQLiteStore {
        let url = home.appendingPathComponent(relativePath)
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: url.path) {
            XCTAssertTrue(manager.createFile(atPath: url.path, contents: Data()))
        }
        return try SQLiteStore(path: url.path, readOnly: false)
    }

    private func gooseDatabase() throws -> URL {
        let database = try createDatabase(".local/share/goose/sessions/sessions.db")
        try database.execute("CREATE TABLE sessions (id TEXT PRIMARY KEY, updated_at INTEGER, archived_at INTEGER)")
        try database.execute("CREATE TABLE messages (session_id TEXT, content TEXT)")
        try database.execute("INSERT INTO sessions VALUES ('old', ?, 1)", bindings: [.integer(oldMilliseconds)])
        try database.execute("INSERT INTO messages VALUES ('old', 'keep')")
        return URL(fileURLWithPath: database.path)
    }

    private func cursorDatabase(withHeaders: Bool = true) throws -> SQLiteStore {
        let database = try createDatabase("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        if withHeaders {
            try database.execute("CREATE TABLE composerHeaders (composerId TEXT PRIMARY KEY, lastUpdatedAt INTEGER, isArchived INTEGER)")
        }
        try database.execute("CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value BLOB)")
        return database
    }

    private func composer(_ database: SQLiteStore, id: String, date: Int64) throws {
        let data = try JSONSerialization.data(withJSONObject: ["composerId": id, "isArchived": true, "lastUpdatedAt": date])
        try database.execute("INSERT INTO cursorDiskKV VALUES (?, ?)", bindings: [.text("composerData:" + id), .text(String(decoding: data, as: UTF8.self))])
    }

    private func openCodeDatabase() throws -> SQLiteStore {
        let database = try createDatabase(".local/share/opencode/opencode.db")
        for table in ["session", "session_v2"] {
            try database.execute("CREATE TABLE \(table) (id TEXT PRIMARY KEY, time_updated INTEGER, time_archived INTEGER)")
        }
        try database.execute("CREATE TABLE message (session_id TEXT, content TEXT)")
        try database.execute("INSERT INTO session VALUES ('old', ?, 1)", bindings: [.integer(oldMilliseconds)])
        try database.execute("INSERT INTO message VALUES ('old', 'keep')")
        return database
    }

    @discardableResult
    private func desktop(id: String, ageDays: Double) throws -> URL {
        let file = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/account/org/\(id).json")
        let data = try JSONSerialization.data(withJSONObject: [
            "sessionId": id, "isArchived": true,
            "lastActivityAt": Int64(now.addingTimeInterval(-ageDays * 86_400).timeIntervalSince1970 * 1_000),
        ])
        try write(String(decoding: data, as: UTF8.self), to: file)
        return file
    }

    private func write(_ text: String, to url: URL) throws {
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
}
