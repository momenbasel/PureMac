import Foundation

public enum SessionCatalogError: Error {
    case unavailable(String)
}

public enum SessionCatalog {
    public static func scan(_ query: SessionQuery) -> [SessionGroup] {
        let harnesses = SessionHarness.allCases.filter {
            query.includeUnarchived || !$0.requiresUnarchivedOptIn
        }
        return harnesses.compactMap { harness in
            guard let group = try? scan(harness, query: query), !group.sessions.isEmpty else { return nil }
            return group
        }
    }

    public static func scan(_ harness: SessionHarness, query: SessionQuery) throws -> SessionGroup {
        guard query.includeUnarchived || !harness.requiresUnarchivedOptIn else {
            return SessionGroup(harness: harness, sourcePath: root(harness, query: query), sessions: [])
        }
        let sessions: [SessionRecord]
        switch harness {
        case .claudeDesktop:
            sessions = scanClaudeDesktop(query: query)
        case .claudeCode:
            sessions = scanClaudeCode(query: query)
        case .kimi:
            sessions = try scanKimi(query: query)
        case .cursor:
            sessions = try scanCursor(query: query)
        case .goose:
            sessions = try scanGoose(query: query)
        case .openCode:
            sessions = try scanOpenCode(query: query)
        default:
            sessions = []
        }
        return SessionGroup(
            harness: harness,
            sourcePath: root(harness, query: query),
            sessions: sessions.sorted { ($0.modifiedAt ?? .distantPast) < ($1.modifiedAt ?? .distantPast) }
        )
    }

    static func root(_ harness: SessionHarness, query: SessionQuery) -> String {
        let home = query.homeDirectory.path
        switch harness {
        case .claudeDesktop:
            return home + "/Library/Application Support/Claude/claude-code-sessions"
        case .claudeCode:
            return home + "/.claude/projects"
        case .codex:
            return home + "/.codex"
        case .kimi:
            return home + "/.kimi-code/database/session-index-v5.sqlite"
        case .cursor:
            return home + "/Library/Application Support/Cursor/User"
        case .goose:
            return home + "/.local/share/goose/sessions/sessions.db"
        case .openCode:
            return home + "/.local/share/opencode/opencode.db"
        case .antigravity:
            return home + "/.local/bin/agy"
        case .qwen:
            return home + "/.qwen/projects"
        case .gemini:
            return home + "/.gemini/tmp"
        }
    }

    private static func scanClaudeDesktop(query: SessionQuery) -> [SessionRecord] {
        let root = root(.claudeDesktop, query: query)
        let manager = FileManager.default
        guard let accounts = try? manager.contentsOfDirectory(atPath: root) else { return [] }
        let live = liveClaudeSessionIDs(query: query)
        var records: [SessionRecord] = []
        for account in accounts {
            let accountPath = root + "/" + account
            guard let organizations = try? manager.contentsOfDirectory(atPath: accountPath) else { continue }
            for organization in organizations {
                let directory = accountPath + "/" + organization
                guard let names = try? manager.contentsOfDirectory(atPath: directory) else { continue }
                for name in names where name.hasPrefix("local_") && name.hasSuffix(".json") {
                    let path = directory + "/" + name
                    guard let object = jsonObject(at: path),
                          object["isArchived"] as? Bool == true,
                          object["isRunning"] as? Bool != true,
                          let modified = sessionDate(object["lastActivityAt"] ?? object["createdAt"]),
                          query.includes(modified)
                    else { continue }
                    let id = object["sessionId"] as? String ?? String(name.dropLast(5))
                    let cliID = (object["cliSessionId"] as? String ?? String(id.dropFirst(id.hasPrefix("local_") ? 6 : 0))).lowercased()
                    guard !live.contains(cliID), let bytes = FileSafety.bytes(at: path) else { continue }
                    records.append(SessionRecord(
                        id: id,
                        title: object["title"] as? String ?? id,
                        modifiedAt: modified,
                        sourcePath: path,
                        filePaths: [path],
                        sizeBytes: bytes
                    ))
                }
            }
        }
        return records
    }

    private static func scanClaudeCode(query: SessionQuery) -> [SessionRecord] {
        let projectsRoot = root(.claudeCode, query: query)
        let manager = FileManager.default
        let live = liveClaudeSessionIDs(query: query)
        guard let projects = try? manager.contentsOfDirectory(atPath: projectsRoot) else { return [] }
        var records: [SessionRecord] = []
        for project in projects {
            let projectPath = projectsRoot + "/" + project
            guard let entries = try? manager.contentsOfDirectory(atPath: projectPath) else { continue }
            for entry in entries where UUID(uuidString: entry) != nil {
                let id = entry.lowercased()
                guard !live.contains(id) else { continue }
                let markerPath = projectPath + "/" + entry + "/archived.json"
                let transcript = projectPath + "/" + entry + ".jsonl"
                guard let marker = jsonObject(at: markerPath), marker["archived"] as? Bool == true,
                      FileSafety.isSafe(transcript),
                      let attributes = try? manager.attributesOfItem(atPath: transcript),
                      attributes[.type] as? FileAttributeType == .typeRegular,
                      let modified = attributes[.modificationDate] as? Date,
                      query.includes(modified)
                else { continue }
                let paths = [transcript, projectPath + "/" + entry]
                var bytes: Int64 = 0
                var valid = true
                for path in paths {
                    guard let size = FileSafety.bytes(at: path) else {
                        valid = false
                        break
                    }
                    bytes += size
                }
                guard valid else { continue }
                records.append(SessionRecord(
                    id: id,
                    title: "Claude Code " + id.prefix(8),
                    modifiedAt: modified,
                    sourcePath: transcript,
                    filePaths: paths,
                    sizeBytes: bytes
                ))
            }
        }
        return records
    }

    private static func scanKimi(query: SessionQuery) throws -> [SessionRecord] {
        let path = root(.kimi, query: query)
        let database = try SQLiteStore(path: path)
        let columns = try database.columns(table: "session_summary")
        guard columns.isSuperset(of: ["id", "archived"]) else { return [] }
        let timestamp = columns.contains("updated_at") ? "updated_at" : "NULL"
        let title = columns.contains("title") ? "title" : "id"
        let rows = try database.query("SELECT id, \(title) AS title, \(timestamp) AS modified FROM session_summary WHERE archived = 1")
        let directories = kimiSessionDirectories(query: query)
        let sessionsRoot = query.homeDirectory.path + "/.kimi-code/sessions/"
        var records: [SessionRecord] = []
        for row in rows {
            guard let id = row["id"]?.text,
                  let modified = sqliteDate(row["modified"]),
                  query.includes(modified)
            else { continue }
            let directory = directories[id]
            if let directory {
                guard directory.hasPrefix(sessionsRoot), FileSafety.isSafe(directory) else { continue }
            }
            let files = directory.flatMap { FileManager.default.fileExists(atPath: $0) ? [$0] : nil } ?? []
            records.append(SessionRecord(
                id: id,
                title: row["title"]?.text ?? id,
                modifiedAt: modified,
                sourcePath: path,
                filePaths: files,
                sizeBytes: files.first.flatMap { FileSafety.bytes(at: $0) } ?? 0
            ))
        }
        return records
    }

    private static func kimiSessionDirectories(query: SessionQuery) -> [String: String] {
        let path = query.homeDirectory.path + "/.kimi-code/session_index.jsonl"
        guard FileSafety.isSafe(path), let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["sessionId"] as? String,
                  let directory = object["sessionDir"] as? String
            else { continue }
            result[id] = directory
        }
        return result
    }

    private static func scanCursor(query: SessionQuery) throws -> [SessionRecord] {
        let base = root(.cursor, query: query)
        var paths = [base + "/globalStorage/state.vscdb"]
        if let workspaces = try? FileManager.default.contentsOfDirectory(atPath: base + "/workspaceStorage") {
            paths += workspaces.map { base + "/workspaceStorage/" + $0 + "/state.vscdb" }
        }
        var found: [String: SessionRecord] = [:]
        for path in paths where FileManager.default.fileExists(atPath: path) {
            let database = try SQLiteStore(path: path)
            let headerColumns = try database.columns(table: "composerHeaders")
            if headerColumns.isSuperset(of: ["composerId", "isArchived"]) {
                let timestamp = headerColumns.contains("lastUpdatedAt")
                    ? (headerColumns.contains("createdAt") ? "COALESCE(lastUpdatedAt, createdAt)" : "lastUpdatedAt")
                    : (headerColumns.contains("createdAt") ? "createdAt" : "NULL")
                let rows = try database.query("SELECT composerId, \(timestamp) AS modified FROM composerHeaders WHERE isArchived = 1")
                for row in rows {
                    guard let id = row["composerId"]?.text,
                          let modified = sqliteDate(row["modified"]),
                          query.includes(modified)
                    else { continue }
                    found[path + "|" + id] = SessionRecord(
                        id: id, title: id, modifiedAt: modified, sourcePath: path
                    )
                }
            }
            let diskColumns = try database.columns(table: "cursorDiskKV")
            guard diskColumns.isSuperset(of: ["key", "value"]) else { continue }
            let rows = try database.query("SELECT key, value FROM cursorDiskKV WHERE key LIKE 'composerData:%'")
            for row in rows {
                guard let key = row["key"]?.text,
                      let value = row["value"]?.text,
                      let data = value.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      object["isArchived"] as? Bool == true
                else { continue }
                let id = object["composerId"] as? String ?? String(key.dropFirst("composerData:".count))
                guard let modified = sessionDate(object["lastUpdatedAt"] ?? object["createdAt"]),
                      query.includes(modified)
                else { continue }
                let recordKey = path + "|" + id
                if let existing = found[recordKey], let previous = existing.modifiedAt, previous > modified { continue }
                found[recordKey] = SessionRecord(
                    id: id,
                    title: object["title"] as? String ?? object["name"] as? String ?? id,
                    modifiedAt: modified,
                    sourcePath: path,
                    sizeBytes: Int64(value.utf8.count)
                )
            }
        }
        return Array(found.values)
    }

    private static func scanGoose(query: SessionQuery) throws -> [SessionRecord] {
        let path = root(.goose, query: query)
        let database = try SQLiteStore(path: path)
        let columns = try database.columns(table: "sessions")
        guard columns.isSuperset(of: ["id", "archived_at"]) else { return [] }
        let title = columns.contains("name") ? "name" : "id"
        let updated = columns.contains("updated_at") ? "updated_at" : "archived_at"
        let created = columns.contains("created_at") ? "created_at" : "archived_at"
        let rows = try database.query(
            "SELECT id, \(title) AS title, COALESCE(\(updated), \(created), archived_at) AS modified FROM sessions WHERE archived_at IS NOT NULL"
        )
        return rows.compactMap { row in
            guard let id = row["id"]?.text,
                  let modified = sqliteDate(row["modified"]),
                  query.includes(modified)
            else { return nil }
            return SessionRecord(
                id: id,
                title: row["title"]?.text ?? id,
                modifiedAt: modified,
                sourcePath: path
            )
        }
    }

    private static func scanOpenCode(query: SessionQuery) throws -> [SessionRecord] {
        let path = root(.openCode, query: query)
        let database = try SQLiteStore(path: path)
        var found: [String: SessionRecord] = [:]
        for table in ["session", "session_v2"] {
            let columns = try database.columns(table: table)
            guard columns.isSuperset(of: ["id", "time_archived", "time_updated"]) else { continue }
            let title = columns.contains("title") ? "title" : "id"
            let rows = try database.query(
                "SELECT id, \(title) AS title, time_updated AS modified FROM \(table) WHERE time_archived IS NOT NULL"
            )
            for row in rows {
                guard let id = row["id"]?.text,
                      let modified = sqliteDate(row["modified"]),
                      query.includes(modified)
                else { continue }
                if let existing = found[id], let previous = existing.modifiedAt, previous > modified { continue }
                found[id] = SessionRecord(
                    id: id,
                    title: row["title"]?.text ?? id,
                    modifiedAt: modified,
                    sourcePath: path
                )
            }
        }
        return Array(found.values)
    }

    private static func liveClaudeSessionIDs(query: SessionQuery) -> Set<String> {
        let directory = query.homeDirectory.path + "/.claude/sessions"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        var result: Set<String> = []
        for name in names where name.hasSuffix(".json") {
            guard let object = jsonObject(at: directory + "/" + name),
                  let id = object["sessionId"] as? String,
                  let pid = object["pid"] as? NSNumber,
                  FileSafety.isProcessAlive(pid.int32Value)
            else { continue }
            result.insert(id.lowercased())
        }
        return result
    }
}
