import Foundation

/// Parsing + selection policy for `xcrun simctl runtime`.
/// Kept free of Process I/O so unit tests can cover the scan/clean contract
/// without talking to CoreSimulator.
enum SimulatorRuntimeSupport {
    static let xcrunPath = "/usr/bin/xcrun"
    static let xcodeSelectPath = "/usr/bin/xcode-select"
    static let missingXcrunMessage =
        String(localized: "Xcode command-line tools not found — install Xcode or run xcode-select --install")

    struct RuntimeInfo: Equatable {
        let identifier: String
        let displayName: String
        let sizeBytes: Int64
        let deletable: Bool
        let lastUsedAt: Date?
    }

    /// True when an active developer directory is configured. `/usr/bin/xcrun`
    /// is a base-OS shim and exists even without developer tools; invoking it
    /// in that state can show Apple's command-line-tools installer dialog.
    static func isXcrunAvailable(
        statusRunner: (_ executablePath: String, _ arguments: [String]) -> Int32 = runStatus
    ) -> Bool {
        statusRunner(xcodeSelectPath, ["-p"]) == 0
    }

    /// Parse stdout from `xcrun simctl runtime list -j`.
    /// Returns nil when the payload is empty or not the expected dictionary.
    static func parseRuntimeListJSON(_ jsonText: String) -> [RuntimeInfo]? {
        let trimmed = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
        else {
            return nil
        }

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        var runtimes: [RuntimeInfo] = []
        for (key, info) in json {
            let identifier = (info["identifier"] as? String) ?? key
            let version = info["version"] as? String
            let build = info["build"] as? String
            let platform = platformName(from: info["platformIdentifier"] as? String)
            let sizeBytes = (info["sizeBytes"] as? NSNumber)?.int64Value ?? 0
            let deletable = info["deletable"] as? Bool ?? true
            let lastUsedAt: Date? = {
                guard let raw = info["lastUsedAt"] as? String else { return nil }
                return isoFormatter.date(from: raw)
            }()

            let displayName: String = {
                var parts: [String] = []
                if let platform { parts.append(platform) }
                if let version { parts.append(version) }
                let base = parts.isEmpty ? String(localized: "Simulator runtime") : parts.joined(separator: " ")
                if let build { return "\(base) (\(build))" }
                return base
            }()

            runtimes.append(RuntimeInfo(
                identifier: identifier,
                displayName: displayName,
                sizeBytes: sizeBytes,
                deletable: deletable,
                lastUsedAt: lastUsedAt
            ))
        }

        return runtimes.sorted {
            if $0.sizeBytes != $1.sizeBytes { return $0.sizeBytes > $1.sizeBytes }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    /// Build opt-in cleanable rows. Runtime downloads are recoverable only by
    /// downloading them again, so Smart Scan must never preselect them.
    static func makeCleanableItems(from runtimes: [RuntimeInfo]) -> [CleanableItem] {
        runtimes.compactMap { runtime in
            guard runtime.sizeBytes > 0 else { return nil }
            return CleanableItem(
                name: runtime.displayName,
                path: CleanableItem.simctlRuntimePathPrefix + runtime.identifier,
                size: runtime.sizeBytes,
                category: .xcodeJunk,
                isSelected: false,
                lastModified: runtime.lastUsedAt
            )
        }
    }

    static func platformName(from platformIdentifier: String?) -> String? {
        guard let platformIdentifier else { return nil }
        switch platformIdentifier {
        case "com.apple.platform.iphonesimulator": return "iOS"
        case "com.apple.platform.watchsimulator": return "watchOS"
        case "com.apple.platform.appletvsimulator": return "tvOS"
        case "com.apple.platform.xrsimulator": return "visionOS"
        default:
            if platformIdentifier.contains("iphone") { return "iOS" }
            if platformIdentifier.contains("watch") { return "watchOS" }
            if platformIdentifier.contains("tv") { return "tvOS" }
            if platformIdentifier.contains("xr") || platformIdentifier.contains("vision") {
                return "visionOS"
            }
            return nil
        }
    }

    /// Run `/usr/bin/xcrun` after an availability check. Returns status -1 and
    /// `missingXcrunMessage` when the binary is absent so callers can skip
    /// scan rows / surface a clean delete error.
    static func runXcrun(
        _ arguments: [String],
        availabilityCheck: () -> Bool = { isXcrunAvailable() }
    ) -> (status: Int32, stdout: String, stderr: String) {
        guard availabilityCheck() else {
            Logger.shared.log("No active developer directory reported by xcode-select", level: .warning)
            return (-1, "", missingXcrunMessage)
        }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: xcrunPath)
        task.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        task.standardOutput = stdoutPipe
        task.standardError = stderrPipe
        do {
            try task.run()
        } catch {
            Logger.shared.log(
                "xcrun \(arguments.joined(separator: " ")) failed to launch: \(error.localizedDescription)",
                level: .warning
            )
            return (-1, "", error.localizedDescription)
        }
        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (
            task.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }

    static func runStatus(_ executablePath: String, _ arguments: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executablePath)
        task.arguments = arguments
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus
        } catch {
            return -1
        }
    }
}

enum SimulatorResetSupport {
    struct DeviceList: Decodable {
        let devices: [String: [Device]]
    }

    struct Device: Decodable {
        let udid: String
        let name: String
        let state: String
        let isAvailable: Bool
        let dataPath: String?
        let dataPathSize: Int64?

        var id: UUID? { UUID(uuidString: udid) }
        var canReset: Bool { isAvailable && (state == "Shutdown" || state == "Booted") }
        var dataSize: Int64? {
            if let dataPathSize, dataPathSize >= 0 { return dataPathSize }
            // Some Xcode versions omit the size, including immediately after erase.
            guard let dataPath, dataPath.hasPrefix("/"), let id else { return nil }
            let url = URL(fileURLWithPath: dataPath)
            guard url.lastPathComponent == "data",
                  UUID(uuidString: url.deletingLastPathComponent().lastPathComponent) == id else { return nil }
            return FileSizeCalculator.removalSize(of: url)
        }
    }

    typealias Runner = (_ arguments: [String], _ timeout: TimeInterval) async throws -> BrewProcessOutput

    static func runSimctl(_ arguments: [String], _ timeout: TimeInterval) async throws -> BrewProcessOutput {
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "SDKROOT")
        return try await BrewProcessRunner.run(
            executableURL: URL(fileURLWithPath: SimulatorRuntimeSupport.xcrunPath),
            arguments: ["simctl"] + arguments,
            timeout: timeout,
            environment: environment
        )
    }

    static func listDevices(run: Runner = runSimctl) async throws -> DeviceList {
        let output = try await run(["list", "devices", "available", "-j"], 20)
        guard output.status == 0 else { throw await commandError("list devices", output: output) }
        return try JSONDecoder().decode(DeviceList.self, from: output.stdout)
    }

    static func makeCleanableItems(from list: DeviceList) -> [CleanableItem] {
        list.devices.flatMap { runtime, devices -> [CleanableItem] in
            let prefix = "com.apple.CoreSimulator.SimRuntime."
            let displayRuntime = runtime.hasPrefix(prefix)
                ? runtime.dropFirst(prefix.count).split(separator: "-", maxSplits: 1)
                    .map { $0.replacingOccurrences(of: "-", with: ".") }.joined(separator: " ")
                : runtime
            return devices.compactMap { device in
                guard device.canReset, let id = device.id else { return nil }
                return CleanableItem(
                    name: device.state == "Booted"
                        ? String(localized: "Reset \(device.name) (\(displayRuntime), running)")
                        : String(localized: "Reset \(device.name) (\(displayRuntime))"),
                    path: CleanableItem.simctlResetPathPrefix + id.uuidString,
                    size: device.dataSize ?? 0,
                    category: .xcodeJunk,
                    isSelected: false,
                    lastModified: nil,
                    selectOnlyByHand: true
                )
            }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func erase(id: UUID, run: Runner = runSimctl) async throws -> Int64 {
        var device = try await resetTarget(id: id, run: run)
        if device.state == "Booted" {
            try Task.checkCancellation()
            let shutdown = try await run(["shutdown", id.uuidString], 60)
            guard shutdown.status == 0 else { throw await commandError("shutdown \(id)", output: shutdown) }
            device = try await resetTarget(id: id, run: run)
        }
        guard device.state == "Shutdown" else { throw ResetError.notShutDown }
        let sizeBefore = device.dataSize
        try Task.checkCancellation()
        let output = try await run(["erase", id.uuidString], 120)
        guard output.status == 0 else { throw await commandError("erase \(id)", output: output) }

        // simctl doesn't report reclaimed bytes. Only credit the observed
        // reduction in device data; the installed runtime isn't touched.
        guard let sizeBefore,
              let after = try? await listDevices(run: run),
              let sizeAfter = after.devices.values.joined().first(where: { $0.id == id })?.dataSize else { return 0 }
        return max(0, sizeBefore - sizeAfter)
    }

    private static func resetTarget(id: UUID, run: Runner) async throws -> Device {
        let list = try await listDevices(run: run)
        guard let device = list.devices.values.joined().first(where: { $0.id == id }), device.canReset else {
            throw ResetError.unavailable
        }
        return device
    }

    private enum ResetError: LocalizedError {
        case notShutDown, unavailable, commandFailed

        var errorDescription: String? {
            switch self {
            case .notShutDown:
                return String(localized: "The simulator did not shut down. Its contents were not erased.")
            case .unavailable:
                return String(localized: "The simulator is unavailable or changing state. Scan again before resetting it.")
            case .commandFailed:
                return String(localized: "Simulator command failed. Open Xcode to check the simulator, then try again.")
            }
        }
    }

    @MainActor private static func commandError(_ command: String, output: BrewProcessOutput) -> Error {
        let detail = String(decoding: output.stderr.isEmpty ? output.stdout : output.stderr, as: UTF8.self)
        Logger.shared.log("simctl \(command) exited \(output.status): \(detail)", level: .warning)
        return ResetError.commandFailed
    }
}
