import XCTest
@testable import PureMac

final class NodeCachePathTests: XCTestCase {
    func testApprovedManagerRootsRemainNarrow() {
        let home = "/Users/example"

        XCTAssertEqual(
            ScanEngine.approvedNodeCacheRoots(for: .npm, home: home),
            ["/Users/example/.npm", "/Users/example/Library/Caches/npm"]
        )
        XCTAssertEqual(
            ScanEngine.approvedNodeCacheRoots(for: .yarn, home: home),
            ["/Users/example/Library/Caches/Yarn", "/Users/example/.cache/yarn"]
        )
        XCTAssertEqual(
            ScanEngine.approvedNodeCacheRoots(for: .pnpm, home: home),
            [
                "/Users/example/Library/pnpm/store",
                "/Users/example/.local/share/pnpm/store",
                "/Users/example/.pnpm-store",
                "/Users/example/.cache/pnpm",
            ]
        )
    }

    func testValidationAcceptsOnlyManagerRootOrDescendant() {
        let home = "/Users/example"

        XCTAssertEqual(
            ScanEngine.validatedNodeCachePath(
                "/Users/example/.npm/_cacache",
                manager: .npm,
                home: home
            ),
            "/Users/example/.npm/_cacache"
        )
        XCTAssertEqual(
            ScanEngine.validatedNodeCachePath(
                "/Users/example/Library/pnpm/store/v10",
                manager: .pnpm,
                home: home
            ),
            "/Users/example/Library/pnpm/store/v10"
        )
        XCTAssertNil(
            ScanEngine.validatedNodeCachePath(
                "/Users/example/.npm",
                manager: .pnpm,
                home: home
            )
        )
    }

    func testValidationRejectsBroadParentsRelativePathsAndTraversal() {
        let home = "/Users/example"
        let rejected = [
            "/",
            home,
            "~/.npm",
            "/Users/example/Library/Application Support",
            "/Users/example/Library/Application Support/.cache",
            "/Users/example/.cache",
            "/Users/example/.npm/../../Library/Application Support",
            "/Users/example/.npm\n/Library",
        ]

        for candidate in rejected {
            XCTAssertNil(
                ScanEngine.validatedNodeCachePath(candidate, manager: .npm, home: home),
                candidate
            )
        }
    }

    func testValidationRejectsSymlinkEscapingApprovedRoot() throws {
        let fileManager = FileManager.default
        let base = fileManager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let homeURL = base.appendingPathComponent("home", isDirectory: true)
        let cacheURL = homeURL.appendingPathComponent(".npm", isDirectory: true)
        let outsideURL = base.appendingPathComponent("outside", isDirectory: true)
        let aliasURL = cacheURL.appendingPathComponent("redirect", isDirectory: true)
        try fileManager.createDirectory(at: cacheURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outsideURL, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: aliasURL, withDestinationURL: outsideURL)
        defer { try? fileManager.removeItem(at: base) }

        let home = homeURL.resolvingSymlinksInPath().path
        XCTAssertNil(
            ScanEngine.validatedNodeCachePath(
                aliasURL.path,
                manager: .npm,
                home: home
            )
        )
    }

    func testPruningKeepsCanonicalParentAndRemovesDuplicateDescendants() {
        let paths = [
            "/Users/example/.npm/_cacache",
            "/Users/example/Library/Caches/npm",
            "/Users/example/.npm",
            "/Users/example/.npm",
            "/Users/example/Library/Caches/npm/content-v2",
        ]

        XCTAssertEqual(
            ScanEngine.prunedNodeCachePaths(paths),
            ["/Users/example/.npm", "/Users/example/Library/Caches/npm"]
        )
    }

    // MARK: - Project artifacts (Rust targets, node_modules, project builds)

    private func makeHome() throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("puremac-projects-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.resolvingSymlinksInPath().path
    }

    private func makeDir(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    private func touch(_ path: String) throws {
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data()))
    }

    func testRustTargetRequiresManifestAndCargoMarker() throws {
        let home = try makeHome()
        let project = "\(home)/code/app"
        try makeDir("\(project)/target/debug")
        XCTAssertFalse(ScanEngine.isRustTargetDirectory("\(project)/target", home: home))

        try touch("\(project)/Cargo.toml")
        XCTAssertFalse(
            ScanEngine.isRustTargetDirectory("\(project)/target", home: home),
            "A target folder without cargo's marker files is not trusted"
        )

        try touch("\(project)/target/CACHEDIR.TAG")
        XCTAssertTrue(ScanEngine.isRustTargetDirectory("\(project)/target", home: home))
        XCTAssertFalse(ScanEngine.isRustTargetDirectory("\(project)/target/../target", home: home))
        XCTAssertFalse(ScanEngine.isRustTargetDirectory("\(project)/target", home: "\(home)/other"))
    }

    func testRustTargetRejectsLibraryHiddenAndSymlinkedFolders() throws {
        let home = try makeHome()
        for project in ["\(home)/Library/app", "\(home)/.hidden/app"] {
            try makeDir("\(project)/target")
            try touch("\(project)/Cargo.toml")
            try touch("\(project)/target/CACHEDIR.TAG")
            XCTAssertFalse(ScanEngine.isRustTargetDirectory("\(project)/target", home: home), project)
        }

        let real = "\(home)/code/real"
        try makeDir("\(real)/target")
        try touch("\(real)/target/CACHEDIR.TAG")
        let linked = "\(home)/code/linked"
        try makeDir(linked)
        try touch("\(linked)/Cargo.toml")
        try FileManager.default.createSymbolicLink(atPath: "\(linked)/target", withDestinationPath: "\(real)/target")
        XCTAssertFalse(ScanEngine.isRustTargetDirectory("\(linked)/target", home: home))
    }

    func testNodeModulesRequiresPackageJsonAndTopLevelPlacement() throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        try makeDir("\(project)/node_modules/dep/node_modules")
        XCTAssertFalse(ScanEngine.isNodeModulesDirectory("\(project)/node_modules", home: home))

        try touch("\(project)/package.json")
        try touch("\(project)/node_modules/dep/package.json")
        XCTAssertTrue(ScanEngine.isNodeModulesDirectory("\(project)/node_modules", home: home))
        XCTAssertFalse(
            ScanEngine.isNodeModulesDirectory("\(project)/node_modules/dep/node_modules", home: home),
            "Nested dependency trees are cleaned through their outermost node_modules"
        )
        XCTAssertFalse(ScanEngine.isNodeModulesDirectory(project, home: home))
        XCTAssertFalse(ScanEngine.isNodeModulesDirectory("\(home)/node_modules", home: home))
    }

    private func write(_ path: String, bytes: Int = 64 * 1024) throws {
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data(repeating: 0x61, count: bytes)))
    }

    private func setDate(_ date: Date, _ path: String) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }

    private func findGit() throws -> String {
        let paths = [
            "/Library/Developer/CommandLineTools/usr/bin/git",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
        ]
        guard let git = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw XCTSkip("git is not installed")
        }
        return git
    }

    private func git(_ project: String, _ arguments: String...) throws {
        let status = SimulatorRuntimeSupport.runStatus(try findGit(), ["-C", project] + arguments)
        XCTAssertEqual(status, 0, arguments.joined(separator: " "))
    }

    private func makeRepo(_ project: String, ignoring folders: [String]) throws {
        try makeDir(project)
        try git(project, "init", "-q")
        // The developer's own global ignore file must not decide the result.
        try git(project, "config", "core.excludesfile", "/dev/null")
        try folders.map { "\($0)/\n" }.joined()
            .write(toFile: "\(project)/.gitignore", atomically: true, encoding: .utf8)
    }

    private func makeFolder(_ path: String) throws {
        try makeDir(path)
        try write("\(path)/output")
    }

    private func projectBuilds(_ home: String) async -> [CleanableItem] {
        await ScanEngine(homeDirectory: URL(fileURLWithPath: home)).scanCategory(.projectBuilds).items
    }

    private func buildItem(_ path: String) -> CleanableItem {
        CleanableItem(name: "fixture", path: path, size: 10, category: .projectBuilds,
                      isSelected: true, lastModified: nil)
    }

    func testHiddenBuildFoldersAreListedBesideTheirManifestWithoutGit() async throws {
        let home = try makeHome()
        let table: [(tool: String, manifest: String, folder: String)] = [
            ("Flutter", "pubspec.yaml", ".dart_tool"),
            ("Gradle", "build.gradle", ".gradle"),
            ("Gradle", "build.gradle.kts", ".cxx"),
            ("SwiftPM", "Package.swift", ".build"),
            ("Python", "pyproject.toml", ".mypy_cache"),
            ("Python", "setup.py", ".ruff_cache"),
            ("Python", "setup.cfg", ".pytest_cache"),
            ("Python", "tox.ini", ".tox"),
            ("Next.js", "package.json", ".next"),
            ("Nuxt", "package.json", ".nuxt"),
            ("Nuxt", "package.json", ".output"),
            ("SvelteKit", "package.json", ".svelte-kit"),
            ("Angular", "package.json", ".angular"),
            ("Astro", "package.json", ".astro"),
            ("Docusaurus", "package.json", ".docusaurus"),
            ("Turborepo", "package.json", ".turbo"),
            ("Parcel", "package.json", ".parcel-cache"),
        ]
        var expected: [String: String] = [:]
        for (index, row) in table.enumerated() {
            let project = "\(home)/code/p\(index)"
            try makeFolder("\(project)/\(row.folder)")
            try touch("\(project)/\(row.manifest)")
            expected["\(project)/\(row.folder)"] = "\(row.tool) · ~/code/p\(index)"
        }

        let items = await projectBuilds(home)

        XCTAssertEqual(Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0.name) }), expected)
        XCTAssertTrue(items.allSatisfy { !$0.isSelected && $0.selectOnlyByHand })
    }

    func testVisibleBuildFoldersAreListedOnlyWhenGitIgnoresThem() async throws {
        _ = try findGit()
        let home = try makeHome()
        let table: [(tool: String, manifest: String, folder: String)] = [
            ("Flutter", "pubspec.yaml", "build"),
            ("Gradle", "settings.gradle", "build"),
            ("Gradle", "settings.gradle.kts", "build"),
            ("Xcode", "App.xcodeproj", "build"),
            ("Xcode", "App.xcworkspace", "DerivedData"),
            ("Maven", "pom.xml", "target"),
            (".NET", "App.csproj", "bin"),
            (".NET", "App.fsproj", "obj"),
            (".NET", "App.vbproj", "bin"),
            ("CMake", "CMakeLists.txt", "build"),
            ("Elixir", "mix.exs", "_build"),
            ("Python", "requirements.txt", "build"),
            ("Python", "pyproject.toml", "dist"),
            ("Storybook", "package.json", "storybook-static"),
            ("JavaScript", "package.json", "dist"),
            ("JavaScript", "package.json", "build"),
            ("JavaScript", "package.json", "out"),
        ]
        var expected: [String: String] = [:]
        for (index, row) in table.enumerated() {
            for state in ["ignored", "unignored", "tracked", "norepo"] {
                let project = "\(home)/code/\(state)\(index)"
                try makeFolder("\(project)/\(row.folder)")
                try touch("\(project)/\(row.manifest)")
                if state == "norepo" { continue }
                try makeRepo(project, ignoring: state == "unignored" ? [] : [row.folder])
                if state == "tracked" { try git(project, "add", "-f", "\(row.folder)/output") }
            }
            expected["\(home)/code/ignored\(index)/\(row.folder)"] = "\(row.tool) · ~/code/ignored\(index)"
        }

        let items = await projectBuilds(home)

        XCTAssertEqual(Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0.name) }), expected)
    }

    func testVisibleBuildIsNotListedWhenGitIgnoresTheWholeProject() async throws {
        let home = try makeHome()
        try makeRepo(home, ignoring: [])
        try "*\n".write(toFile: "\(home)/.gitignore", atomically: true, encoding: .utf8)
        try makeFolder("\(home)/code/web/build")
        try touch("\(home)/code/web/package.json")

        let items = await projectBuilds(home)

        XCTAssertEqual(items, [])
    }

    func testScanNeverRunsAProgramNamedByARepository() async throws {
        let home = try makeHome()
        let marker = "\(home)/program-ran"
        let fetching = "\(home)/code/fetching"
        try makeRepo(fetching, ignoring: [])
        try FileManager.default.removeItem(atPath: "\(fetching)/.gitignore")
        // Git needs the missing .gitignore object, and the remote is a command.
        try git(fetching, "update-index", "--add", "--cacheinfo",
                "100644,1111111111111111111111111111111111111111,.gitignore")
        try git(fetching, "update-index", "--skip-worktree", ".gitignore")
        for (key, value) in [
            ("core.repositoryformatversion", "1"), ("extensions.partialClone", "origin"),
            ("remote.origin.promisor", "true"), ("remote.origin.url", "ext::sh -c touch% \(marker)"),
            ("protocol.ext.allow", "always"),
        ] { try git(fetching, "config", key, value) }
        let monitored = "\(home)/code/monitored"
        try makeRepo(monitored, ignoring: ["build"])
        try git(monitored, "config", "core.fsmonitor", "touch \(marker); false")
        for project in [fetching, monitored] {
            try makeFolder("\(project)/build")
            try touch("\(project)/package.json")
        }

        let items = await projectBuilds(home)

        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        XCTAssertEqual(items.map(\.path), ["\(monitored)/build"])
    }

    func testFirstRuleWinsAndEachFolderGivesOneRow() async throws {
        let home = try makeHome()
        let app = "\(home)/code/app"
        let android = "\(home)/code/android"
        try makeRepo(app, ignoring: ["build"])
        try makeFolder("\(app)/build")
        try touch("\(app)/package.json")
        try touch("\(app)/pubspec.yaml")
        try makeFolder("\(android)/.gradle")
        try touch("\(android)/build.gradle")
        try touch("\(android)/settings.gradle")

        let items = await projectBuilds(home)

        XCTAssertEqual(items.map(\.name).sorted(), ["Flutter · ~/code/app", "Gradle · ~/code/android"])
    }

    func testListedFolderIsNotSearchedButSourceFolderIs() async throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        try makeRepo(project, ignoring: ["dist"])
        try touch("\(project)/package.json")
        try makeFolder("\(project)/dist/build")
        try touch("\(project)/dist/package.json")
        try makeFolder("\(project)/build/tool/.next")
        try touch("\(project)/build/tool/package.json")
        try git(project, "add", "-f", "build/tool/package.json")

        let items = await projectBuilds(home)

        XCTAssertEqual(items.map(\.path).sorted(), ["\(project)/build/tool/.next", "\(project)/dist"])
    }

    func testStateAndDependencyFoldersAreNeverListed() async throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        let folders = [".vercel", ".wrangler", ".venv", "Pods", "vendor"]
        try makeRepo(project, ignoring: folders)
        try touch("\(project)/package.json")
        try touch("\(project)/pyproject.toml")
        for folder in folders { try makeFolder("\(project)/\(folder)") }

        let items = await projectBuilds(home)

        XCTAssertEqual(items, [])
    }

    func testProjectBuildRequiresManifestAndProjectPlacement() throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        try makeDir("\(project)/.next")
        XCTAssertNil(ProjectArtifacts.tool(forFolder: "\(project)/.next", home: home))
        try touch("\(project)/package.json")
        XCTAssertEqual(ProjectArtifacts.tool(forFolder: "\(project)/.next", home: home), "Next.js")

        for rejected in [home, "\(home)/Library/app", "\(home)/.hidden/app", "\(project)/node_modules/dep"] {
            try makeDir("\(rejected)/.next")
            try touch("\(rejected)/package.json")
            XCTAssertNil(ProjectArtifacts.tool(forFolder: "\(rejected)/.next", home: home), rejected)
        }

        let linked = "\(home)/code/linked"
        try makeDir(linked)
        try touch("\(linked)/package.json")
        try FileManager.default.createSymbolicLink(atPath: "\(linked)/.next", withDestinationPath: "\(project)/.next")
        XCTAssertNil(ProjectArtifacts.tool(forFolder: "\(linked)/.next", home: home))
    }

    func testScanListsProjectBuildsApartFromNodeModules() async throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        let app = "\(home)/code/mono/apps/web"
        try makeDir("\(project)/.next/server")
        try makeDir("\(project)/node_modules/dep")
        try makeDir("\(app)/.next")
        try touch("\(project)/package.json")
        try touch("\(app)/package.json")
        try write("\(project)/.next/server/page.js", bytes: 128 * 1024)
        try write("\(project)/node_modules/dep/index.js")
        try write("\(app)/.next/build.js")

        let engine = ScanEngine(homeDirectory: URL(fileURLWithPath: home))
        let builds = await engine.scanCategory(.projectBuilds)
        let node = await engine.scanCategory(.nodeModules)

        XCTAssertEqual(builds.items.map(\.path), ["\(project)/.next", "\(app)/.next"])
        XCTAssertEqual(node.items.map(\.path), ["\(project)/node_modules"])
    }

    func testProjectBuildIsDatedByItsNewestBuildFile() async throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        let next = "\(project)/.next"
        try makeDir("\(next)/dev")
        try touch("\(project)/package.json")
        try write("\(next)/BUILD_ID")
        try write("\(next)/dev/trace")
        try write("\(next)/.DS_Store")
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        let lastRun = Date(timeIntervalSince1970: 1_700_000_000)
        try setDate(old, "\(next)/BUILD_ID")
        try setDate(lastRun, "\(next)/dev/trace")
        try setDate(Date(timeIntervalSince1970: 1_800_000_000), "\(next)/.DS_Store")
        try setDate(old, "\(next)/dev")
        try setDate(old, next)

        let items = await projectBuilds(home)

        XCTAssertEqual(items.first?.lastModified, lastRun)
    }

    func testReviewSaysTrashForVisibleFoldersAndDeleteForHiddenOnes() {
        XCTAssertEqual(CleanupOperation(buildItem("/Users/example/code/app/build")), .trash)
        XCTAssertEqual(CleanupOperation(buildItem("/Users/example/code/app/.next")), .delete)
    }

    func testCleaningDeletesOnlyTheHiddenBuild() async throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        try makeDir("\(project)/.next/cache")
        try makeDir("\(project)/node_modules/dep")
        try touch("\(project)/package.json")
        try touch("\(project)/page.tsx")

        let result = await CleaningEngine(homeDirectory: URL(fileURLWithPath: home))
            .cleanItems([buildItem("\(project)/.next")]) { _ in }

        XCTAssertEqual(result.itemsCleaned, 1, "\(result.errors)")
        XCTAssertEqual(result.receiptRows.map(\.disposition), [.removed])
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(project)/.next"))
        for kept in ["package.json", "page.tsx", "node_modules/dep"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: "\(project)/\(kept)"), kept)
        }
    }

    func testCleaningMovesAnIgnoredBuildToTheTrash() async throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        try makeRepo(project, ignoring: ["build"])
        try touch("\(project)/package.json")
        try makeFolder("\(project)/build")

        let result = await CleaningEngine(homeDirectory: URL(fileURLWithPath: home))
            .cleanItems([buildItem("\(project)/build")]) { _ in }
        defer { result.trashedPaths.forEach { try? FileManager.default.removeItem(atPath: $0) } }

        XCTAssertEqual(result.itemsCleaned, 1, "\(result.errors)")
        XCTAssertEqual(result.receiptRows.map(\.disposition), [.trashed])
        XCTAssertEqual(result.freedSpace, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(project)/build"))
        let trashed = try XCTUnwrap(result.trashedPaths.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashed + "/output"))
    }

    func testPutBackRestoresATrashedBuild() async throws {
        let home = try makeHome()
        let build = URL(fileURLWithPath: "\(home)/code/web/build")
        let trash = URL(fileURLWithPath: "\(home)/trash/build")
        try makeFolder(build.path)
        try makeDir("\(home)/trash")
        let moved = try TrackedTrashMove.capture(from: build) {
            try FileManager.default.moveItem(at: $0, to: trash)
            return trash
        }

        try await CleaningEngine(homeDirectory: URL(fileURLWithPath: home)).putBack(try XCTUnwrap(moved.recovery))

        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(build.path)/output"))
    }

    func testCleaningRefusesABuildThatBecameTrackedAfterTheScan() async throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        try makeRepo(project, ignoring: ["build"])
        try touch("\(project)/package.json")
        try makeFolder("\(project)/build")
        let items = await projectBuilds(home)
        XCTAssertEqual(items.map(\.path), ["\(project)/build"])
        try git(project, "add", "-f", "build/output")

        let result = await CleaningEngine(homeDirectory: URL(fileURLWithPath: home)).cleanItems(items) { _ in }

        XCTAssertEqual(result.itemsCleaned, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(project)/build/output"))
    }

    func testCleaningRefusesHiddenBuildWithoutManifest() async throws {
        let home = try makeHome()
        let folder = "\(home)/Documents/keep/.next"
        try makeDir(folder)

        let result = await CleaningEngine(homeDirectory: URL(fileURLWithPath: home))
            .cleanItems([buildItem(folder)]) { _ in }

        XCTAssertEqual(result.itemsCleaned, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder))
    }

    func testProjectDisplayNameIsRelativeToHome() {
        XCTAssertEqual(
            ScanEngine.projectDisplayName(forArtifactAt: "/Users/example/code/app/target", home: "/Users/example"),
            "~/code/app"
        )
    }

    func testNodeModulesScanFindsProjectsAndLeavesThemUnselected() async throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        try makeDir("\(project)/node_modules/.pnpm/dep")
        try touch("\(project)/package.json")
        XCTAssertTrue(FileManager.default.createFile(
            atPath: "\(project)/node_modules/.pnpm/dep/index.js",
            contents: Data(repeating: 0x61, count: 64 * 1024)
        ))

        let result = await ScanEngine(homeDirectory: URL(fileURLWithPath: home)).scanCategory(.nodeModules)

        XCTAssertEqual(result.items.map(\.path), ["\(project)/node_modules"])
        XCTAssertEqual(result.items.first?.name, "~/code/web")
        XCTAssertEqual(result.items.first?.isSelected, false)
        XCTAssertGreaterThan(result.totalSize, 1024, "Hidden .pnpm payload must count toward the size")
    }

    func testRustTargetsAndNodeModulesShareOneWalkPerScan() async throws {
        let home = try makeHome()
        let crate = "\(home)/code/crate"
        try makeDir("\(crate)/target/debug")
        try touch("\(crate)/Cargo.toml")
        try touch("\(crate)/target/CACHEDIR.TAG")
        XCTAssertTrue(FileManager.default.createFile(
            atPath: "\(crate)/target/debug/lib.rlib",
            contents: Data(repeating: 0x61, count: 64 * 1024)
        ))
        let web = "\(home)/code/web"
        try makeDir("\(web)/node_modules/dep")
        try touch("\(web)/package.json")
        XCTAssertTrue(FileManager.default.createFile(
            atPath: "\(web)/node_modules/dep/index.js",
            contents: Data(repeating: 0x61, count: 64 * 1024)
        ))

        let engine = ScanEngine(homeDirectory: URL(fileURLWithPath: home))
        let rust = await engine.scanCategory(.rustTargets)
        try FileManager.default.removeItem(atPath: "\(web)/package.json")
        let node = await engine.scanCategory(.nodeModules)

        XCTAssertEqual(rust.items.map(\.path), ["\(crate)/target"])
        XCTAssertEqual(node.items.map(\.path), ["\(web)/node_modules"])
        XCTAssertTrue((rust.items + node.items).allSatisfy(\.selectOnlyByHand))

        let rescan = await engine.scanCategory(.nodeModules)
        XCTAssertTrue(rescan.items.isEmpty)
    }

    func testCleaningRemovesValidatedNodeModules() async throws {
        let home = try makeHome()
        let project = "\(home)/code/web"
        try makeDir("\(project)/node_modules/dep")
        try touch("\(project)/package.json")
        let item = CleanableItem(
            name: "~/code/web",
            path: "\(project)/node_modules",
            size: 10,
            category: .nodeModules,
            isSelected: true,
            lastModified: nil
        )

        let result = await CleaningEngine(homeDirectory: URL(fileURLWithPath: home))
            .cleanItems([item]) { _ in }

        XCTAssertEqual(result.itemsCleaned, 1, "\(result.errors)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(project)/node_modules"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(project)/package.json"))
    }

    func testCleaningRefusesNodeModulesWithoutPackageJson() async throws {
        let home = try makeHome()
        let folder = "\(home)/Documents/keep/node_modules"
        try makeDir(folder)
        let item = CleanableItem(
            name: "keep",
            path: folder,
            size: 10,
            category: .nodeModules,
            isSelected: true,
            lastModified: nil
        )

        let result = await CleaningEngine(homeDirectory: URL(fileURLWithPath: home))
            .cleanItems([item]) { _ in }

        XCTAssertEqual(result.itemsCleaned, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder))
    }

    func testRustTargetIsCleanedWithCargo() async throws {
        let cargoPaths = [
            FileManager.default.homeDirectoryForCurrentUser.path + "/.cargo/bin/cargo",
            "/opt/homebrew/bin/cargo",
            "/usr/local/bin/cargo"
        ]
        guard let realCargo = cargoPaths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw XCTSkip("cargo is not installed")
        }
        let home = try makeHome()
        try makeDir("\(home)/.cargo/bin")
        let rustc = URL(fileURLWithPath: realCargo).deletingLastPathComponent().appendingPathComponent("rustc")
        guard FileManager.default.isExecutableFile(atPath: rustc.path) else { throw XCTSkip("rustc is not installed") }
        try FileManager.default.createSymbolicLink(atPath: "\(home)/.cargo/bin/cargo", withDestinationPath: realCargo)
        try FileManager.default.createSymbolicLink(atPath: "\(home)/.cargo/bin/rustc", withDestinationPath: rustc.path)
        // rustup resolves its toolchains through RUSTUP_HOME / CARGO_HOME,
        // which default to the fake home here; point them back at the real ones.
        let realHome = FileManager.default.homeDirectoryForCurrentUser.path
        setenv("RUSTUP_HOME", "\(realHome)/.rustup", 1)
        setenv("CARGO_HOME", "\(realHome)/.cargo", 1)
        addTeardownBlock {
            unsetenv("RUSTUP_HOME")
            unsetenv("CARGO_HOME")
        }

        let project = "\(home)/code/crate"
        try makeDir("\(project)/src")
        try Data("[package]\nname = \"crate\"\nversion = \"0.1.0\"\nedition = \"2021\"\n".utf8)
            .write(to: URL(fileURLWithPath: "\(project)/Cargo.toml"))
        try touch("\(project)/src/lib.rs")
        try makeDir("\(project)/target/debug")
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)
            .write(to: URL(fileURLWithPath: "\(project)/target/CACHEDIR.TAG"))
        let otherTarget = "\(home)/code/shared-target"
        try makeDir(otherTarget)
        try touch("\(otherTarget)/keep")
        try makeDir("\(project)/.cargo")
        try Data("[build]\ntarget-dir = \"\(otherTarget)\"\n".utf8)
            .write(to: URL(fileURLWithPath: "\(project)/.cargo/config.toml"))
        let item = CleanableItem(
            name: "~/code/crate",
            path: "\(project)/target",
            size: 42,
            category: .rustTargets,
            isSelected: true,
            lastModified: nil
        )

        let result = await CleaningEngine(homeDirectory: URL(fileURLWithPath: home))
            .cleanItems([item]) { _ in }

        XCTAssertEqual(result.itemsCleaned, 1, "\(result.errors)")
        XCTAssertEqual(result.freedSpace, 42)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(project)/target"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(project)/Cargo.toml"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(otherTarget)/keep"))
        XCTAssertEqual(result.receiptRows.map(\.disposition), [.completed])
    }
}
