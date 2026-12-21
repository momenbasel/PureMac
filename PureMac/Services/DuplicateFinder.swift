import CryptoKit
import Darwin
import Foundation

struct DuplicateFileIdentity: Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let flags: UInt32

    var physicalID: DuplicatePhysicalFileID {
        DuplicatePhysicalFileID(device: device, inode: inode)
    }
}

struct DuplicatePhysicalFileID: Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
}

struct DuplicateFile: Identifiable, Hashable, Sendable {
    let url: URL
    let size: Int64
    let modifiedAt: Date?
    let digest: String
    let identity: DuplicateFileIdentity

    var id: URL { url }
}

struct DuplicateGroup: Identifiable, Hashable, Sendable {
    let digest: String
    let files: [DuplicateFile]

    var id: String { digest }
    var keeper: DuplicateFile { files[0] }
    var fileSize: Int64 { files[0].size }
    var reclaimableSize: Int64 { fileSize * Int64(max(0, files.count - 1)) }

    func keeping(_ url: URL) -> Self? {
        guard let protected = files.first(where: { $0.url == url }) else { return nil }
        return Self(digest: digest, files: [protected] + files.filter { $0.url != url })
    }

    func contains(_ url: URL) -> Bool {
        files.contains { $0.url == url }
    }
}

enum DuplicateSkipReason: String, Hashable, Sendable {
    case symbolicLink
    case package
    case cloudPlaceholder
    case hardLink
    case inaccessible
    case changedDuringScan
    case unreadable

    var label: String {
        switch self {
        case .symbolicLink: return String(localized: "Symbolic link")
        case .package: return String(localized: "Package contents")
        case .cloudPlaceholder: return String(localized: "Cloud-only file")
        case .hardLink: return String(localized: "Hard-linked copy")
        case .inaccessible: return String(localized: "Access denied")
        case .changedDuringScan: return String(localized: "Changed during scan")
        case .unreadable: return String(localized: "Could not read")
        }
    }
}

struct DuplicateSkippedFile: Identifiable, Hashable, Sendable {
    let url: URL
    let reason: DuplicateSkipReason
    let detail: String?

    var id: String { "\(reason.rawValue):\(url.path)" }
}

struct DuplicateScanResult: Hashable, Sendable {
    let folder: URL
    var groups: [DuplicateGroup]
    let skippedFiles: [DuplicateSkippedFile]
    let filesInspected: Int
    let bytesHashed: Int64

    var duplicateFileCount: Int { groups.reduce(0) { $0 + $1.files.count } }
    var reclaimableSize: Int64 { groups.reduce(0) { $0 + $1.reclaimableSize } }
}

struct DuplicateScanProgress: Hashable, Sendable {
    enum Phase: String, Hashable, Sendable {
        case discovering
        case hashing
    }

    let phase: Phase
    let filesInspected: Int
    let filesToHash: Int
    let filesHashed: Int
    let bytesHashed: Int64
    let currentURL: URL?

    var fractionCompleted: Double? {
        guard phase == .hashing, filesToHash > 0 else { return nil }
        return min(1, Double(filesHashed) / Double(filesToHash))
    }
}

struct DuplicateTrashFailure: Identifiable, Hashable, Sendable {
    let url: URL
    let message: String

    var id: URL { url }
}

struct DuplicateTrashReport: Hashable, Sendable {
    let trashedFiles: [DuplicateFile]
    let failures: [DuplicateTrashFailure]

    var bytesMovedToTrash: Int64 { trashedFiles.reduce(0) { $0 + $1.size } }
}

enum DuplicateFinderError: LocalizedError, Equatable {
    case invalidFolder(String)
    case invalidSelection(String)
    case keeperChanged(String)
    case fileChanged(String)
    case contentChanged(String)

    var errorDescription: String? {
        switch self {
        case .invalidFolder(let path):
            return String(localized: "The selected folder cannot be scanned: \(path)")
        case .invalidSelection(let path):
            return String(localized: "The protected copy cannot be moved to Trash: \(path)")
        case .keeperChanged(let path):
            return String(localized: "The copy marked Keep is missing or changed: \(path)")
        case .fileChanged(let path):
            return String(localized: "A selected file is missing or changed: \(path)")
        case .contentChanged(let path):
            return String(localized: "A selected file no longer matches its kept copy: \(path)")
        }
    }
}

actor DuplicateFinder {
    typealias ProgressHandler = @Sendable (DuplicateScanProgress) async -> Void
    typealias TrashHandler = (URL) throws -> Void
    typealias PreTrashHandler = (URL) throws -> Void

    private struct Candidate: Sendable {
        let url: URL
        let identity: DuplicateFileIdentity
        let modifiedAt: Date?
    }

    private struct DigestKey: Hashable {
        let size: Int64
        let digest: String
    }

    private let fileManager: FileManager
    private let trashHandler: TrashHandler
    private let preTrashHandler: PreTrashHandler?

    init(
        fileManager: FileManager = .default,
        trashHandler: TrashHandler? = nil,
        preTrashHandler: PreTrashHandler? = nil
    ) {
        self.fileManager = fileManager
        self.preTrashHandler = preTrashHandler
        self.trashHandler = trashHandler ?? { url in
            var resultingURL: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
        }
    }

    func scan(
        folder rawFolder: URL,
        progress: @escaping ProgressHandler = { _ in }
    ) async throws -> DuplicateScanResult {
        let folder = rawFolder.standardizedFileURL
        guard Self.identity(at: folder) != nil, Self.isDirectory(at: folder) else {
            throw DuplicateFinderError.invalidFolder(folder.path)
        }
        guard !Self.isSymbolicLink(at: folder), !Self.isPackage(at: folder), !Self.isCloudPlaceholder(at: folder) else {
            throw DuplicateFinderError.invalidFolder(folder.path)
        }
        var throttle = DuplicateProgressThrottle()
        var discovery = try await discover(in: folder, throttle: &throttle, progress: progress)
        try Task.checkCancellation()
        let candidates = discovery.candidatesBySize
            .filter { $0.value.count > 1 }
            .values
            .flatMap { $0 }
            .sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        var hashing = HashingState(filesInspected: discovery.filesInspected, filesToHash: candidates.count)
        await progress(hashing.progress(currentURL: candidates.first?.url))
        throttle = DuplicateProgressThrottle()
        _ = throttle.shouldSend(force: true)

        try await hash(candidates, state: &hashing, throttle: &throttle, progress: progress)
        await progress(hashing.progress(currentURL: candidates.last?.url))
        discovery.skipped += hashing.skipped

        let uniqueSkipped = Dictionary(grouping: discovery.skipped, by: \.id)
            .compactMap { $0.value.first }
            .sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return DuplicateScanResult(
            folder: folder,
            groups: Self.groups(from: hashing.filesByDigest),
            skippedFiles: uniqueSkipped,
            filesInspected: discovery.filesInspected,
            bytesHashed: hashing.bytesHashed
        )
    }

    private struct Discovery {
        var candidatesBySize: [Int64: [Candidate]] = [:]
        var skipped: [DuplicateSkippedFile] = []
        var filesInspected = 0
    }

    private enum Entry {
        case skipped(DuplicateSkipReason)
        case regularFile(DuplicateFileIdentity, modifiedAt: Date?)
        case other
    }

    /// Prefetched for every entry. The iCloud and File Provider keys cost about
    /// 45 µs per file, so they are read only for folders here and for files
    /// just before they are hashed.
    private static let discoveryKeys: [URLResourceKey] = [
        .isPackageKey,
        .contentModificationDateKey
    ]

    /// Walks the folder and buckets regular files by size. Resource values
    /// come from the enumerator's prefetch, and one lstat per entry gives the
    /// type, identity, and flags.
    private func discover(
        in folder: URL,
        throttle: inout DuplicateProgressThrottle,
        progress: ProgressHandler
    ) async throws -> Discovery {
        var discovery = Discovery()
        var enumeratorErrors: [DuplicateSkippedFile] = []
        var seenPhysicalFiles: [DuplicatePhysicalFileID: URL] = [:]
        guard let enumerator = fileManager.enumerator(
            at: folder,
            includingPropertiesForKeys: Self.discoveryKeys,
            options: [.skipsPackageDescendants],
            errorHandler: { url, error in
                enumeratorErrors.append(DuplicateSkippedFile(
                    url: url.standardizedFileURL, reason: .inaccessible, detail: error.localizedDescription
                ))
                return true
            }
        ) else {
            throw DuplicateFinderError.invalidFolder(folder.path)
        }
        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            let normalizedURL = url.standardizedFileURL
            switch Self.entry(for: url, normalizedURL: normalizedURL) {
            case .skipped(let reason):
                enumerator.skipDescendants()
                discovery.skipped.append(DuplicateSkippedFile(url: normalizedURL, reason: reason, detail: nil))
                continue
            case .other:
                continue
            case .regularFile(let identity, let modifiedAt):
                discovery.filesInspected += 1
                if let firstURL = seenPhysicalFiles[identity.physicalID] {
                    discovery.skipped.append(DuplicateSkippedFile(
                        url: normalizedURL,
                        reason: .hardLink,
                        detail: String(localized: "Shares storage with \(firstURL.lastPathComponent)")
                    ))
                } else {
                    seenPhysicalFiles[identity.physicalID] = normalizedURL
                    discovery.candidatesBySize[identity.size, default: []].append(
                        Candidate(url: normalizedURL, identity: identity, modifiedAt: modifiedAt)
                    )
                }
            }
            if throttle.shouldSend(force: discovery.filesInspected == 1) {
                await progress(DuplicateScanProgress(
                    phase: .discovering, filesInspected: discovery.filesInspected,
                    filesToHash: 0, filesHashed: 0, bytesHashed: 0, currentURL: normalizedURL
                ))
            }
        }
        discovery.skipped += enumeratorErrors
        return discovery
    }

    /// Classifies one enumerated URL. `url` carries the enumerator's prefetched
    /// resource values. `normalizedURL` does not, so it is used only for paths.
    private static func entry(for url: URL, normalizedURL: URL) -> Entry {
        var information = stat()
        guard lstat(normalizedURL.path, &information) == 0 else { return .other }
        let type = information.st_mode & S_IFMT
        if type == S_IFLNK { return .skipped(.symbolicLink) }
        let values = try? url.resourceValues(forKeys: Set(discoveryKeys))
        if values?.isPackage == true { return .skipped(.package) }
        let cloudValues = type == S_IFDIR ? try? url.resourceValues(forKeys: cloudKeys) : nil
        if isCloudPlaceholder(url: normalizedURL, flags: information.st_flags, values: cloudValues) {
            return .skipped(.cloudPlaceholder)
        }
        guard type == S_IFREG else { return .other }
        return .regularFile(identity(from: information), modifiedAt: values?.contentModificationDate)
    }

    private struct HashingState {
        let filesInspected: Int
        let filesToHash: Int
        var filesHashed = 0
        var bytesHashed: Int64 = 0
        var filesByDigest: [DigestKey: [DuplicateFile]] = [:]
        var skipped: [DuplicateSkippedFile] = []

        func progress(currentURL: URL?) -> DuplicateScanProgress {
            DuplicateScanProgress(
                phase: .hashing, filesInspected: filesInspected, filesToHash: filesToHash,
                filesHashed: filesHashed, bytesHashed: bytesHashed, currentURL: currentURL
            )
        }
    }

    private typealias HashOutcome = Result<DuplicateHasher.Digest, Error>

    /// First-pass result. A cloud file that is not downloaded is never read,
    /// because reading it would start a download.
    private enum FirstPass: Sendable {
        case cloudPlaceholder
        case hashed(HashOutcome)
    }

    /// Hashes same-size candidates in two passes. The first pass reads up to
    /// `DuplicateHasher.prefixLength` bytes of each file. Files whose first
    /// bytes match no other file cannot be duplicates and stop there. The rest
    /// are read in full, so every group's digest is the whole file's SHA-256.
    private func hash(
        _ candidates: [Candidate],
        state: inout HashingState,
        throttle: inout DuplicateProgressThrottle,
        progress: ProgressHandler
    ) async throws {
        var needFullHash: [PrefixKey: [Candidate]] = [:]
        try await DuplicateHasher.forEachConcurrently(candidates, work: { candidate -> FirstPass in
            if Self.isCloudPlaceholder(at: candidate.url) { return .cloudPlaceholder }
            return .hashed(Result { try DuplicateHasher.digest(of: candidate.url, limit: DuplicateHasher.prefixLength) })
        }, collect: { candidate, firstPass in
            guard case .hashed(let outcome) = firstPass else {
                state.skipped.append(DuplicateSkippedFile(url: candidate.url, reason: .cloudPlaceholder, detail: nil))
                state.filesHashed += 1
                return
            }
            if case .success(let digest) = outcome, !digest.coversWholeFile {
                state.bytesHashed += digest.bytesRead
                needFullHash[PrefixKey(size: candidate.identity.size, digest: digest.value), default: []].append(candidate)
                return
            }
            try record(outcome, for: candidate, into: &state)
            state.filesHashed += 1
            if throttle.shouldSend() { await progress(state.progress(currentURL: candidate.url)) }
        })

        var fullPass: [Candidate] = []
        for files in needFullHash.values {
            if files.count > 1 {
                fullPass += files
            } else {
                state.filesHashed += files.count
            }
        }
        fullPass.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        // The prefix bytes were counted in the first pass.
        let prefixBytes = Int64(DuplicateHasher.prefixLength)
        try await DuplicateHasher.forEachConcurrently(fullPass, work: { candidate -> FirstPass in
            // Checked again: the file may have been evicted since the first pass.
            if Self.isCloudPlaceholder(at: candidate.url) { return .cloudPlaceholder }
            return .hashed(Result { try DuplicateHasher.digest(of: candidate.url) })
        }, collect: { candidate, pass in
            guard case .hashed(let outcome) = pass else {
                state.skipped.append(DuplicateSkippedFile(url: candidate.url, reason: .cloudPlaceholder, detail: nil))
                state.filesHashed += 1
                return
            }
            try record(outcome, for: candidate, alreadyCounted: prefixBytes, into: &state)
            state.filesHashed += 1
            if throttle.shouldSend() { await progress(state.progress(currentURL: candidate.url)) }
        })
    }

    private struct PrefixKey: Hashable {
        let size: Int64
        let digest: String
    }

    /// Files a fully read candidate under its digest, or records why it was skipped.
    private func record(
        _ outcome: HashOutcome,
        for candidate: Candidate,
        alreadyCounted: Int64 = 0,
        into state: inout HashingState
    ) throws {
        switch outcome {
        case .success(let digest):
            if Self.identity(at: candidate.url) != candidate.identity {
                state.skipped.append(DuplicateSkippedFile(url: candidate.url, reason: .changedDuringScan, detail: nil))
                return
            }
            state.bytesHashed += max(0, digest.bytesRead - alreadyCounted)
            let file = DuplicateFile(
                url: candidate.url,
                size: candidate.identity.size,
                modifiedAt: candidate.modifiedAt,
                digest: digest.value,
                identity: candidate.identity
            )
            state.filesByDigest[DigestKey(size: candidate.identity.size, digest: digest.value), default: []].append(file)
        case .failure(let error):
            if error is CancellationError { throw error }
            state.skipped.append(DuplicateSkippedFile(
                url: candidate.url, reason: .unreadable, detail: error.localizedDescription
            ))
        }
    }

    private static func groups(from filesByDigest: [DigestKey: [DuplicateFile]]) -> [DuplicateGroup] {
        filesByDigest.values
            .filter { $0.count > 1 }
            .map { files -> DuplicateGroup in
                let sortedFiles = files.sorted {
                    if $0.modifiedAt != $1.modifiedAt {
                        return ($0.modifiedAt ?? .distantPast) < ($1.modifiedAt ?? .distantPast)
                    }
                    return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
                }
                return DuplicateGroup(digest: sortedFiles[0].digest, files: sortedFiles)
            }
            .sorted {
                if $0.reclaimableSize != $1.reclaimableSize {
                    return $0.reclaimableSize > $1.reclaimableSize
                }
                return $0.keeper.url.path.localizedStandardCompare($1.keeper.url.path) == .orderedAscending
            }
    }

    func moveToTrash(group: DuplicateGroup, selectedIDs: Set<URL>) throws -> DuplicateTrashReport {
        guard !selectedIDs.contains(group.keeper.url) else {
            throw DuplicateFinderError.invalidSelection(group.keeper.url.path)
        }
        let selectedFiles = group.files.filter { selectedIDs.contains($0.url) }
        guard selectedFiles.count == selectedIDs.count else {
            let unknownPath = selectedIDs.first { !group.contains($0) }?.path ?? String(localized: "Unknown file")
            throw DuplicateFinderError.invalidSelection(unknownPath)
        }
        guard !selectedFiles.isEmpty else {
            return DuplicateTrashReport(trashedFiles: [], failures: [])
        }

        try Self.validateKeeper(group.keeper, expectedDigest: group.digest)
        var selectedPhysicalIDs: Set<DuplicatePhysicalFileID> = [group.keeper.identity.physicalID]
        for file in selectedFiles {
            try Self.validateSelectedFile(file, expectedDigest: group.digest)
            guard selectedPhysicalIDs.insert(file.identity.physicalID).inserted else {
                throw DuplicateFinderError.fileChanged(file.url.path)
            }
        }

        var trashed: [DuplicateFile] = []
        var failures: [DuplicateTrashFailure] = []
        for file in selectedFiles {
            do {
                try Self.validateKeeper(group.keeper, expectedDigest: group.digest)
                try Self.validateSelectedFile(file, expectedDigest: group.digest)
                try preTrashHandler?(file.url)
                try Self.validateKeeper(group.keeper, expectedDigest: group.digest)
                try Self.validateSelectedFile(file, expectedDigest: group.digest)
                try Task.checkCancellation()
                try trashHandler(file.url)
                trashed.append(file)
            } catch is CancellationError {
                break
            } catch let error as DuplicateFinderError {
                failures.append(DuplicateTrashFailure(url: file.url, message: error.localizedDescription))
            } catch {
                failures.append(DuplicateTrashFailure(url: file.url, message: error.localizedDescription))
            }
        }
        if !Task.isCancelled {
            do {
                try Self.validateKeeper(group.keeper, expectedDigest: group.digest)
            } catch {
                failures.append(DuplicateTrashFailure(url: group.keeper.url, message: error.localizedDescription))
            }
        }
        return DuplicateTrashReport(trashedFiles: trashed, failures: failures)
    }

    private static func validateKeeper(_ file: DuplicateFile, expectedDigest: String) throws {
        guard identity(at: file.url) == file.identity, !isCloudPlaceholder(at: file.url) else {
            throw DuplicateFinderError.keeperChanged(file.url.path)
        }
        do {
            guard try hashFile(at: file.url) == expectedDigest else {
                throw DuplicateFinderError.keeperChanged(file.url.path)
            }
            guard identity(at: file.url) == file.identity, !isCloudPlaceholder(at: file.url) else {
                throw DuplicateFinderError.keeperChanged(file.url.path)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DuplicateFinderError {
            throw error
        } catch {
            throw DuplicateFinderError.keeperChanged(file.url.path)
        }
    }

    private static func validateSelectedFile(_ file: DuplicateFile, expectedDigest: String) throws {
        guard identity(at: file.url) == file.identity, !isCloudPlaceholder(at: file.url) else {
            throw DuplicateFinderError.fileChanged(file.url.path)
        }
        do {
            guard try hashFile(at: file.url) == expectedDigest else {
                throw DuplicateFinderError.contentChanged(file.url.path)
            }
            guard identity(at: file.url) == file.identity, !isCloudPlaceholder(at: file.url) else {
                throw DuplicateFinderError.fileChanged(file.url.path)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DuplicateFinderError {
            throw error
        } catch {
            throw DuplicateFinderError.fileChanged(file.url.path)
        }
    }

    private static func hashFile(at url: URL) throws -> String {
        try DuplicateHasher.digest(of: url).value
    }

    private static func identity(at url: URL) -> DuplicateFileIdentity? {
        var information = stat()
        guard lstat(url.path, &information) == 0 else { return nil }
        return identity(from: information)
    }

    private static func identity(from information: stat) -> DuplicateFileIdentity {
        DuplicateFileIdentity(
            device: UInt64(information.st_dev),
            inode: UInt64(information.st_ino),
            size: Int64(information.st_size),
            modifiedSeconds: Int64(information.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(information.st_mtimespec.tv_nsec),
            flags: information.st_flags
        )
    }

    private static func isDirectory(at url: URL) -> Bool {
        var information = stat()
        guard lstat(url.path, &information) == 0 else { return false }
        return information.st_mode & S_IFMT == S_IFDIR
    }

    private static func isSymbolicLink(at url: URL) -> Bool {
        var information = stat()
        guard lstat(url.path, &information) == 0 else { return false }
        return information.st_mode & S_IFMT == S_IFLNK
    }

    private static func isPackage(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }

    private static let cloudKeys: Set<URLResourceKey> = [
        .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey
    ]

    private static func isCloudPlaceholder(at url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: cloudKeys)
        return isCloudPlaceholder(url: url, flags: identity(at: url)?.flags, values: values)
    }

    /// `values` holds `cloudKeys`, or nil when they were not read.
    private static func isCloudPlaceholder(url: URL, flags: UInt32?, values: URLResourceValues?) -> Bool {
        if url.pathExtension.lowercased() == "icloud" { return true }
        if let flags, isDatalessFile(flags: flags) { return true }
        guard let values, values.isUbiquitousItem == true else { return false }
        return values.ubiquitousItemDownloadingStatus != .current
            && values.ubiquitousItemDownloadingStatus != .downloaded
    }

    static func isDatalessFile(flags: UInt32) -> Bool {
        flags & UInt32(SF_DATALESS) != 0
    }
}
