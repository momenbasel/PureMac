import XCTest
import SQLite3
@testable import ArchivedSessions

final class ArchivedSessionCleanerTests: XCTestCase {
    private var home: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let manager = FileManager.default

    override func setUpWithError() throws {
        let temporary = manager.temporaryDirectory
            .appendingPathComponent("puremac-session-cleaner-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: temporary, withIntermediateDirectories: true)
        home = temporary.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        if let home { try? manager.removeItem(at: home) }
    }

    func testPruneRejectsRecordChangedAfterReview() throws {
        let directory = home.appendingPathComponent(
            "Library/Application Support/Claude/claude-code-sessions/account/org", isDirectory: true
        )
        let file = directory.appendingPathComponent("local_old.json")
        try write(#"{"sessionId":"local_old","title":"Old","isArchived":true,"lastActivityAt":\#(oldMilliseconds)}"#, to: file)
        let group = try SessionCatalog.scan(.claudeDesktop, query: query)
        try write(#"{"sessionId":"local_old","title":"Old","isArchived":false,"lastActivityAt":\#(oldMilliseconds)}"#, to: file)

        let result = try SessionCleaner.prune(group: group, query: query, trash: false)

        XCTAssertEqual(result.attempted, 1)
        XCTAssertEqual(result.deleted, 0)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertTrue(manager.fileExists(atPath: file.path))
    }

    func testClaudeCodePruneWritesTombstoneAndPreservesSibling() throws {
        let project = home.appendingPathComponent(".claude/projects/-work", isDirectory: true)
        let id = "11111111-1111-1111-1111-111111111111"
        let sibling = "22222222-2222-2222-2222-222222222222"
        try writeCLISession(project: project, id: id, archived: true)
        try writeCLISession(project: project, id: sibling, archived: false)
        let group = try SessionCatalog.scan(.claudeCode, query: query)

        let result = try SessionCleaner.prune(group: group, query: query, trash: false)

        XCTAssertEqual(result.deleted, 1)
        XCTAssertEqual(result.remaining, 0)
        XCTAssertFalse(manager.fileExists(atPath: project.appendingPathComponent("\(id).jsonl").path))
        XCTAssertFalse(manager.fileExists(atPath: project.appendingPathComponent(id).path))
        XCTAssertTrue(manager.fileExists(atPath: project.appendingPathComponent("\(sibling).jsonl").path))
        let tombstones = home.appendingPathComponent(".claude/state/deleted-transcripts")
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: tombstones.path).count, 1)
    }

    func testKimiPruneUpdatesDatabaseAndDeletionJournal() throws {
        let database = home.appendingPathComponent(".kimi-code/database/session-index-v5.sqlite")
        try execute(
            """
            CREATE TABLE session_summary (id TEXT PRIMARY KEY, title TEXT, updated_at INTEGER, archived INTEGER);
            INSERT INTO session_summary VALUES ('kimi-old', 'Old', \(oldMilliseconds), 1);
            INSERT INTO session_summary VALUES ('kimi-active', 'Active', \(oldMilliseconds), 0);
            """,
            on: database
        )
        let session = home.appendingPathComponent(".kimi-code/sessions/work/old", isDirectory: true)
        try write("data", to: session.appendingPathComponent("session.json"))
        let journal = home.appendingPathComponent(".kimi-code/session_index.jsonl")
        try write(#"{"sessionId":"kimi-old","sessionDir":"\#(session.path)"}"# + "\n", to: journal)
        let group = try SessionCatalog.scan(.kimi, query: query)

        let result = try SessionCleaner.prune(group: group, query: query, trash: false)

        XCTAssertEqual(result.deleted, 1)
        XCTAssertFalse(manager.fileExists(atPath: session.path))
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM session_summary WHERE id = 'kimi-old'", on: database), 0)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM session_summary WHERE id = 'kimi-active'", on: database), 1)
        let journalText = try String(contentsOf: journal, encoding: .utf8)
        XCTAssertTrue(journalText.contains(#"{"sessionId":"kimi-old","deleted":true}"#))
    }

    func testKimiBackupFailureLeavesSessionAndDatabaseUntouched() throws {
        let database = home.appendingPathComponent(".kimi-code/database/session-index-v5.sqlite")
        try execute(
            """
            CREATE TABLE session_summary (id TEXT PRIMARY KEY, title TEXT, updated_at INTEGER, archived INTEGER);
            INSERT INTO session_summary VALUES ('kimi-old', 'Old', \(oldMilliseconds), 1);
            """,
            on: database
        )
        let session = home.appendingPathComponent(".kimi-code/sessions/work/old", isDirectory: true)
        let transcript = session.appendingPathComponent("session.json")
        try write("data", to: transcript)
        try write(
            #"{"sessionId":"kimi-old","sessionDir":"\#(session.path)"}"# + "\n",
            to: home.appendingPathComponent(".kimi-code/session_index.jsonl")
        )
        let blockedBackupRoot = home.appendingPathComponent(".local/share/puremac/session-backups")
        try write("not a directory", to: blockedBackupRoot)
        let group = try SessionCatalog.scan(.kimi, query: query)

        let result = try SessionCleaner.prune(group: group, query: query, trash: false)

        XCTAssertEqual(result.deleted, 0)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertTrue(manager.fileExists(atPath: transcript.path))
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM session_summary WHERE id = 'kimi-old'", on: database), 1)
    }

    func testGooseArchivedPredicateRollsBackWhenRowBecameActive() throws {
        let database = home.appendingPathComponent(".local/share/goose/sessions/sessions.db")
        try execute(
            """
            CREATE TABLE sessions (id TEXT PRIMARY KEY, name TEXT, updated_at TEXT, created_at TEXT, archived_at TEXT);
            CREATE TABLE messages (session_id TEXT, content TEXT);
            INSERT INTO sessions VALUES ('goose-old', 'Old', '2026-12-20 00:00:00', '2026-12-19 00:00:00', '2026-12-20 00:00:00');
            INSERT INTO messages VALUES ('goose-old', 'keep');
            """,
            on: database
        )
        let group = try SessionCatalog.scan(.goose, query: query)
        try execute("UPDATE sessions SET archived_at = NULL WHERE id = 'goose-old';", on: database)

        let result = try SessionCleaner.prune(
            group: group, query: query, trash: false,
            scan: { _, _ in group }
        )

        XCTAssertEqual(result.deleted, 0)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM sessions WHERE id = 'goose-old'", on: database), 1)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM messages WHERE session_id = 'goose-old'", on: database), 1)
    }

    func testCursorPrunePreservesUnarchivedRows() throws {
        let database = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        let archivedJSON = #"{"composerId":"cursor-old","isArchived":true,"lastUpdatedAt":\#(oldMilliseconds)}"#
        let activeJSON = #"{"composerId":"cursor-active","isArchived":false,"lastUpdatedAt":\#(oldMilliseconds)}"#
        try execute(
            """
            CREATE TABLE composerHeaders (composerId TEXT PRIMARY KEY, lastUpdatedAt INTEGER, createdAt INTEGER, isArchived INTEGER);
            CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value BLOB);
            INSERT INTO composerHeaders VALUES ('cursor-old', \(oldMilliseconds), \(oldMilliseconds), 1);
            INSERT INTO composerHeaders VALUES ('cursor-active', \(oldMilliseconds), \(oldMilliseconds), 0);
            INSERT INTO cursorDiskKV VALUES ('composerData:cursor-old', \(quote(archivedJSON)));
            INSERT INTO cursorDiskKV VALUES ('composerData:cursor-active', \(quote(activeJSON)));
            INSERT INTO cursorDiskKV VALUES ('bubbleId:cursor-old:one', 'old');
            INSERT INTO cursorDiskKV VALUES ('bubbleId:cursor-active:one', 'active');
            """,
            on: database
        )
        let group = try SessionCatalog.scan(.cursor, query: query)

        let result = try SessionCleaner.prune(group: group, query: query, trash: false)

        XCTAssertEqual(result.deleted, 1)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM composerHeaders WHERE composerId = 'cursor-old'", on: database), 0)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM composerHeaders WHERE composerId = 'cursor-active'", on: database), 1)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM cursorDiskKV WHERE key = 'composerData:cursor-old'", on: database), 0)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM cursorDiskKV WHERE key = 'bubbleId:cursor-old:one'", on: database), 0)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM cursorDiskKV WHERE key = 'composerData:cursor-active'", on: database), 1)
        XCTAssertEqual(try scalar("SELECT COUNT(*) FROM cursorDiskKV WHERE key = 'bubbleId:cursor-active:one'", on: database), 1)
    }

    func testQwenLivePIDAfterReviewSurvives() throws {
        let chats = home.appendingPathComponent(".qwen/projects/work/chats", isDirectory: true)
        let id = "33333333-3333-3333-3333-333333333333"
        let transcript = chats.appendingPathComponent("\(id).jsonl")
        try write("chat", to: transcript)
        try manager.setAttributes([.modificationDate: now.addingTimeInterval(-5 * 86_400)], ofItemAtPath: transcript.path)
        try write(#"{"pid":\#(Int32.max)}"#, to: chats.appendingPathComponent("\(id).runtime.json"))
        let group = try SessionCatalog.scan(.qwen, query: query(includeUnarchived: true))
        try write(#"{"pid":\#(getpid())}"#, to: chats.appendingPathComponent("\(id).runtime.json"))

        let result = try SessionCleaner.prune(group: group, query: query(includeUnarchived: true), trash: false)

        XCTAssertEqual(result.deleted, 0)
        XCTAssertTrue(manager.fileExists(atPath: transcript.path))
    }

    func testCodexDeleteUsesReviewedThreadID() throws {
        let record = SessionRecord(
            id: "codex-reviewed", title: "Reviewed", modifiedAt: now.addingTimeInterval(-5 * 86_400),
            sourcePath: home.appendingPathComponent(".codex").path
        )
        let group = SessionGroup(harness: .codex, sourcePath: record.sourcePath, sessions: [record])
        let transport = DeleteCodexTransport()
        var scans = 0

        let result = try SessionCleaner.prune(
            group: group, query: query, trash: false,
            scan: { _, _ in
                scans += 1
                return SessionGroup(
                    harness: .codex, sourcePath: group.sourcePath,
                    sessions: scans == 1 ? [record] : []
                )
            },
            codexTransport: transport
        )

        XCTAssertEqual(transport.deletedIDs, ["codex-reviewed"])
        XCTAssertEqual(result.deleted, 1)
    }

    private var query: SessionQuery {
        query(includeUnarchived: false)
    }

    private func query(includeUnarchived: Bool) -> SessionQuery {
        SessionQuery(homeDirectory: home, now: now, olderThanDays: 2, includeUnarchived: includeUnarchived)
    }

    private var oldMilliseconds: Int64 {
        Int64((now.timeIntervalSince1970 - 5 * 86_400) * 1_000)
    }

    private func writeCLISession(project: URL, id: String, archived: Bool) throws {
        let transcript = project.appendingPathComponent("\(id).jsonl")
        try write("chat", to: transcript)
        try manager.setAttributes([.modificationDate: now.addingTimeInterval(-5 * 86_400)], ofItemAtPath: transcript.path)
        try write(#"{"archived":\#(archived)}"#, to: project.appendingPathComponent("\(id)/archived.json"))
    }

    private func write(_ text: String, to url: URL) throws {
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func execute(_ sql: String, on database: URL) throws {
        try manager.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &error) != SQLITE_OK {
            XCTFail(error.map { String(cString: $0) } ?? "SQLite error")
            sqlite3_free(error)
        }
    }

    private func scalar(_ sql: String, on database: URL) throws -> Int {
        var handle: OpaquePointer?
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        return Int(sqlite3_column_int(statement, 0))
    }

    private func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }
}

private final class DeleteCodexTransport: CodexTransporting {
    private(set) var deletedIDs: [String] = []

    func request(method: String, parameters: [String: Any]) throws -> [String: Any] {
        if method == "thread/delete", let id = parameters["threadId"] as? String {
            deletedIDs.append(id)
            return [:]
        }
        return ["result": [:]]
    }

    func notify(method: String, parameters: [String: Any]) throws {}
    func close() {}
}
