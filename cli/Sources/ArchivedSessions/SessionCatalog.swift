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
        case .codex:
            guard let binary = CodexAppServer.resolveBinary(homeDirectory: query.homeDirectory) else {
                throw CodexAppServerError.unavailable
            }
            let transport = try CodexAppServer.connect(binary: binary)
            defer { transport.close() }
            sessions = try CodexAppServer.listArchived(transport: transport, query: query)
        case .antigravity:
            return try scanAntigravity(query: query, runner: ProcessCommandRunner())
        case .qwen:
            sessions = scanQwen(query: query)
        case .gemini:
            sessions = scanGemini(query: query)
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

    static func scanAntigravity(query: SessionQuery, runner: CommandRunning) throws -> SessionGroup {
        let path = root(.antigravity, query: query)
        guard query.includeUnarchived else {
            return SessionGroup(harness: .antigravity, sourcePath: path, sessions: [])
        }
        let result = try runner.run(
            executable: path,
            arguments: ["conversations", "clean", "--older-than=\(query.olderThanDays)d", "--dry-run"]
        )
        guard result.status == 0 else {
            let message = String(decoding: result.stderr, as: UTF8.self)
            throw SessionCatalogError.unavailable(message.isEmpty ? "agy conversations clean failed" : message)
        }
        let sessions = parseAntigravity(String(decoding: result.stdout, as: UTF8.self), query: query)
        return SessionGroup(harness: .antigravity, sourcePath: path, sessions: sessions)
    }

    private static func parseAntigravity(_ output: String, query: SessionQuery) -> [SessionRecord] {
        var records: [SessionRecord] = []
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            let parts = text.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 5,
                  let id = parts.first.map(String.init),
                  UUID(uuidString: id) != nil,
                  parts[4].lowercased() == "main"
            else { continue }
            let dateText = String(parts[3])
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy-MM-dd"
            guard let modified = formatter.date(from: dateText), query.includes(modified) else { continue }
            let parsedTitle = parts.dropFirst(5).joined(separator: " ")
            let title = parsedTitle.isEmpty ? id : parsedTitle
            records.append(SessionRecord(
                id: id,
                title: title,
                modifiedAt: modified,
                sourcePath: root(.antigravity, query: query),
                sizeBytes: 0
            ))
        }
        return records
    }

    private static func scanQwen(query: SessionQuery) -> [SessionRecord] {
        scanFileChats(harness: .qwen, query: query) { name in
            guard name.hasSuffix(".jsonl") || name.hasSuffix(".runtime.json") else { return nil }
            let id = String(name.split(separator: ".").first ?? "")
            return UUID(uuidString: id) == nil ? nil : id.lowercased()
        }
    }

    private static func scanGemini(query: SessionQuery) -> [SessionRecord] {
        let root = root(.gemini, query: query)
        return scanFileChats(root: root, query: query) { name in
            guard name.hasPrefix("session-"), name.hasSuffix(".jsonl") || name.hasSuffix(".json") else { return nil }
            return String(name.split(separator: ".").first ?? "")
        }
    }

    private static func scanFileChats(
        harness: SessionHarness,
        query: SessionQuery,
        identifier: (String) -> String?
    ) -> [SessionRecord] {
        scanFileChats(root: root(harness, query: query), query: query, identifier: identifier)
    }

    private static func scanFileChats(
        root: String,
        query: SessionQuery,
        identifier: (String) -> String?
    ) -> [SessionRecord] {
        let manager = FileManager.default
        guard let projects = try? manager.contentsOfDirectory(atPath: root) else { return [] }
        var records: [SessionRecord] = []
        for project in projects {
            let chats = root + "/" + project + "/chats"
            guard let names = try? manager.contentsOfDirectory(atPath: chats) else { continue }
            var groups: [String: [String]] = [:]
            for name in names {
                guard let id = identifier(name) else { continue }
                groups[id, default: []].append(name)
            }
            for (id, names) in groups {
                let main = names.first { $0.hasSuffix(".jsonl") && !$0.contains(".ledger.") } ?? names.sorted().first
                guard let main else { continue }
                let mainPath = chats + "/" + main
                if let runtime = jsonObject(at: chats + "/" + id + ".runtime.json"),
                   let pid = runtime["pid"] as? NSNumber,
                   FileSafety.isProcessAlive(pid.int32Value) { continue }
                guard FileSafety.isSafe(mainPath),
                      let attributes = try? manager.attributesOfItem(atPath: mainPath),
                      let modified = attributes[.modificationDate] as? Date,
                      query.includes(modified)
                else { continue }
                var paths: [String] = []
                var bytes: Int64 = 0
                var valid = true
                for name in names.sorted() {
                    let path = chats + "/" + name
                    guard let size = FileSafety.bytes(at: path) else {
                        valid = false
                        break
                    }
                    paths.append(path)
                    bytes += size
                }
                guard valid else { continue }
                records.append(SessionRecord(
                    id: id,
                    title: id,
                    modifiedAt: modified,
                    sourcePath: mainPath,
                    filePaths: paths,
                    sizeBytes: bytes
                ))
            }
        }
        return records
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
