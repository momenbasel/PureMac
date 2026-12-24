import Darwin
import Foundation

public struct CommandResult {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data

    public init(status: Int32, stdout: Data, stderr: Data) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

protocol CommandRunning {
    func run(executable: String, arguments: [String]) throws -> CommandResult
}

enum CommandRunnerError: LocalizedError {
    case launch(String)
    case timeout(String)

    var errorDescription: String? {
        switch self {
        case .launch(let message), .timeout(let message): message
        }
    }
}

struct ProcessCommandRunner: CommandRunning {
    let timeout: TimeInterval

    init(timeout: TimeInterval = 60) {
        self.timeout = timeout
    }

    func run(executable: String, arguments: [String]) throws -> CommandResult {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory
            .appendingPathComponent("session-command-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? manager.removeItem(at: directory) }

        let outputURL = directory.appendingPathComponent("stdout")
        let errorURL = directory.appendingPathComponent("stderr")
        guard manager.createFile(atPath: outputURL.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              manager.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CommandRunnerError.launch("Could not prepare private command output files")
        }
        let stdout = try FileHandle(forWritingTo: outputURL)
        defer { try? stdout.close() }
        let stderr = try FileHandle(forWritingTo: errorURL)
        defer { try? stderr.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // Files avoid waiting for EOF on pipes inherited by a subprocess.
        process.standardOutput = stdout
        process.standardError = stderr
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        do {
            try process.run()
        } catch {
            throw CommandRunnerError.launch("\(executable): \(error.localizedDescription)")
        }

        if terminated.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            if terminated.wait(timeout: .now() + 1) == .timedOut {
                if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
                _ = terminated.wait(timeout: .now() + 1)
            }
            throw CommandRunnerError.timeout("\(executable) timed out after \(Int(timeout)) seconds")
        }
        return CommandResult(
            status: process.terminationStatus,
            stdout: try Data(contentsOf: outputURL),
            stderr: try Data(contentsOf: errorURL)
        )
    }
}
