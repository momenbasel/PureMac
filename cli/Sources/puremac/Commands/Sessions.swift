import ArgumentParser
import ArchivedSessions
import Foundation

struct Sessions: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List or prune local AI chat sessions with explicit archive and age checks.",
        discussion: """
        Archived sessions older than two days are listed by default. Qwen and Gemini require --include-unarchived. Antigravity can be previewed with that flag but cannot be pruned. Codex is excluded because its provider deletion API can affect more than local archived records.
        Interactive review starts with every harness unselected and requires a separate confirmation. Noninteractive deletion requires --force. --dry-run and --json never delete, including when combined with --force.
        """
    )

    @Option(name: .customLong("older-than"), help: "Minimum session age in days (0...3650). Default: 2.")
    var olderThan = 2

    @Flag(name: .long, help: "Include age-matched Qwen/Gemini chats and a read-only Antigravity preview.")
    var includeUnarchived = false

    @Flag(name: .long, help: "Prune all reviewed harness groups without selection or confirmation.")
    var force = false

    @Flag(name: .customLong("dry-run"), help: "List matching sessions without deleting.")
    var dryRun = false

    @Flag(name: .long, help: "Emit machine-readable JSON and never delete.")
    var json = false

    @Flag(name: .long, help: "Use the numbered line-based review instead of the fullscreen interface.")
    var plain = false

    func validate() throws {
        guard (0...3650).contains(olderThan) else {
            throw ValidationError("--older-than must be a whole number from 0 to 3650.")
        }
    }

    func run() throws {
        try run(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }

    func run(homeDirectory: URL, now: Date = Date()) throws {
        let mode = SessionCommandPolicy.mode(
            force: force, dryRun: dryRun, json: json, plain: plain
        )
        guard mode != .unavailable else {
            throw ValidationError("Interactive review requires a terminal. Use --force to prune, or --dry-run/--json for a read-only report.")
        }
        let query = SessionCommandPolicy.query(
            homeDirectory: homeDirectory,
            now: now,
            olderThan: olderThan,
            includeUnarchived: includeUnarchived
        )
        let scan = SessionCatalog.scanReport(query)
        let groups = scan.groups
        if json {
            try printJSON(scan: scan)
            if !scan.failures.isEmpty { throw ExitCode.failure }
            return
        }
        for failure in scan.failures {
            Term.err(Term.red("\(failure.harness.displayName): scan failed: \(failure.error)"))
        }
        if dryRun {
            if SessionCommandPolicy.hasCandidates(groups) {
                let categories = Self.categories(groups, selected: true)
                Render.scanResults(categories)
                Render.selectionLine(categories)
            } else if scan.failures.isEmpty {
                print(Term.green("No matching local AI sessions found."))
            }
            print(Term.dim("Dry run. Nothing removed."))
            if !scan.failures.isEmpty { throw ExitCode.failure }
            return
        }
        guard scan.failures.isEmpty else { throw ExitCode.failure }
        let readOnly = groups.filter { !$0.harness.supportsPruning }
        for group in readOnly {
            print(Term.dim("\(group.harness.displayName): \(group.sessions.count) sessions are read-only; cleanup cannot be limited to the reviewed records."))
        }
        if mode == .forced && !readOnly.isEmpty { throw ExitCode.failure }
        let candidates = groups.filter { $0.harness.supportsPruning }
        guard SessionCommandPolicy.hasCandidates(candidates) else {
            print(Term.green("No local AI sessions eligible for cleanup."))
            return
        }

        let reviewed: [SessionGroup]
        switch mode {
        case .forced:
            reviewed = candidates
            Render.scanResults(Self.categories(candidates, selected: true))
        case .fullscreen, .plain:
            let categories = Self.categories(candidates, selected: false)
            let selected: [CategoryScan]?
            if mode == .plain {
                selected = try PlainSelectionReview.select(categories, title: "Choose AI session groups to prune")
            } else {
                selected = try InteractiveReview.select(categories, title: "Choose AI session groups to prune")
            }
            guard let selected else {
                print(Term.dim("Cancelled. Nothing removed."))
                return
            }
            let paths = Set(selected.flatMap(\.selectedItems).map(\.path))
            reviewed = candidates.filter { paths.contains($0.sourcePath) }
        case .reportOnly, .unavailable:
            return
        }
        guard !reviewed.isEmpty else {
            print(Term.dim("No session groups selected. Nothing removed."))
            return
        }
        if mode != .forced {
            print(Term.dim("Only matching session records are removed; database files and harness roots stay in place."))
            Render.deletionReview(Self.categories(reviewed, selected: true))
            let count = reviewed.reduce(0) { $0 + $1.sessions.count }
            guard Term.confirm("Prune \(count) sessions across \(reviewed.count) harness groups?", default: false) else {
                print(Term.dim("Cancelled. Nothing removed."))
                return
            }
        }

        var results: [SessionPruneResult] = []
        for group in reviewed {
            let result: SessionPruneResult
            do {
                result = try SessionCleaner.prune(group: group, query: query, trash: false)
            } catch {
                result = SessionPruneResult(
                    attempted: group.sessions.count,
                    deleted: 0,
                    failed: [SessionPruneFailure(sessionID: group.harness.rawValue, error: error.localizedDescription)],
                    remaining: group.sessions.count
                )
            }
            results.append(result)
            print("\(group.harness.displayName): deleted \(result.deleted)/\(result.attempted); remaining \(result.remaining)")
            for failure in result.failed {
                Term.err(Term.red("  \(failure.sessionID): \(failure.error)"))
            }
        }
        try throwIfFailed(SessionCommandPolicy.exitCode(for: results))
    }

    private func throwIfFailed(_ code: ExitCode) throws {
        if code == .failure { throw ExitCode.failure }
    }

    private func printJSON(scan: SessionScanReport) throws {
        struct Report: Encodable {
            let olderThanDays: Int
            let includeUnarchived: Bool
            let totalSessions: Int
            let groups: [SessionGroup]
            let failures: [SessionScanFailure]
            let readOnlyHarnesses: [SessionHarness]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let report = Report(
            olderThanDays: olderThan,
            includeUnarchived: includeUnarchived,
            totalSessions: scan.groups.reduce(0) { $0 + $1.sessions.count },
            groups: scan.groups,
            failures: scan.failures,
            readOnlyHarnesses: scan.groups.filter { !$0.harness.supportsPruning }.map(\.harness)
        )
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
    }

    private static func categories(_ groups: [SessionGroup], selected: Bool) -> [CategoryScan] {
        groups.map { group in
            let item = ScanItem(
                path: group.sourcePath,
                sizeBytes: group.totalBytes,
                modified: group.sessions.compactMap(\.modifiedAt).max(),
                selected: selected,
                note: "\(group.sessions.count) matching sessions; " + (group.harness.supportsPruning
                    ? "harness roots stay protected; database space recovery is unknown"
                    : "read-only provider preview; cleanup unavailable")
            )
            return CategoryScan(
                id: group.harness.rawValue,
                title: "AI Sessions",
                groups: [ToolGroup(tool: group.harness.displayName, items: [item])]
            )
        }
    }
}

enum SessionCommandPolicy {
    static func query(
        homeDirectory: URL,
        now: Date = Date(),
        olderThan: Int,
        includeUnarchived: Bool
    ) -> SessionQuery {
        SessionQuery(
            homeDirectory: homeDirectory,
            now: now,
            olderThanDays: olderThan,
            includeUnarchived: includeUnarchived
        )
    }

    static func mode(
        force: Bool,
        dryRun: Bool,
        json: Bool,
        plain: Bool,
        terminalSupported: Bool = TerminalSession.isSupported,
        inputIsTTY: Bool = isatty(fileno(stdin)) == 1 && isatty(fileno(stdout)) == 1
    ) -> CleanupCommandMode {
        CleanupCommandPolicy.mode(
            force: force, dryRun: dryRun, json: json, plain: plain,
            terminalSupported: terminalSupported, inputIsTTY: inputIsTTY
        )
    }

    static func hasCandidates(_ groups: [SessionGroup]) -> Bool {
        groups.contains { !$0.sessions.isEmpty }
    }

    static func exitCode(for results: [SessionPruneResult]) -> ExitCode {
        results.contains { !$0.failed.isEmpty } ? .failure : .success
    }
}
