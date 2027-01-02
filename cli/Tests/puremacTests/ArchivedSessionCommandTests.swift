import XCTest
@testable import ArchivedSessions

final class ArchivedSessionCommandTests: XCTestCase {
    private var home: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("puremac-session-commands-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        home = temporary.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    func testCodexInitializesAndFollowsArchivedPages() throws {
        let old = now.addingTimeInterval(-4 * 86_400).timeIntervalSince1970
        let recent = now.addingTimeInterval(-86_400).timeIntervalSince1970
        let transport = FakeCodexTransport(pages: [
            [
                "result": [
                    "data": [["id": "codex-old", "name": "Old Codex", "updatedAt": old]],
                    "nextCursor": "second",
                ],
            ],
            [
                "result": [
                    "data": [["id": "codex-recent", "name": "Recent Codex", "updatedAt": recent]],
                    "nextCursor": NSNull(),
                ],
            ],
        ])

        let records = try CodexAppServer.listArchived(transport: transport, query: query())

        XCTAssertEqual(records.map(\.id), ["codex-old"])
        XCTAssertEqual(records.first?.title, "Old Codex")
        XCTAssertEqual(transport.methods, ["initialize", "thread/list", "thread/list"])
        XCTAssertEqual(transport.notifications, ["initialized"])
        XCTAssertEqual(transport.listParameters.first?["archived"] as? Bool, true)
        XCTAssertEqual(transport.listParameters.last?["cursor"] as? String, "second")
    }

    func testMissingCodexBinaryFailsClosed() {
        let resolved = CodexAppServer.resolveBinary(
            homeDirectory: home,
            environment: ["CODEX_BIN": home.appendingPathComponent("missing").path],
            applicationPath: home.appendingPathComponent("No ChatGPT.app").path,
            pathEntries: []
        )

        XCTAssertNil(resolved)
    }

    func testAntigravityUsesOfficialDryRunAndParsesMainRows() throws {
        let id = "12345678-1234-1234-1234-123456789012"
        let runner = FakeCommandRunner(result: CommandResult(
            status: 0,
            stdout: Data("""
            Matched 1 main conversation(s) and 2 subagent(s) to delete (32.0 MB on disk)
              \(id)  32.0 MB  2026-12-20  main  Old Antigravity
            """.utf8),
            stderr: Data()
        ))

        let group = try SessionCatalog.scanAntigravity(query: query(includeUnarchived: true), runner: runner)

        XCTAssertEqual(group.sessions.map(\.id), [id])
        XCTAssertEqual(group.sessions.first?.title, "Old Antigravity")
        XCTAssertEqual(runner.arguments, ["conversations", "clean", "--older-than=2d", "--dry-run"])
    }

    func testAntigravityCommandFailureIsNotAnEmptySuccessfulScan() throws {
        let runner = FakeCommandRunner(error: CommandRunnerError.launch("agy not found"))

        XCTAssertThrowsError(try SessionCatalog.scanAntigravity(
            query: query(includeUnarchived: true), runner: runner
        ))
    }

    func testQwenRequiresOptInAndSkipsLivePIDs() throws {
        let chats = home.appendingPathComponent(".qwen/projects/work/chats", isDirectory: true)
        let live = "11111111-1111-1111-1111-111111111111"
        let stopped = "22222222-2222-2222-2222-222222222222"
        try writeQwen(chats: chats, id: live, pid: getpid())
        try writeQwen(chats: chats, id: stopped, pid: Int32.max)

        XCTAssertTrue(try SessionCatalog.scan(.qwen, query: query()).sessions.isEmpty)
        let group = try SessionCatalog.scan(.qwen, query: query(includeUnarchived: true))

        XCTAssertEqual(group.sessions.map(\.id), [stopped])
        XCTAssertEqual(group.sessions.first?.filePaths.count, 3)
    }

    func testGeminiRequiresOptInAndUsesMainChatModificationDate() throws {
        let chats = home.appendingPathComponent(".gemini/tmp/work/chats", isDirectory: true)
        let chat = chats.appendingPathComponent("session-2026-12-01T00-00-abcdef.jsonl")
        try write("chat", to: chat)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-5 * 86_400)], ofItemAtPath: chat.path
        )
        try write("ledger", to: chats.appendingPathComponent("session-2026-12-01T00-00-abcdef.json"))

        XCTAssertTrue(try SessionCatalog.scan(.gemini, query: query()).sessions.isEmpty)
        let group = try SessionCatalog.scan(.gemini, query: query(includeUnarchived: true))

        XCTAssertEqual(group.sessions.map(\.id), ["session-2026-12-01T00-00-abcdef"])
        XCTAssertEqual(group.sessions.first?.filePaths.count, 2)
    }

    private func query(includeUnarchived: Bool = false) -> SessionQuery {
        SessionQuery(homeDirectory: home, now: now, olderThanDays: 2, includeUnarchived: includeUnarchived)
    }

    private func writeQwen(chats: URL, id: String, pid: Int32) throws {
        let chat = chats.appendingPathComponent("\(id).jsonl")
        try write("chat", to: chat)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-5 * 86_400)], ofItemAtPath: chat.path
        )
        try write("ledger", to: chats.appendingPathComponent("\(id).ledger.jsonl"))
        try write(#"{"pid":\#(pid)}"#, to: chats.appendingPathComponent("\(id).runtime.json"))
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
}

private final class FakeCodexTransport: CodexTransporting {
    let pages: [[String: Any]]
    private var page = 0
    private(set) var methods: [String] = []
    private(set) var notifications: [String] = []
    private(set) var listParameters: [[String: Any]] = []

    init(pages: [[String: Any]]) {
        self.pages = pages
    }

    func request(method: String, parameters: [String: Any]) throws -> [String: Any] {
        methods.append(method)
        if method == "initialize" { return ["result": [:]] }
        if method == "thread/list" {
            listParameters.append(parameters)
            defer { page += 1 }
            return pages[page]
        }
        return ["result": [:]]
    }

    func notify(method: String, parameters: [String: Any]) throws {
        notifications.append(method)
    }

    func close() {}
}

private final class FakeCommandRunner: CommandRunning {
    let result: CommandResult?
    let error: Error?
    private(set) var arguments: [String] = []

    init(result: CommandResult? = nil, error: Error? = nil) {
        self.result = result
        self.error = error
    }

    func run(executable: String, arguments: [String]) throws -> CommandResult {
        self.arguments = arguments
        if let error { throw error }
        return result!
    }
}
