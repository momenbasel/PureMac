import XCTest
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

    private func query() -> SessionQuery {
        SessionQuery(homeDirectory: home, now: now, olderThanDays: 2)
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
