import CryptoKit
import Foundation

public struct SessionPruneFailure: Codable, Hashable, Sendable {
    public let sessionID: String
    public let error: String

    public init(sessionID: String, error: String) {
        self.sessionID = sessionID
        self.error = error
    }
}

public struct SessionPruneResult: Codable, Hashable, Sendable {
    public let attempted: Int
    public let deleted: Int
    public let failed: [SessionPruneFailure]
    public let remaining: Int

    public init(attempted: Int, deleted: Int, failed: [SessionPruneFailure], remaining: Int) {
        self.attempted = attempted
        self.deleted = deleted
        self.failed = failed
        self.remaining = remaining
    }
}

enum SessionCleanerError: LocalizedError {
    case changed(String)
    case unsafe(String)
    case command(String)

    var errorDescription: String? {
        switch self {
        case .changed(let id): "Session changed since review: \(id)"
        case .unsafe(let message): message
        case .command(let message): message
        }
    }
}

public enum SessionCleaner {
    typealias Scan = (SessionHarness, SessionQuery) throws -> SessionGroup

    public static func prune(group: SessionGroup, query: SessionQuery, trash: Bool) throws -> SessionPruneResult {
        try prune(
            group: group, query: query, trash: trash,
            scan: { try SessionCatalog.scan($0, query: $1) }
        )
    }

    static func prune(
        group: SessionGroup,
        query: SessionQuery,
        trash: Bool,
        scan: Scan,
        codexTransport: CodexTransporting? = nil,
        runner: CommandRunning = ProcessCommandRunner()
    ) throws -> SessionPruneResult {
        guard !group.sessions.isEmpty else {
            return SessionPruneResult(attempted: 0, deleted: 0, failed: [], remaining: 0)
        }
        let fresh = try scan(group.harness, query)
        if group.harness == .antigravity {
            return try pruneAntigravity(group: group, fresh: fresh, query: query, runner: runner, scan: scan)
        }
        var transport: CodexTransporting?
        var ownsTransport = false
        if group.harness == .codex {
            if let codexTransport {
                transport = codexTransport
            } else {
                guard let binary = CodexAppServer.resolveBinary(homeDirectory: query.homeDirectory) else {
                    throw CodexAppServerError.unavailable
                }
                transport = try CodexAppServer.connect(binary: binary)
                ownsTransport = true
            }
        }
        defer { if ownsTransport { transport?.close() } }

        var deleted = 0
        var failed: [SessionPruneFailure] = []
        for reviewed in group.sessions {
            do {
                guard let current = fresh.sessions.first(where: {
                    $0.id == reviewed.id && $0.sourcePath == reviewed.sourcePath
                }) else { throw SessionCleanerError.changed(reviewed.id) }
                try delete(current, reviewed: reviewed, group: group, query: query, trash: trash, transport: transport)
                deleted += 1
            } catch {
                failed.append(SessionPruneFailure(sessionID: reviewed.id, error: error.localizedDescription))
            }
        }
        let remaining = (try? scan(group.harness, query).sessions.count) ?? (group.sessions.count - deleted)
        return SessionPruneResult(
            attempted: group.sessions.count,
            deleted: deleted,
            failed: failed,
            remaining: remaining
        )
    }

    private static func delete(
        _ current: SessionRecord,
        reviewed: SessionRecord,
        group: SessionGroup,
        query: SessionQuery,
        trash: Bool,
        transport: CodexTransporting?
    ) throws {
        switch group.harness {
        case .claudeDesktop:
            try removeFiles(current, reviewed: reviewed, trash: trash)
            try updateClaudeDesktopIndex(for: current)
        case .claudeCode:
            try removeFiles(current, reviewed: reviewed, trash: trash)
            try writeClaudeTombstone(for: current, query: query)
        case .kimi:
            try deleteKimi(current, reviewed: reviewed, query: query, trash: trash)
        case .cursor:
            try deleteCursor(current, query: query)
        case .goose:
            try deleteGoose(current, query: query)
        case .openCode:
            try deleteOpenCode(current, query: query)
        case .codex:
            guard let transport else { throw CodexAppServerError.unavailable }
            try CodexAppServer.deleteArchived(id: current.id, transport: transport)
        case .antigravity:
            throw SessionCleanerError.command("Antigravity cleanup is handled as one official batch")
        case .qwen, .gemini:
            try removeFiles(current, reviewed: reviewed, trash: trash)
        }
    }

    private static func removeFiles(_ current: SessionRecord, reviewed: SessionRecord, trash: Bool) throws {
        guard Set(current.filePaths) == Set(reviewed.filePaths) else {
            throw SessionCleanerError.changed(current.id)
        }
        for path in current.filePaths {
            guard FileSafety.isSafe(path) else { throw SessionCleanerError.unsafe("Unsafe session path: \(path)") }
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            if trash {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } else {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func updateClaudeDesktopIndex(for record: SessionRecord) throws {
        guard let sessionFile = record.filePaths.first else { return }
        let index = (sessionFile as NSString).deletingLastPathComponent + "/archived-sessions.idx"
        guard FileSafety.isSafe(index), let data = try? Data(contentsOf: URL(fileURLWithPath: index)),
              let original = try? JSONSerialization.jsonObject(with: data)
        else { return }
        var updated = original
        if let values = original as? [Any] {
            updated = values.filter { ($0 as? String) != record.id }
        } else if var dictionary = original as? [String: Any], let values = dictionary["archived"] as? [Any] {
            dictionary["archived"] = values.filter { ($0 as? String) != record.id }
            updated = dictionary
        }
        try JSONSerialization.data(withJSONObject: updated).write(to: URL(fileURLWithPath: index), options: .atomic)
    }

    private static func writeClaudeTombstone(for record: SessionRecord, query: SessionQuery) throws {
        let digest = SHA256.hash(data: Data((record.id + ".jsonl").lowercased().utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        let directory = query.homeDirectory.appendingPathComponent(".claude/state/deleted-transcripts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: directory.appendingPathComponent(name))
    }

    private static func deleteKimi(
        _ current: SessionRecord,
        reviewed: SessionRecord,
        query: SessionQuery,
        trash: Bool
    ) throws {
        let database = try SQLiteStore(path: current.sourcePath, readOnly: false)
        try database.transaction {
            let rows = try database.query(
                "SELECT * FROM session_summary WHERE id = ? AND archived = 1", bindings: [.text(current.id)]
            )
            guard rows.count == 1 else { throw SessionCleanerError.changed(current.id) }
            try writeBackup(rows: [("session_summary", rows[0])], for: current, query: query)
            try removeFiles(current, reviewed: reviewed, trash: trash)
            try database.execute(
                "DELETE FROM session_summary WHERE id = ? AND archived = 1", bindings: [.text(current.id)]
            )
            guard database.changes == 1 else { throw SessionCleanerError.changed(current.id) }
        }
        let encodedID = String(decoding: try JSONEncoder().encode(current.id), as: UTF8.self)
        let journal = query.homeDirectory.appendingPathComponent(".kimi-code/session_index.jsonl")
        let handle = try FileHandle(forWritingTo: journal)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"sessionId\":\(encodedID),\"deleted\":true}\n".utf8))
    }

    private static func deleteCursor(_ current: SessionRecord, query: SessionQuery) throws {
        let database = try SQLiteStore(path: current.sourcePath, readOnly: false)
        try database.transaction {
            let headers = try database.query(
                "SELECT * FROM composerHeaders WHERE composerId = ? AND isArchived = 1", bindings: [.text(current.id)]
            )
            let composer = try database.query(
                "SELECT key, value FROM cursorDiskKV WHERE key = 'composerData:' || ?", bindings: [.text(current.id)]
            )
            var composerArchived = false
            if let value = composer.first?["value"]?.text,
               let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any] {
                composerArchived = object["isArchived"] as? Bool == true
                if object["isArchived"] as? Bool == false { throw SessionCleanerError.changed(current.id) }
            }
            guard headers.count == 1 || composerArchived else { throw SessionCleanerError.changed(current.id) }
            let bubbles = try database.query(
                "SELECT * FROM cursorDiskKV WHERE key = 'composerData:' || ? OR key LIKE 'bubbleId:' || ? || ':%'",
                bindings: [.text(current.id), .text(current.id)]
            )
            try writeBackup(
                rows: headers.map { ("composerHeaders", $0) } + bubbles.map { ("cursorDiskKV", $0) },
                for: current, query: query
            )
            try database.execute(
                "DELETE FROM cursorDiskKV WHERE key = 'composerData:' || ? OR key LIKE 'bubbleId:' || ? || ':%'",
                bindings: [.text(current.id), .text(current.id)]
            )
            try database.execute(
                "DELETE FROM composerHeaders WHERE composerId = ? AND isArchived = 1", bindings: [.text(current.id)]
            )
        }
    }

    private static func deleteGoose(_ current: SessionRecord, query: SessionQuery) throws {
        let database = try SQLiteStore(path: current.sourcePath, readOnly: false)
        try database.transaction {
            let sessions = try database.query(
                "SELECT * FROM sessions WHERE id = ? AND archived_at IS NOT NULL", bindings: [.text(current.id)]
            )
            guard sessions.count == 1 else { throw SessionCleanerError.changed(current.id) }
            var rows = sessions.map { ("sessions", $0) }
            if try database.tableExists("messages") {
                let messages = try database.query("SELECT * FROM messages WHERE session_id = ?", bindings: [.text(current.id)])
                rows += messages.map { ("messages", $0) }
            }
            try writeBackup(rows: rows, for: current, query: query)
            if try database.tableExists("messages") {
                try database.execute("DELETE FROM messages WHERE session_id = ?", bindings: [.text(current.id)])
            }
            try database.execute(
                "DELETE FROM sessions WHERE id = ? AND archived_at IS NOT NULL", bindings: [.text(current.id)]
            )
            guard database.changes == 1 else { throw SessionCleanerError.changed(current.id) }
        }
    }

    private static func deleteOpenCode(_ current: SessionRecord, query: SessionQuery) throws {
        let database = try SQLiteStore(path: current.sourcePath, readOnly: false)
        try database.transaction {
            var archived = 0
            var rows: [(String, [String: SQLiteValue])] = []
            for table in ["session", "session_v2"] {
                let columns = try database.columns(table: table)
                guard columns.contains("time_archived") else { continue }
                let selected = try database.query(
                    "SELECT * FROM \(table) WHERE id = ? AND time_archived IS NOT NULL", bindings: [.text(current.id)]
                )
                archived += selected.count
                rows += selected.map { (table, $0) }
            }
            guard archived > 0 else { throw SessionCleanerError.changed(current.id) }
            for table in ["session_message", "session_share", "session_pending", "session_inbox", "todo", "message"] {
                guard try database.tableExists(table), try database.columns(table: table).contains("session_id") else { continue }
                let children = try database.query("SELECT * FROM \(table) WHERE session_id = ?", bindings: [.text(current.id)])
                rows += children.map { (table, $0) }
            }
            try writeBackup(rows: rows, for: current, query: query)
            for table in ["session_message", "session_share", "session_pending", "session_inbox", "todo", "message"] {
                guard try database.tableExists(table), try database.columns(table: table).contains("session_id") else { continue }
                try database.execute("DELETE FROM \(table) WHERE session_id = ?", bindings: [.text(current.id)])
            }
            for table in ["session", "session_v2"] {
                guard try database.columns(table: table).contains("time_archived") else { continue }
                try database.execute(
                    "DELETE FROM \(table) WHERE id = ? AND time_archived IS NOT NULL", bindings: [.text(current.id)]
                )
            }
        }
    }

    private static func pruneAntigravity(
        group: SessionGroup,
        fresh: SessionGroup,
        query: SessionQuery,
        runner: CommandRunning,
        scan: Scan
    ) throws -> SessionPruneResult {
        let result = try runner.run(
            executable: group.sourcePath,
            arguments: ["conversations", "clean", "--older-than=\(query.olderThanDays)d", "--yes"]
        )
        guard result.status == 0 else {
            let message = String(decoding: result.stderr, as: UTF8.self)
            throw SessionCleanerError.command(message.isEmpty ? "agy conversations clean failed" : message)
        }
        let remaining = (try? scan(.antigravity, query).sessions.count) ?? fresh.sessions.count
        let deleted = max(0, fresh.sessions.count - remaining)
        let failed = remaining == 0 ? [] : [SessionPruneFailure(
            sessionID: "antigravity", error: "\(remaining) Antigravity conversation groups remain"
        )]
        return SessionPruneResult(attempted: group.sessions.count, deleted: deleted, failed: failed, remaining: remaining)
    }

    private static func writeBackup(
        rows: [(String, [String: SQLiteValue])],
        for record: SessionRecord,
        query: SessionQuery
    ) throws {
        let objects: [[String: Any]] = rows.map { table, row in
            [
                "table": table,
                "row": row.mapValues { value -> Any in
                    switch value {
                    case .null: return NSNull()
                    case .integer(let number): return number
                    case .double(let number): return ["double": String(number)]
                    case .text(let text): return text
                    case .data(let data): return ["base64": data.base64EncodedString()]
                    }
                },
            ]
        }
        let directory = query.homeDirectory
            .appendingPathComponent(".local/share/puremac/session-backups", isDirectory: true)
            .appendingPathComponent(String(Int(Date().timeIntervalSince1970)), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeID = record.id.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let file = directory.appendingPathComponent(String(safeID) + "-" + UUID().uuidString + ".json")
        try JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys]).write(to: file)
    }
}
