import XCTest
import SQLite3
import ArchivedSessions

final class ArchivedSessionCatalogTests: XCTestCase {
    private var home: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let fileManager = FileManager.default

    override func setUpWithError() throws {
        let temporary = fileManager.temporaryDirectory
            .appendingPathComponent("puremac-archived-sessions-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
        home = temporary.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        if let home { try? fileManager.removeItem(at: home) }
    }

    func testClaudeDesktopReturnsOnlyOldArchivedSessions() throws {
        let directory = home
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/account/org", isDirectory: true)
        try writeDesktopSession(
            at: directory, id: "local_old", title: "Old archived chat",
            archived: true, timestampMilliseconds: milliseconds(daysBeforeNow: 3)
        )
        try writeDesktopSession(
            at: directory, id: "local_recent", title: "Recent archived chat",
            archived: true, timestampMilliseconds: milliseconds(daysBeforeNow: 1)
        )
        try writeDesktopSession(
            at: directory, id: "local_active", title: "Active chat",
            archived: false, timestampMilliseconds: milliseconds(daysBeforeNow: 10)
        )
        try writeDesktopSession(
            at: directory, id: "local_running", title: "Running chat",
            archived: true, timestampMilliseconds: milliseconds(daysBeforeNow: 10), isRunning: true
        )

        let group = try SessionCatalog.scan(.claudeDesktop, query: query())

        XCTAssertEqual(group.sessions.map(\.id), ["local_old"])
        XCTAssertEqual(group.sessions.first?.title, "Old archived chat")
        XCTAssertEqual(group.sessions.first?.sourcePath, directory.appendingPathComponent("local_old.json").path)
    }

    func testClaudeCodeRequiresArchivedMarkerAndTranscript() throws {
        let projects = home.appendingPathComponent(".claude/projects/-work", isDirectory: true)
        try writeCLISession(project: projects, id: "11111111-1111-1111-1111-111111111111", archived: true, ageDays: 4)
        try writeCLISession(project: projects, id: "22222222-2222-2222-2222-222222222222", archived: false, ageDays: 4)
        try writeCLISession(project: projects, id: "33333333-3333-3333-3333-333333333333", archived: true, ageDays: 1)
        let orphan = "44444444-4444-4444-4444-444444444444"
        try write(
            #"{"archived":true}"#,
            to: projects.appendingPathComponent("\(orphan)/archived.json")
        )

        let group = try SessionCatalog.scan(.claudeCode, query: query())

        XCTAssertEqual(group.sessions.map(\.id), ["11111111-1111-1111-1111-111111111111"])
        XCTAssertEqual(
            Set(group.sessions.first?.filePaths ?? []),
            Set([
                projects.appendingPathComponent("11111111-1111-1111-1111-111111111111.jsonl").path,
                projects.appendingPathComponent("11111111-1111-1111-1111-111111111111").path,
            ])
        )
    }

    func testClaudeCodeSkipsLivePIDs() throws {
        let projects = home.appendingPathComponent(".claude/projects/-work", isDirectory: true)
        let live = "55555555-5555-5555-5555-555555555555"
        let stopped = "66666666-6666-6666-6666-666666666666"
        try writeCLISession(project: projects, id: live, archived: true, ageDays: 5)
        try writeCLISession(project: projects, id: stopped, archived: true, ageDays: 5)
        try write(
            #"{"sessionId":"\#(live)","pid":\#(getpid())}"#,
            to: home.appendingPathComponent(".claude/sessions/live.json")
        )

        let group = try SessionCatalog.scan(.claudeCode, query: query())

        XCTAssertEqual(group.sessions.map(\.id), [stopped])
    }

    func testMalformedAndSymlinkedClaudeRecordsFailClosed() throws {
        let desktop = home
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/account/org", isDirectory: true)
        try write("not json", to: desktop.appendingPathComponent("local_bad.json"))
        let project = home.appendingPathComponent(".claude/projects/-work", isDirectory: true)
        let linked = "77777777-7777-7777-7777-777777777777"
        try writeCLISession(project: project, id: linked, archived: true, ageDays: 5)
        let transcript = project.appendingPathComponent("\(linked).jsonl")
        let foreign = home.appendingPathComponent("foreign.jsonl")
        try fileManager.removeItem(at: transcript)
        try write("private", to: foreign)
        try fileManager.createSymbolicLink(at: transcript, withDestinationURL: foreign)

        let desktopGroup = try SessionCatalog.scan(.claudeDesktop, query: query())
        let cliGroup = try SessionCatalog.scan(.claudeCode, query: query())

        XCTAssertTrue(desktopGroup.sessions.isEmpty)
        XCTAssertTrue(cliGroup.sessions.isEmpty)
        XCTAssertEqual(try String(contentsOf: foreign, encoding: .utf8), "private")
    }

    func testKimiUsesArchivedDatabaseRowsAndJournalPaths() throws {
        let database = home.appendingPathComponent(".kimi-code/database/session-index-v5.sqlite")
        try fileManager.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try execute(
            """
            CREATE TABLE session_summary (id TEXT PRIMARY KEY, title TEXT, updated_at INTEGER, archived INTEGER);
            INSERT INTO session_summary VALUES ('kimi-old', 'Old Kimi', \(milliseconds(daysBeforeNow: 4)), 1);
            INSERT INTO session_summary VALUES ('kimi-recent', 'Recent Kimi', \(milliseconds(daysBeforeNow: 1)), 1);
            INSERT INTO session_summary VALUES ('kimi-active', 'Active Kimi', \(milliseconds(daysBeforeNow: 9)), 0);
            """,
            on: database
        )
        let sessionDirectory = home.appendingPathComponent(".kimi-code/sessions/work/old", isDirectory: true)
        try write("session", to: sessionDirectory.appendingPathComponent("data.json"))
        let journal = home.appendingPathComponent(".kimi-code/session_index.jsonl")
        try write(#"{"sessionId":"kimi-old","sessionDir":"\#(sessionDirectory.path)"}"# + "\n", to: journal)

        let group = try SessionCatalog.scan(.kimi, query: query())

        XCTAssertEqual(group.sessions.map(\.id), ["kimi-old"])
        XCTAssertEqual(group.sessions.first?.title, "Old Kimi")
        XCTAssertEqual(group.sessions.first?.filePaths, [sessionDirectory.path])
        XCTAssertEqual(group.sourcePath, database.path)
    }

    func testCursorReadsHeaderAndComposerDataArchives() throws {
        let database = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        try fileManager.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        let composerJSON = #"{"composerId":"cursor-json","title":"JSON archived","isArchived":true,"lastUpdatedAt":\#(milliseconds(daysBeforeNow: 5))}"#
        try execute(
            """
            CREATE TABLE composerHeaders (composerId TEXT PRIMARY KEY, lastUpdatedAt INTEGER, createdAt INTEGER, isArchived INTEGER);
            CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value BLOB);
            INSERT INTO composerHeaders VALUES ('cursor-header', \(milliseconds(daysBeforeNow: 4)), \(milliseconds(daysBeforeNow: 8)), 1);
            INSERT INTO composerHeaders VALUES ('cursor-active', \(milliseconds(daysBeforeNow: 8)), \(milliseconds(daysBeforeNow: 8)), 0);
            INSERT INTO cursorDiskKV VALUES ('composerData:cursor-json', \(quote(composerJSON)));
            """,
            on: database
        )

        let group = try SessionCatalog.scan(.cursor, query: query())

        XCTAssertEqual(Set(group.sessions.map(\.id)), ["cursor-header", "cursor-json"])
        XCTAssertEqual(group.sessions.first { $0.id == "cursor-json" }?.title, "JSON archived")
        XCTAssertTrue(group.sessions.allSatisfy { $0.sourcePath == database.path })
    }

    func testGooseAndOpenCodeRequireArchiveTimestamps() throws {
        let goose = home.appendingPathComponent(".local/share/goose/sessions/sessions.db")
        try fileManager.createDirectory(at: goose.deletingLastPathComponent(), withIntermediateDirectories: true)
        try execute(
            """
            CREATE TABLE sessions (id TEXT PRIMARY KEY, name TEXT, updated_at TEXT, created_at TEXT, archived_at TEXT);
            INSERT INTO sessions VALUES ('goose-old', 'Old Goose', '2026-12-20 00:00:00', '2026-12-19 00:00:00', '2026-12-20 00:00:00');
            INSERT INTO sessions VALUES ('goose-active', 'Active Goose', '2026-12-20 00:00:00', '2026-12-19 00:00:00', NULL);
            """,
            on: goose
        )
        let openCode = home.appendingPathComponent(".local/share/opencode/opencode.db")
        try fileManager.createDirectory(at: openCode.deletingLastPathComponent(), withIntermediateDirectories: true)
        try execute(
            """
            CREATE TABLE session (id TEXT PRIMARY KEY, title TEXT, time_updated INTEGER, time_archived INTEGER);
            CREATE TABLE session_v2 (id TEXT PRIMARY KEY, title TEXT, time_updated INTEGER, time_archived INTEGER);
            INSERT INTO session VALUES ('oc-old', 'Old OpenCode', \(milliseconds(daysBeforeNow: 4)), 1);
            INSERT INTO session_v2 VALUES ('oc-old', 'Old OpenCode', \(milliseconds(daysBeforeNow: 4)), 1);
            INSERT INTO session VALUES ('oc-active', 'Active OpenCode', \(milliseconds(daysBeforeNow: 8)), NULL);
            """,
            on: openCode
        )

        let gooseGroup = try SessionCatalog.scan(.goose, query: query(now: Date(timeIntervalSince1970: 1_800_000_000)))
        let openCodeGroup = try SessionCatalog.scan(.openCode, query: query())

        XCTAssertEqual(gooseGroup.sessions.map(\.id), ["goose-old"])
        XCTAssertEqual(openCodeGroup.sessions.map(\.id), ["oc-old"])
    }

    func testUnknownSQLiteSchemasFailClosed() throws {
        let kimi = home.appendingPathComponent(".kimi-code/database/session-index-v5.sqlite")
        try fileManager.createDirectory(at: kimi.deletingLastPathComponent(), withIntermediateDirectories: true)
        try execute("CREATE TABLE session_summary (id TEXT PRIMARY KEY, title TEXT);", on: kimi)
        let goose = home.appendingPathComponent(".local/share/goose/sessions/sessions.db")
        try fileManager.createDirectory(at: goose.deletingLastPathComponent(), withIntermediateDirectories: true)
        try execute("CREATE TABLE sessions (id TEXT PRIMARY KEY, name TEXT);", on: goose)

        XCTAssertTrue(try SessionCatalog.scan(.kimi, query: query()).sessions.isEmpty)
        XCTAssertTrue(try SessionCatalog.scan(.goose, query: query()).sessions.isEmpty)
    }

    private func query(now: Date? = nil) -> SessionQuery {
        SessionQuery(homeDirectory: home, now: now ?? self.now, olderThanDays: 2)
    }

    private func execute(_ sql: String, on database: URL) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var error: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &error)
        if status != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "unknown SQLite error"
            sqlite3_free(error)
            XCTFail(message)
        }
    }

    private func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private func milliseconds(daysBeforeNow days: Double) -> Int64 {
        Int64((now.timeIntervalSince1970 - days * 86_400) * 1_000)
    }

    private func writeDesktopSession(
        at directory: URL,
        id: String,
        title: String,
        archived: Bool,
        timestampMilliseconds: Int64,
        isRunning: Bool = false
    ) throws {
        let object: [String: Any] = [
            "sessionId": id,
            "title": title,
            "isArchived": archived,
            "lastActivityAt": timestampMilliseconds,
            "isRunning": isRunning,
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        try write(data, to: directory.appendingPathComponent("\(id).json"))
    }

    private func writeCLISession(project: URL, id: String, archived: Bool, ageDays: Double) throws {
        let transcript = project.appendingPathComponent("\(id).jsonl")
        try write("{}\n", to: transcript)
        let modified = now.addingTimeInterval(-ageDays * 86_400)
        try fileManager.setAttributes([.modificationDate: modified], ofItemAtPath: transcript.path)
        try write(
            #"{"archived":\#(archived),"at":"2026-12-20T00:00:00Z"}"#,
            to: project.appendingPathComponent("\(id)/archived.json")
        )
    }

    private func write(_ text: String, to url: URL) throws {
        try write(Data(text.utf8), to: url)
    }

    private func write(_ data: Data, to url: URL) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
}
