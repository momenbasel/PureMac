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
            return home + "/.kimi-code"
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
