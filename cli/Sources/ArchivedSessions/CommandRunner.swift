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
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw CommandRunnerError.launch("\(executable): \(error.localizedDescription)")
        }

        let group = DispatchGroup()
        var output = Data()
        var errors = Data()
        group.enter()
        DispatchQueue.global().async {
            output = stdout.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            errors = stderr.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        if terminated.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            terminated.wait()
            group.wait()
            throw CommandRunnerError.timeout("\(executable) timed out after \(Int(timeout)) seconds")
        }
        group.wait()
        return CommandResult(status: process.terminationStatus, stdout: output, stderr: errors)
    }
}
