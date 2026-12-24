import Foundation

protocol CodexTransporting: AnyObject {
    func request(method: String, parameters: [String: Any]) throws -> [String: Any]
    func notify(method: String, parameters: [String: Any]) throws
    func close()
}

enum CodexAppServerError: LocalizedError {
    case unavailable
    case server(String)
    case malformed
    case timeout

    var errorDescription: String? {
        switch self {
        case .unavailable: "Codex CLI was not found"
        case .server(let message): message
        case .malformed: "Codex app-server returned an invalid response"
        case .timeout: "Codex app-server request timed out"
        }
    }
}

enum CodexAppServer {
    static func connect(binary: String) throws -> CodexTransporting {
        try ProcessCodexTransport(binary: binary)
    }

    static func listArchived(transport: CodexTransporting, query: SessionQuery) throws -> [SessionRecord] {
        _ = try response(try transport.request(method: "initialize", parameters: [
            "clientInfo": ["name": "puremac", "version": "1.0"],
        ]))
        try transport.notify(method: "initialized", parameters: [:])
        var cursor: String?
        var records: [String: SessionRecord] = [:]
        repeat {
            var parameters: [String: Any] = [
                "archived": true,
                "limit": 200,
                "sourceKinds": ["cli", "vscode", "exec", "appServer"],
            ]
            if let cursor { parameters["cursor"] = cursor }
            let result = try response(try transport.request(method: "thread/list", parameters: parameters))
            guard let data = result["data"] as? [[String: Any]] else { throw CodexAppServerError.malformed }
            for thread in data {
                guard let id = thread["id"] as? String,
                      let modified = sessionDate(thread["updatedAt"] ?? thread["createdAt"]),
                      query.includes(modified)
                else { continue }
                let preview = (thread["preview"] as? String ?? "").prefix(80)
                records[id] = SessionRecord(
                    id: id,
                    title: thread["name"] as? String ?? String(preview),
                    modifiedAt: modified,
                    sourcePath: SessionCatalog.root(.codex, query: query)
                )
            }
            cursor = result["nextCursor"] as? String
        } while cursor != nil
        return Array(records.values)
    }

    static func deleteArchived(id: String, transport: CodexTransporting) throws {
        _ = try response(try transport.request(method: "initialize", parameters: [
            "clientInfo": ["name": "puremac", "version": "1.0"],
        ]))
        try transport.notify(method: "initialized", parameters: [:])
        do {
            try deletionResponse(try transport.request(method: "thread/delete", parameters: ["threadId": id]))
        } catch CodexAppServerError.server(let message) where message.localizedCaseInsensitiveContains("rollout") {
            try deletionResponse(try transport.request(method: "thread/delete", parameters: [
                "threadId": id, "missingRolloutRecovery": true,
            ]))
        }
    }

    static func resolveBinary(
        homeDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationPath: String = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
        pathEntries: [String]? = nil
    ) -> String? {
        let manager = FileManager.default
        if let explicit = environment["CODEX_BIN"] {
            return manager.isExecutableFile(atPath: explicit) ? explicit : nil
        }
        if manager.isExecutableFile(atPath: applicationPath) { return applicationPath }
        let releases = homeDirectory.appendingPathComponent(".codex/packages/standalone/releases")
        if let versions = try? manager.contentsOfDirectory(atPath: releases.path).sorted(by: >) {
            for version in versions {
                let path = releases.appendingPathComponent("\(version)/bin/codex").path
                if manager.isExecutableFile(atPath: path) { return path }
            }
        }
        let entries = pathEntries ?? (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for entry in entries {
            let path = entry + "/codex"
            if manager.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    private static func deletionResponse(_ message: [String: Any]) throws {
        if let error = message["error"] as? [String: Any] {
            throw CodexAppServerError.server(error["message"] as? String ?? "Codex app-server error")
        }
    }

    private static func response(_ message: [String: Any]) throws -> [String: Any] {
        if let error = message["error"] as? [String: Any] {
            throw CodexAppServerError.server(error["message"] as? String ?? "Codex app-server error")
        }
        guard let result = message["result"] as? [String: Any] else { throw CodexAppServerError.malformed }
        return result
    }
}

private final class ProcessCodexTransport: CodexTransporting {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private let changed = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var responses: [Int: [String: Any]] = [:]
    private var nextID = 1
    private var terminationError: String?

    init(binary: String) throws {
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["app-server"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.receive(handle.availableData)
        }
        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            self.lock.lock()
            self.terminationError = "Codex app-server exited with status \(process.terminationStatus)"
            self.lock.unlock()
            self.changed.signal()
        }
        try process.run()
    }

    func request(method: String, parameters: [String: Any]) throws -> [String: Any] {
        lock.lock()
        let id = nextID
        nextID += 1
        lock.unlock()
        try send([
            "jsonrpc": "2.0", "id": id, "method": method, "params": parameters,
        ])
        let deadline = Date().addingTimeInterval(60)
        while true {
            lock.lock()
            if let response = responses.removeValue(forKey: id) {
                lock.unlock()
                return response
            }
            let failure = terminationError
            lock.unlock()
            if let failure { throw CodexAppServerError.server(failure) }
            if changed.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .timedOut {
                throw CodexAppServerError.timeout
            }
        }
    }

    func notify(method: String, parameters: [String: Any]) throws {
        try send(["jsonrpc": "2.0", "method": method, "params": parameters])
    }

    func close() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        output.fileHandleForReading.readabilityHandler = nil
    }

    private func send(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object) + Data([0x0A])
        do {
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch {
            throw CodexAppServerError.server(error.localizedDescription)
        }
    }

    private func receive(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.prefix(upTo: newline)
            buffer.removeSubrange(...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = object["id"] as? Int
            else { continue }
            responses[id] = object
        }
        lock.unlock()
        changed.signal()
    }
}
