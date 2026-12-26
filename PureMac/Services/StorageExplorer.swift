import Darwin
import Foundation

struct StorageEntry: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case file
        case directory
        case package
    }

    let url: URL
    let kind: Kind
    let allocatedSize: Int64
    let fileCount: Int
    let directoryCount: Int
    let inaccessibleCount: Int
    let skippedCount: Int

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var isDirectory: Bool { kind == .directory }
    var isPackage: Bool { kind == .package }
    var isPartial: Bool { inaccessibleCount > 0 || skippedCount > 0 }
    var itemCount: Int { fileCount + directoryCount }
}

struct StorageScanProgress: Sendable {
    let rootURL: URL
    let currentURL: URL
    let allocatedSize: Int64
    let scannedItemCount: Int
    let inaccessibleCount: Int
    let skippedCount: Int
}

struct StorageScanResult: Sendable {
    let rootURL: URL
    let entries: [StorageEntry]
    let totalAllocatedSize: Int64
    let fileCount: Int
    let directoryCount: Int
    let inaccessibleCount: Int
    let skippedCount: Int

    var scannedItemCount: Int { fileCount + directoryCount }
    var isPartial: Bool { inaccessibleCount > 0 || skippedCount > 0 }
}

struct StorageComparison: Sendable {
    let netChange: Int64
    let isPartial: Bool
    let changes: [URL: Int64]
    let firstSeen: Set<URL>
    let missing: [StorageEntry]

    init?(previous: StorageScanResult, current: StorageScanResult) {
        guard previous.rootURL == current.rootURL else { return nil }
        netChange = current.totalAllocatedSize - previous.totalAllocatedSize
        isPartial = previous.isPartial || current.isPartial
        var remaining = Dictionary(previous.entries.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        var deltas: [URL: Int64] = [:]
        var added: Set<URL> = []
        for entry in current.entries {
            if let old = remaining.removeValue(forKey: entry.url) {
                if old.allocatedSize != entry.allocatedSize {
                    deltas[entry.url] = entry.allocatedSize - old.allocatedSize
                }
            } else {
                added.insert(entry.url)
                deltas[entry.url] = entry.allocatedSize
            }
        }
        missing = previous.entries.filter { remaining[$0.url] != nil }
        changes = deltas
        firstSeen = added
    }
}

enum StorageExplorerError: LocalizedError, Equatable {
    case notDirectory(String)
    case symbolicLink(String)
    case package(String)
    case cloudOnly(String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .notDirectory(let path):
            return String(localized: "The selected item is not a folder: \(path)")
        case .symbolicLink(let path):
            return String(localized: "Symbolic links cannot be scanned: \(path)")
        case .package(let path):
            return String(localized: "App and document packages are excluded: \(path)")
        case .cloudOnly(let path):
            return String(localized: "The selected folder is stored in the cloud and has not been downloaded: \(path)")
        case .unavailable(let path):
            return String(localized: "The selected folder could not be read: \(path)")
        }
    }
}

actor StorageExplorer {
    typealias ProgressHandler = @Sendable (StorageScanProgress) -> Void

    private struct ScanContext {
        var allocatedSize: Int64 = 0
        var fileCount = 0
        var directoryCount = 0
        var inaccessibleCount = 0
        var skippedCount = 0
        var ledger = FileAllocation.Ledger()
    }

    private struct EntryMeasure {
        var allocatedSize: Int64 = 0
        var fileCount = 0
        var directoryCount = 0
        var inaccessibleCount = 0
        var skippedCount = 0
    }

    private static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .isPackageKey,
        .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey
    ]

    /// Read for folders only. Files that are not downloaded are found by
    /// the dataless flag and the ".icloud" stub name.
    private static let folderKeys: Set<URLResourceKey> = [
        .isPackageKey,
        .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey
    ]

    func compare(_ result: StorageScanResult, with previous: StorageScanResult) -> StorageComparison? {
        StorageComparison(previous: previous, current: result)
    }

    func scan(
        at selectedURL: URL,
        progress: ProgressHandler? = nil
    ) async throws -> StorageScanResult {
        try Task.checkCancellation()

        let rootURL = selectedURL.standardizedFileURL
        let rootValues: URLResourceValues
        do {
            rootValues = try rootURL.resourceValues(forKeys: Self.resourceKeys)
        } catch {
            throw StorageExplorerError.unavailable(rootURL.path)
        }

        guard rootValues.isSymbolicLink != true else {
            throw StorageExplorerError.symbolicLink(rootURL.path)
        }
        guard rootValues.isPackage != true else {
            throw StorageExplorerError.package(rootURL.path)
        }
        guard rootValues.isDirectory == true else {
            throw StorageExplorerError.notDirectory(rootURL.path)
        }
        guard !Self.isUnavailableCloudItem(rootValues) else {
            throw StorageExplorerError.cloudOnly(rootURL.path)
        }
        guard let rootMetadata = FileAllocation(at: rootURL) else {
            throw StorageExplorerError.unavailable(rootURL.path)
        }
        guard !rootMetadata.isDataless else {
            throw StorageExplorerError.cloudOnly(rootURL.path)
        }

        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: nil,
                options: []
            )
        } catch {
            throw StorageExplorerError.unavailable(rootURL.path)
        }

        var context = ScanContext()
        var entries: [StorageEntry] = []
        let orderedChildren = children.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }

        for child in orderedChildren {
            try Task.checkCancellation()
            if let entry = try measure(
                child,
                rootURL: rootURL,
                context: &context,
                progress: progress
            ) {
                entries.append(entry)
            }
        }

        entries.sort {
            if $0.allocatedSize == $1.allocatedSize {
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return $0.allocatedSize > $1.allocatedSize
        }

        progress?(
            StorageScanProgress(
                rootURL: rootURL,
                currentURL: rootURL,
                allocatedSize: context.allocatedSize,
                scannedItemCount: context.fileCount + context.directoryCount,
                inaccessibleCount: context.inaccessibleCount,
                skippedCount: context.skippedCount
            )
        )

        return StorageScanResult(
            rootURL: rootURL,
            entries: entries,
            totalAllocatedSize: context.allocatedSize,
            fileCount: context.fileCount,
            directoryCount: context.directoryCount,
            inaccessibleCount: context.inaccessibleCount,
            skippedCount: context.skippedCount
        )
    }

    private func measure(
        _ topURL: URL,
        rootURL: URL,
        context: inout ScanContext,
        progress: ProgressHandler?
    ) throws -> StorageEntry? {
        // macOS lists "/.nofollow" as "/.nofollow/", with the slash.
        let listedPath = topURL.path
        let topPath = listedPath.count > 1 && listedPath.hasSuffix("/") ? String(listedPath.dropLast()) : listedPath
        var stack = [topPath]
        var entryMeasure = EntryMeasure()
        var topKind: StorageEntry.Kind?
        let topDevice = FileAllocation(path: topPath)?.device

        while let path = stack.popLast() {
            // Foundation hands back autoreleased objects for every folder. Without
            // a pool they stay in memory until the whole scan ends.
            try autoreleasepool {
                try Task.checkCancellation()

                // One lstat gives the type, size, and the dataless flag. Symbolic
                // links, sockets, and devices fall through to "skipped" below.
                guard let metadata = FileAllocation(path: path) else {
                    context.inaccessibleCount += 1
                    entryMeasure.inaccessibleCount += 1
                    return
                }
                // Online-only items carry the dataless flag on macOS 14 and
                // later, for iCloud Drive and File Provider apps alike.
                if metadata.isDataless || (metadata.isRegularFile && Self.isICloudStub(path)) {
                    context.skippedCount += 1
                    entryMeasure.skippedCount += 1
                    return
                }

                if metadata.isDirectory {
                    // Another path to files counted elsewhere, or another disk
                    // mounted inside this one.
                    if Self.isSecondPath(path, top: topPath) || metadata.device != topDevice {
                        context.skippedCount += 1
                        entryMeasure.skippedCount += 1
                        return
                    }
                    // The iCloud keys cost about 45 µs an item, so only folders
                    // read them. Files only have their size on disk read.
                    let values: URLResourceValues
                    do {
                        values = try URL(fileURLWithPath: path, isDirectory: true)
                            .resourceValues(forKeys: Self.folderKeys)
                    } catch {
                        context.inaccessibleCount += 1
                        entryMeasure.inaccessibleCount += 1
                        return
                    }
                    if Self.isUnavailableCloudItem(values) {
                        context.skippedCount += 1
                        entryMeasure.skippedCount += 1
                        return
                    }
                    if path == topPath {
                        topKind = values.isPackage == true ? .package : .directory
                    }
                    context.allocatedSize += metadata.bytes
                    context.directoryCount += 1
                    entryMeasure.allocatedSize += metadata.bytes
                    entryMeasure.directoryCount += 1

                    do {
                        let names = try FileManager.default.contentsOfDirectory(atPath: path)
                        let prefix = path.hasSuffix("/") ? path : path + "/"
                        stack.append(contentsOf: names.map { prefix + $0 })
                    } catch {
                        context.inaccessibleCount += 1
                        entryMeasure.inaccessibleCount += 1
                    }
                } else if metadata.isRegularFile {
                    if path == topPath {
                        topKind = .file
                    }
                    if let bytes = context.ledger.additionalBytes(for: metadata) {
                        context.allocatedSize += bytes
                        entryMeasure.allocatedSize += bytes
                        context.fileCount += 1
                        entryMeasure.fileCount += 1
                    } else {
                        context.skippedCount += 1
                        entryMeasure.skippedCount += 1
                    }
                } else {
                    context.skippedCount += 1
                    entryMeasure.skippedCount += 1
                }

                let scannedCount = context.fileCount + context.directoryCount
                if scannedCount > 0 && scannedCount.isMultiple(of: 64) {
                    progress?(
                        StorageScanProgress(
                            rootURL: rootURL,
                            currentURL: URL(fileURLWithPath: path),
                            allocatedSize: context.allocatedSize,
                            scannedItemCount: scannedCount,
                            inaccessibleCount: context.inaccessibleCount,
                            skippedCount: context.skippedCount
                        )
                    )
                }
            }
        }

        guard let topKind, entryMeasure.fileCount + entryMeasure.directoryCount > 0 else { return nil }
        return StorageEntry(
            url: topURL,
            kind: topKind,
            allocatedSize: entryMeasure.allocatedSize,
            fileCount: entryMeasure.fileCount,
            directoryCount: entryMeasure.directoryCount,
            inaccessibleCount: entryMeasure.inaccessibleCount,
            skippedCount: entryMeasure.skippedCount
        )
    }

    /// macOS shows the startup disk under several paths. "/.nofollow" and
    /// "/.resolve" lead back to "/", "/.vol" reaches files by number, and
    /// "/System/Volumes/Data" holds what "/Users", "/Applications", and
    /// "/Library" already show. Walking them counts every file again.
    static func isSecondPath(_ path: String, top: String) -> Bool {
        switch path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path {
        case "/.nofollow", "/.resolve", "/.vol": return true
        case "/System/Volumes/Data": return path != top
        default: return false
        }
    }

    /// Before macOS 14, iCloud Drive kept online-only files as hidden
    /// ".Name.icloud" stubs. Only that shape matches, so an ordinary file
    /// that happens to end in ".icloud" is still measured.
    private static func isICloudStub(_ path: String) -> Bool {
        guard path.range(of: ".icloud", options: [.anchored, .backwards, .caseInsensitive]) != nil,
              let slash = path.lastIndex(of: "/") else { return false }
        let name = path[path.index(after: slash)...]
        return name.hasPrefix(".") && name.count > ".icloud".count + 1
    }

    private static func isUnavailableCloudItem(_ values: URLResourceValues) -> Bool {
        guard values.isUbiquitousItem == true else { return false }
        let status = values.ubiquitousItemDownloadingStatus
        return status != .current && status != .downloaded
    }
}
