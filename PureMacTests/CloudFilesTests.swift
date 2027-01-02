import XCTest
@testable import PureMac

final class CloudFilesTests: XCTestCase {
    private static let settings = [
        "settings.cleaning.largeFileThreshold", "settings.cleaning.measureDiskUsage",
        "settings.cleaning.largeFileExcludedFolders", CleanupExclusions.defaultsKey
    ]

    private let files = FileManager.default
    private var home: URL!
    private var documents: URL!
    private var savedSettings: [String: Any] = [:]

    override func setUpWithError() throws {
        try super.setUpWithError()
        for key in Self.settings {
            savedSettings[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        UserDefaults.standard.set(1, forKey: "settings.cleaning.largeFileThreshold")
        home = files.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/PureMacTests-\(UUID().uuidString)")
        documents = home.appendingPathComponent("Documents")
        try files.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? files.removeItem(at: home)
        for key in Self.settings {
            UserDefaults.standard.removeObject(forKey: key)
            if let saved = savedSettings[key] { UserDefaults.standard.set(saved, forKey: key) }
        }
        try super.tearDownWithError()
    }

    // MARK: - Scan

    /// A sparse file has the same shape as a file kept only in iCloud: a full
    /// size, and no space taken on disk.
    func testScanMeasuresDiskUsageByDefault() async throws {
        let onDisk = try makeFile("on-disk.bin")
        try makeSparseFile("no-blocks.bin", size: 64 << 20)

        let result = await ScanEngine(homeDirectory: home).scanCategory(.largeFiles)

        XCTAssertEqual(result.items.map(\.name), ["on-disk.bin"])
        XCTAssertEqual(result.totalSize, FileAllocation(at: onDisk)?.bytes)
    }

    func testScanListsFullSizesWhenDiskUsageIsOff() async throws {
        UserDefaults.standard.set(false, forKey: "settings.cleaning.measureDiskUsage")
        try makeFile("on-disk.bin")
        try makeSparseFile("no-blocks.bin", size: 64 << 20)

        let result = await ScanEngine(homeDirectory: home).scanCategory(.largeFiles)

        XCTAssertEqual(result.items.map(\.name), ["no-blocks.bin", "on-disk.bin"])
        XCTAssertEqual(result.items.first?.size, 64 << 20)
    }

    func testScanRecordsWhereEachFileIsStoredAndLeavesOutUnknownFiles() async throws {
        for name in ["local.bin", "downloaded.bin", "unknown.bin"] { try makeFile(name) }
        let states: [String: FileStorage] = ["local.bin": .local, "downloaded.bin": .downloaded]
        let cloud = CloudFiles(storage: { states[$0.lastPathComponent] }, removeDownload: { _ in .init(freed: 0) })

        let result = await ScanEngine(homeDirectory: home, cloudFiles: cloud).scanCategory(.largeFiles)

        XCTAssertEqual(Dictionary(uniqueKeysWithValues: result.items.map { ($0.name, $0.storage) }), states)
    }

    func testFileOutsideICloudIsLocal() throws {
        XCTAssertEqual(CloudFiles.live.storage(try makeFile("plain.bin")), .local)
        XCTAssertNil(CloudFiles.live.storage(documents.appendingPathComponent("missing.bin")))
    }

    func testStorageDistinguishesFailedReadsFromMissingICloudKeys() throws {
        let file = try makeFile("plain.bin")
        XCTAssertNil(CloudFiles.storage(of: file) { _, _ in throw CocoaError(.fileReadUnknown) })
        XCTAssertEqual(CloudFiles.storage(of: file) { _, _ in URLResourceValues() }, .local)
    }

    func testMissingICloudAnswerIsLocalOnlyOutsideSyncedFolders() {
        let iCloud = "com.apple.CloudDocs.iCloudDriveFileProvider/1234"
        XCTAssertEqual(CloudFiles.storage(isUbiquitous: nil, syncProvider: nil), .local)
        XCTAssertNil(CloudFiles.storage(isUbiquitous: nil, syncProvider: iCloud))
        XCTAssertEqual(CloudFiles.storage(isUbiquitous: false, syncProvider: iCloud), .local)
        XCTAssertEqual(CloudFiles.storage(isUbiquitous: true, syncProvider: iCloud), .downloaded)
        XCTAssertEqual(CloudFiles.storage(isUbiquitous: true, syncProvider: nil), .downloaded)
    }

    func testFilesOfOtherSyncProvidersAreNotTakenForICloudFiles() {
        for answer in [true, false, nil] {
            XCTAssertEqual(CloudFiles.storage(isUbiquitous: answer, syncProvider: "com.google.drivefs.fpext/1234"), .local)
        }
    }

    func testSingleFilesOutsideUserFoldersAreMeasuredOnDiskToo() async throws {
        let trash = home.appendingPathComponent(".Trash")
        try files.createDirectory(at: trash, withIntermediateDirectories: true)
        try files.moveItem(at: makeFile("on-disk.bin"), to: trash.appendingPathComponent("on-disk.bin"))
        try makeSparseFile("no-blocks.bin", size: 64 << 20)
        try files.moveItem(at: documents.appendingPathComponent("no-blocks.bin"),
                           to: trash.appendingPathComponent("no-blocks.bin"))

        // One block on disk, but too small to be worth a row.
        try Data("tiny".utf8).write(to: trash.appendingPathComponent("tiny.pid"))

        let result = await ScanEngine(homeDirectory: home).scanCategory(.trashBins)

        XCTAssertEqual(result.items.map(\.name), ["on-disk.bin"])
        XCTAssertEqual(result.totalSize, FileAllocation(at: trash.appendingPathComponent("on-disk.bin"))?.bytes)
    }

    // MARK: - Cleanup

    func testProjectFoldersInICloudAreKeptAndLocalOnesAreDeleted() async throws {
        let synced = try makeNodeProject("synced"), local = try makeNodeProject("local")
        try makeNodeProject("unknown")
        let cloud = CloudFiles(
            storage: { url in
                if url.path.contains("/unknown/") { return nil }
                return url.path.contains("/synced/") ? .downloaded : .local
            },
            removeDownload: { _ in .init(freed: 500) }
        )
        let found = await ScanEngine(homeDirectory: home, cloudFiles: cloud).scanCategory(.nodeModules)
        XCTAssertEqual(found.items.count, 2)

        let result = await CleaningEngine(homeDirectory: home, cloudFiles: cloud)
            .cleanItems(CleanupSelection(items: found.items).items) { _ in }

        XCTAssertTrue(files.fileExists(atPath: synced.appendingPathComponent("lib.js").path))
        XCTAssertFalse(files.fileExists(atPath: local.path))
        let rows = Dictionary(uniqueKeysWithValues: result.receiptRows.map { ($0.item.path.contains("/synced/"), $0) })
        XCTAssertEqual(rows[true]?.disposition, .keptInCloud)
        XCTAssertEqual(rows[true]?.bytes, 500)
        XCTAssertEqual(rows[false]?.disposition, .removed)
    }

    func testReceiptSaysWhenPartOfAFolderStaysOnThisMac() async throws {
        let modules = try makeNodeProject("partial")
        let cloud = CloudFiles(storage: { _ in .downloaded }, removeDownload: { _ in .init(freed: 500, left: 9_000_000) })
        let found = await ScanEngine(homeDirectory: home, cloudFiles: cloud).scanCategory(.nodeModules)

        let result = await CleaningEngine(homeDirectory: home, cloudFiles: cloud).cleanItems(found.items) { _ in }

        XCTAssertTrue(files.fileExists(atPath: modules.path))
        let row = try XCTUnwrap(result.receiptRows.first)
        XCTAssertEqual(row.bytes, 500)
        XCTAssertNotNil(row.detail)
        XCTAssertEqual(row.detail, CloudFiles.RemovedDownload(freed: 500, left: 9_000_000).note)
        XCTAssertNil(CloudFiles.RemovedDownload(freed: 500).note)
    }

    func testDeletingAFileReportsTheDiskSpaceItUsedNotItsFullSize() async throws {
        UserDefaults.standard.set(false, forKey: "settings.cleaning.measureDiskUsage")
        try makeSparseFile("sparse.bin", size: 64 << 20)
        let found = await ScanEngine(homeDirectory: home).scanCategory(.largeFiles)
        XCTAssertEqual(found.items.map(\.size), [64 << 20])

        let result = await CleaningEngine(homeDirectory: home).cleanItems(found.items) { _ in }

        XCTAssertEqual(result.receiptRows.map(\.disposition), [.removed])
        XCTAssertEqual(result.freedSpace, 0)
    }

    func testRustTargetInICloudIsKeptWithoutRunningCargo() async throws {
        let target = documents.appendingPathComponent("crate/target")
        try files.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("[package]".utf8).write(to: documents.appendingPathComponent("crate/Cargo.toml"))
        try Data("tag".utf8).write(to: target.appendingPathComponent("CACHEDIR.TAG"))
        try Data(repeating: 1, count: 1 << 20).write(to: target.appendingPathComponent("app.o"))

        for (now, expected) in [(FileStorage.downloaded, CleanupDisposition.keptInCloud), (.local, .skipped)] {
            let cloud = CloudFiles(storage: { _ in now }, removeDownload: { _ in .init(freed: 700) })
            let item = CleanableItem(name: "crate", path: target.path, size: 1 << 20, category: .rustTargets,
                                     isSelected: false, lastModified: nil, storage: .downloaded)
            XCTAssertEqual(CleanupOperation(item, homeDirectory: home), .removeDownload)

            let result = await CleaningEngine(homeDirectory: home, cloudFiles: cloud).cleanItems([item]) { _ in }

            XCTAssertTrue(files.fileExists(atPath: target.appendingPathComponent("app.o").path))
            XCTAssertEqual(result.receiptRows.map(\.disposition), [expected])
        }
    }

    func testICloudFileKeepsTheFileAndReportsTheSpaceFreed() async throws {
        let file = try makeFile("downloaded.bin")
        let item = makeItem(file, storage: .downloaded)
        XCTAssertEqual(CleanupOperation(item, homeDirectory: home), .removeDownload)

        let result = await clean(item, now: .downloaded) { _ in .init(freed: 1234) }

        XCTAssertTrue(files.fileExists(atPath: file.path))
        XCTAssertEqual(result.receiptRows.map(\.disposition), [.keptInCloud])
        XCTAssertEqual(CleanupReceipt(rows: result.receiptRows).removedBytes, 1234)
    }

    func testFailedDownloadRemovalNeverDeletesOrEscalates() async throws {
        let file = try makeFile("pending.bin")

        let result = await clean(makeItem(file, storage: .downloaded), now: .downloaded) { _ in
            throw CloudFiles.Failure.notUploaded
        }

        XCTAssertTrue(files.fileExists(atPath: file.path))
        XCTAssertEqual(result.receiptRows.map(\.disposition), [.skipped])
        XCTAssertEqual(result.receiptRows.first?.detail, CloudFiles.Failure.notUploaded.errorDescription)
        XCTAssertTrue(result.requiresAdmin.isEmpty)
        XCTAssertEqual(result.freedSpace, 0)
    }

    func testFailedICloudReadOnRecheckKeepsLocalFile() async throws {
        let file = try makeFile("local.bin")
        let scan = await ScanEngine(homeDirectory: home).scanCategory(.largeFiles)
        let item = try XCTUnwrap(scan.items.first)
        XCTAssertEqual(item.storage, .local)
        let cloud = CloudFiles(
            storage: { url in
                CloudFiles.storage(of: url) { _, _ in throw CocoaError(.fileReadUnknown) }
            },
            removeDownload: { _ in
                XCTFail("Tried to remove a download without verifying iCloud storage")
                return .init(freed: 0)
            }
        )

        let result = await CleaningEngine(homeDirectory: home, cloudFiles: cloud)
            .cleanItems(CleanupSelection(items: [item]).items) { _ in }

        XCTAssertTrue(files.fileExists(atPath: file.path))
        XCTAssertEqual(result.receiptRows.map(\.disposition), [.skipped])
        XCTAssertEqual(result.receiptRows.first?.requiresRescan, true)
        XCTAssertTrue(result.requiresAdmin.isEmpty)
    }

    func testFileWhoseStorageChangedAfterTheScanIsKept() async throws {
        let changes: [(scanned: FileStorage, now: FileStorage?)] = [
            (.local, .downloaded), (.local, .cloudOnly), (.local, nil),
            (.downloaded, .local), (.downloaded, .cloudOnly), (.downloaded, nil), (.cloudOnly, .cloudOnly)
        ]
        for change in changes {
            let file = try makeFile("changed.bin")

            let result = await clean(makeItem(file, storage: change.scanned), now: change.now) { _ in
                XCTFail("Removed a download for \(change)")
                return .init(freed: 0)
            }

            XCTAssertTrue(files.fileExists(atPath: file.path), "\(change)")
            XCTAssertEqual(result.receiptRows.map(\.disposition), [.skipped], "\(change)")
            XCTAssertEqual(result.receiptRows.first?.requiresRescan, true, "\(change)")
        }
    }

    func testLocalFileIsStillDeleted() async throws {
        let file = try makeFile("local.bin")
        let item = makeItem(file, storage: .local)
        XCTAssertEqual(CleanupOperation(item, homeDirectory: home), .delete)

        let result = await clean(item, now: .local) { _ in .init(freed: 0) }

        XCTAssertFalse(files.fileExists(atPath: file.path))
        XCTAssertEqual(result.receiptRows.map(\.disposition), [.removed])
    }

    func testAdministratorPassRefusesFilesThatAreOrBecameICloudFiles() async throws {
        for scanned in [FileStorage.downloaded, .local] {
            let file = try makeFile("synced.bin")
            let cloud = CloudFiles(storage: { _ in .downloaded }, removeDownload: { _ in .init(freed: 0) })

            let result = await CleaningEngine(homeDirectory: home, cloudFiles: cloud)
                .cleanWithAdminPrivileges(items: [makeItem(file, storage: scanned)])

            XCTAssertTrue(files.fileExists(atPath: file.path))
            XCTAssertEqual(result.errors, ["Administrator cleanup is unavailable for iCloud files: synced.bin"])
            XCTAssertEqual(result.receiptRows.map(\.disposition), [.failed])
        }
    }

    @MainActor
    func testScanToReceiptKeepsICloudFilesAndDeletesOnlyLocalOnes() async throws {
        let local = try makeFile("local.bin")
        let synced = try makeFile("synced.bin")
        let cloud = CloudFiles(
            storage: { $0.lastPathComponent == "synced.bin" ? .downloaded : .local },
            removeDownload: { _ in .init(freed: 1000) }
        )
        let state = AppState(performStartupTasks: false, homeDirectory: home, scanCategories: [.largeFiles],
                             cloudFiles: cloud)
        state.scanSingleCategory(.largeFiles)
        while state.scanState.isActive { try await Task.sleep(nanoseconds: 5_000_000) }
        let items = try XCTUnwrap(state.categoryResults[.largeFiles]?.items)
        XCTAssertEqual(items.count, 2)
        items.forEach(state.toggleItem)

        await state.cleanReviewed(CleanupSelection(items: items), category: .largeFiles)?.value

        XCTAssertFalse(files.fileExists(atPath: local.path))
        XCTAssertTrue(files.fileExists(atPath: synced.path))
        XCTAssertNil(state.categoryResults[.largeFiles])
        let localSize = try XCTUnwrap(items.first { $0.name == "local.bin" }?.size)
        XCTAssertEqual(state.totalFreedSpace, localSize + 1000)
        XCTAssertFalse(state.lastCleanupHadFailures)
    }

    func testDownloadCountsAsRemovedOnlyWhenTheCopyIsGone() throws {
        let file = try makeFile("report.bin")
        XCTAssertNil(CloudFiles.bytesLeft(afterRemovingDownloadOf: file))

        try files.removeItem(at: file)
        XCTAssertNil(CloudFiles.bytesLeft(afterRemovingDownloadOf: file))

        let stub = documents.appendingPathComponent(".report.bin.icloud")
        try Data(repeating: 1, count: 100).write(to: stub)
        XCTAssertEqual(CloudFiles.bytesLeft(afterRemovingDownloadOf: file), FileAllocation(at: stub)?.bytes)
    }

    func testFileOnlyInICloudCannotBeSelected() {
        let item = makeItem(documents.appendingPathComponent("remote.bin"), storage: .cloudOnly)
        let selection = CleanupRowSelection(selected: [item.id], deselected: [], unavailable: [])

        XCTAssertFalse(selection.isAvailable(item))
        XCTAssertFalse(selection.isSelected(item))
    }

    func testFolderReportsTheBytesStillOnThisMac() throws {
        let folder = documents.appendingPathComponent("folder")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(CloudFiles.bytesLeft(afterRemovingDownloadOf: folder), 0)

        let hidden = folder.appendingPathComponent(".not-synced")
        try Data(repeating: 1, count: 5000).write(to: hidden)
        XCTAssertEqual(CloudFiles.bytesLeft(afterRemovingDownloadOf: folder), FileAllocation(at: hidden)?.bytes)
    }

    // MARK: - Fixtures

    @discardableResult
    private func makeNodeProject(_ name: String) throws -> URL {
        let modules = documents.appendingPathComponent("\(name)/node_modules")
        try files.createDirectory(at: modules, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: documents.appendingPathComponent("\(name)/package.json"))
        try Data(repeating: 1, count: 1 << 20).write(to: modules.appendingPathComponent("lib.js"))
        return modules
    }

    private func clean(
        _ item: CleanableItem, now storage: FileStorage?,
        removeDownload: @escaping @Sendable (URL) throws -> CloudFiles.RemovedDownload
    ) async -> CleaningEngine.CleaningResult {
        let cloud = CloudFiles(storage: { _ in storage }, removeDownload: removeDownload)
        let items = CleanupSelection(items: [item]).items
        return await CleaningEngine(homeDirectory: home, cloudFiles: cloud).cleanItems(items) { _ in }
    }

    @discardableResult
    private func makeFile(_ name: String) throws -> URL {
        let url = documents.appendingPathComponent(name)
        try Data(repeating: 0xA5, count: 2 << 20).write(to: url)
        return url
    }

    private func makeSparseFile(_ name: String, size: UInt64) throws {
        let url = documents.appendingPathComponent(name)
        XCTAssertTrue(files.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: size)
    }

    private func makeItem(_ url: URL, storage: FileStorage) -> CleanableItem {
        CleanableItem(name: url.lastPathComponent, path: url.path, size: 2 << 20, category: .largeFiles,
                      isSelected: false, lastModified: nil, storage: storage)
    }
}
