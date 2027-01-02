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

    var errorDescription: String? {
        switch self {
        case .changed(let id): "Session changed since review: \(id)"
        case .unsafe(let message): message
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
        scan: Scan
    ) throws -> SessionPruneResult {
        guard group.harness.supportsPruning else {
            throw SessionCleanerError.unsafe("\(group.harness.displayName) cleanup is unavailable: its command cannot guarantee deletion of only the reviewed local archived sessions.")
        }
        guard !group.sessions.isEmpty else {
            return SessionPruneResult(attempted: 0, deleted: 0, failed: [], remaining: 0)
        }
        var deleted = 0
        var failed: [SessionPruneFailure] = []
        for reviewed in group.sessions {
            do {
                let fresh = try scan(group.harness, query)
                let matches = fresh.sessions.filter { $0.id == reviewed.id && $0.sourcePath == reviewed.sourcePath }
                guard fresh.sourcePath == group.sourcePath, matches.count == 1,
                      let current = matches.first, current == reviewed, query.includes(current.modifiedAt)
                else { throw SessionCleanerError.changed(reviewed.id) }
                try delete(current, reviewed: reviewed, group: group, query: query, trash: trash)
                deleted += 1
            } catch {
                failed.append(SessionPruneFailure(sessionID: reviewed.id, error: error.localizedDescription))
            }
        }
        let remaining: Int
        do {
            remaining = try scan(group.harness, query).sessions.count
        } catch {
            remaining = max(0, group.sessions.count - deleted)
            failed.append(SessionPruneFailure(sessionID: group.harness.rawValue, error: "Could not verify remaining sessions: \(error.localizedDescription)"))
        }
        return SessionPruneResult(attempted: group.sessions.count, deleted: deleted, failed: failed, remaining: remaining)
    }

    private static func delete(
        _ current: SessionRecord,
        reviewed: SessionRecord,
        group: SessionGroup,
        query: SessionQuery,
        trash: Bool
    ) throws {
        switch group.harness {
        case .claudeDesktop:
            let index = try prepareClaudeDesktopIndex(for: current)
            try removeFiles(current, reviewed: reviewed, trash: trash)
            if let (url, data) = index { try data.write(to: url, options: .atomic) }
        case .claudeCode:
            let tombstone = try prepareClaudeTombstone(for: current, query: query)
            try removeFiles(current, reviewed: reviewed, trash: trash)
            try Data().write(to: tombstone, options: .atomic)
        case .kimi:
            try deleteKimi(current, reviewed: reviewed, query: query, trash: trash)
        case .cursor:
            try deleteCursor(current, query: query)
        case .goose:
            try deleteGoose(current, query: query)
        case .openCode:
            try deleteOpenCode(current, query: query)
        case .codex, .antigravity:
            throw SessionCleanerError.unsafe("This provider supports read-only review only")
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

    private static func prepareClaudeDesktopIndex(for record: SessionRecord) throws -> (URL, Data)? {
        guard let sessionFile = record.filePaths.first else { return nil }
        let index = (sessionFile as NSString).deletingLastPathComponent + "/archived-sessions.idx"
        guard FileSafety.isSafe(index) else { throw SessionCleanerError.unsafe("Unsafe Claude archive index") }
        guard FileManager.default.fileExists(atPath: index) else { return nil }
        let data = try Data(contentsOf: URL(fileURLWithPath: index))
        let original = try JSONSerialization.jsonObject(with: data)
        let updated: Any
        if let values = original as? [Any] {
            updated = values.filter { ($0 as? String) != record.id }
        } else if var dictionary = original as? [String: Any], let values = dictionary["archived"] as? [Any] {
            dictionary["archived"] = values.filter { ($0 as? String) != record.id }
            updated = dictionary
        } else {
            throw SessionCleanerError.unsafe("Unsupported Claude archive index; no session removed")
        }
        return (URL(fileURLWithPath: index), try JSONSerialization.data(withJSONObject: updated))
    }

    private static func prepareClaudeTombstone(for record: SessionRecord, query: SessionQuery) throws -> URL {
        let digest = SHA256.hash(data: Data((record.id + ".jsonl").lowercased().utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        let directory = query.homeDirectory.appendingPathComponent(".claude/state/deleted-transcripts", isDirectory: true)
        let file = directory.appendingPathComponent(name)
        guard FileSafety.isSafe(file.path) else { throw SessionCleanerError.unsafe("Unsafe Claude tombstone path") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard FileManager.default.isWritableFile(atPath: directory.path) else {
            throw SessionCleanerError.unsafe("Claude tombstone directory is not writable")
        }
        return file
    }

    private static func deleteKimi(
        _ current: SessionRecord,
        reviewed: SessionRecord,
        query: SessionQuery,
        trash: Bool
    ) throws {
        let journal = query.homeDirectory.appendingPathComponent(".kimi-code/session_index.jsonl")
        guard FileSafety.isSafe(journal.path) else { throw SessionCleanerError.unsafe("Unsafe Kimi deletion journal") }
        if !FileManager.default.fileExists(atPath: journal.path) {
            guard FileManager.default.createFile(atPath: journal.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
                throw SessionCleanerError.unsafe("Could not create Kimi deletion journal")
            }
        }
        guard try FileManager.default.attributesOfItem(atPath: journal.path)[.type] as? FileAttributeType == .typeRegular else {
            throw SessionCleanerError.unsafe("Kimi deletion journal is not a regular file")
        }
        let handle = try FileHandle(forUpdating: journal)
        defer { try? handle.close() }
        let database = try SQLiteStore(path: current.sourcePath, readOnly: false)
        try database.transaction {
            let rows = try database.query(
                "SELECT * FROM session_summary WHERE id = ? AND archived = 1", bindings: [.text(current.id)]
            )
            guard rows.count == 1 else { throw SessionCleanerError.changed(current.id) }
            try requireMatchingDate(sqliteDate(rows[0]["updated_at"]), record: current, query: query)
            try writeBackup(rows: [("session_summary", rows[0])], for: current, harness: .kimi, query: query)
            try database.execute(
                "DELETE FROM session_summary WHERE id = ? AND archived = 1", bindings: [.text(current.id)]
            )
            guard database.changes == 1 else { throw SessionCleanerError.changed(current.id) }
            try removeFiles(current, reviewed: reviewed, trash: trash)
        }
        let encodedID = String(decoding: try JSONEncoder().encode(current.id), as: UTF8.self)
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            let last = try handle.read(upToCount: 1)
            try handle.seekToEnd()
            if last != Data([0x0A]) { try handle.write(contentsOf: Data([0x0A])) }
        }
        try handle.write(contentsOf: Data("{\"sessionId\":\(encodedID),\"deleted\":true}\n".utf8))
    }

    private static func deleteCursor(_ current: SessionRecord, query: SessionQuery) throws {
        let database = try SQLiteStore(path: current.sourcePath, readOnly: false)
        try database.transaction {
            guard try SessionCatalog.cursorRecords(in: database, query: query, id: current.id) == [current] else {
                throw SessionCleanerError.changed(current.id)
            }
            let hasHeaders = try database.tableExists("composerHeaders")
            let hasDiskValues = try database.tableExists("cursorDiskKV")
            let headers = hasHeaders ? try database.query(
                "SELECT * FROM composerHeaders WHERE composerId = ? AND isArchived = 1", bindings: [.text(current.id)]
            ) : []
            let bubbles = hasDiskValues ? try database.query(
                "SELECT * FROM cursorDiskKV WHERE key = 'composerData:' || ? OR instr(key, 'bubbleId:' || ? || ':') = 1",
                bindings: [.text(current.id), .text(current.id)]
            ) : []
            try writeBackup(
                rows: headers.map { ("composerHeaders", $0) } + bubbles.map { ("cursorDiskKV", $0) },
                for: current, harness: .cursor, query: query
            )
            if hasDiskValues {
                try database.execute(
                    "DELETE FROM cursorDiskKV WHERE key = 'composerData:' || ? OR instr(key, 'bubbleId:' || ? || ':') = 1",
                    bindings: [.text(current.id), .text(current.id)]
                )
            }
            if hasHeaders {
                try database.execute("DELETE FROM composerHeaders WHERE composerId = ? AND isArchived = 1", bindings: [.text(current.id)])
            }
        }
    }

    private static func deleteGoose(_ current: SessionRecord, query: SessionQuery) throws {
        let database = try SQLiteStore(path: current.sourcePath, readOnly: false)
        try database.transaction {
            let sessions = try database.query(
                "SELECT * FROM sessions WHERE id = ? AND archived_at IS NOT NULL", bindings: [.text(current.id)]
            )
            guard sessions.count == 1 else { throw SessionCleanerError.changed(current.id) }
            let date = [sessions[0]["updated_at"], sessions[0]["created_at"], sessions[0]["archived_at"]]
                .compactMap { $0 }.first { $0 != .null }
            try requireMatchingDate(sqliteDate(date), record: current, query: query)
            var rows = sessions.map { ("sessions", $0) }
            if try database.tableExists("messages") {
                let messages = try database.query("SELECT * FROM messages WHERE session_id = ?", bindings: [.text(current.id)])
                rows += messages.map { ("messages", $0) }
            }
            try writeBackup(rows: rows, for: current, harness: .goose, query: query)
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
            guard try SessionCatalog.openCodeRecords(in: database, query: query, id: current.id) == [current] else {
                throw SessionCleanerError.changed(current.id)
            }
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
            try writeBackup(rows: rows, for: current, harness: .openCode, query: query)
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

    private static func writeBackup(
        rows: [(String, [String: SQLiteValue])],
        for record: SessionRecord,
        harness: SessionHarness,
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
        let manager = FileManager.default
        let root = query.homeDirectory.appendingPathComponent(".local/share/puremac/session-backups", isDirectory: true)
        guard FileSafety.isSafe(root.path) else { throw SessionCleanerError.unsafe("Unsafe session backup directory") }
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let safeID = record.id.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let file = directory.appendingPathComponent(String(safeID) + "-" + UUID().uuidString + ".json")
        let envelope: [String: Any] = [
            "formatVersion": 1,
            "harness": harness.rawValue,
            "sourcePath": record.sourcePath,
            "sessionID": record.id,
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "rows": objects,
        ]
        let data = try JSONSerialization.data(withJSONObject: envelope, options: [.prettyPrinted, .sortedKeys])
        guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw SessionCleanerError.unsafe("Could not create private session backup")
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
    }

    private static func requireMatchingDate(_ date: Date?, record: SessionRecord, query: SessionQuery) throws {
        guard date == record.modifiedAt, query.includes(date) else { throw SessionCleanerError.changed(record.id) }
    }
}
