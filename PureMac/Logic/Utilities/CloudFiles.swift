import Foundation

/// Where the contents of a file or folder are kept. Deleting an item that is in
/// iCloud deletes it from every device, so cleanup may only delete `.local` items.
enum FileStorage: Equatable, Sendable {
    /// Not in iCloud. Downloaded files of other sync providers count as local.
    case local
    /// In iCloud, with a copy on this Mac. A folder counts as downloaded even
    /// when only some of its files are.
    case downloaded
    /// No copy on this Mac. Cleanup leaves these alone, whichever service has
    /// the contents.
    case cloudOnly
}

/// iCloud state and the "Remove Local Copy Only" action. A value so tests can stand in
/// for iCloud, which no fixture folder can reproduce.
struct CloudFiles: Sendable {
    enum Failure: LocalizedError {
        case notUploaded, stillDownloaded

        var errorDescription: String? {
            switch self {
            case .notUploaded:
                return String(localized: "Not uploaded to iCloud yet. The copy on this Mac was kept.")
            case .stillDownloaded:
                return String(localized: "macOS kept the copy on this Mac. Try again after iCloud finishes syncing.")
            }
        }
    }

    struct RemovedDownload: Equatable, Sendable {
        var freed: Int64
        /// Bytes in a folder that are still on this Mac, because iCloud does
        /// not sync those files or has not received them yet.
        var left: Int64 = 0

        var note: String? {
            guard left > 0 else { return nil }
            let size = ByteCountFormatter.string(fromByteCount: left, countStyle: .file)
            return String(localized: "\(size) in this folder is not in iCloud and stays on this Mac.")
        }
    }

    /// nil when the state cannot be read. Callers must not treat that as local.
    var storage: @Sendable (URL) -> FileStorage?
    /// Removes the copy on this Mac and keeps the item in iCloud.
    var removeDownload: @Sendable (URL) throws -> RemovedDownload

    static let live = CloudFiles(
        storage: { storage(of: $0) },
        removeDownload: { url in
            // macOS refuses to evict a file that is not uploaded, but only says
            // "The file couldn't be saved."
            guard let metadata = try? values(of: url, for: [.ubiquitousItemIsUploadedKey]),
                  metadata.ubiquitousItemIsUploaded == true else {
                throw Failure.notUploaded
            }
            let before = bytesOnDisk(url)
            try FileManager.default.evictUbiquitousItem(at: url)
            guard let left = bytesLeft(afterRemovingDownloadOf: url), left < before || before == 0 else {
                throw Failure.stillDownloaded
            }
            let isFolder = FileAllocation(at: url)?.isDirectory == true
            return RemovedDownload(freed: max(0, before - left), left: isFolder ? left : 0)
        }
    )

    static func storage(
        of url: URL,
        readValues: (URL, Set<URLResourceKey>) throws -> URLResourceValues = values
    ) -> FileStorage? {
        guard let allocation = FileAllocation(at: url) else { return nil }
        if allocation.isDataless { return .cloudOnly }
        // Only a successful read can tell us that the key is absent.
        guard let metadata = try? readValues(url, [.isUbiquitousItemKey]) else { return nil }
        return storage(isUbiquitous: metadata.isUbiquitousItem, syncProvider: syncProvider(of: url))
    }

    /// macOS answers true for a file in iCloud, false for one in a synced folder
    /// but left out of syncing, and nil outside synced folders. A nil inside a
    /// synced folder is therefore unknown, not local.
    ///
    /// macOS gives the same answers for Google Drive, Dropbox, and others, so the
    /// provider decides whether they are about iCloud. Before macOS 14, iCloud
    /// folders name no provider.
    static func storage(isUbiquitous: Bool?, syncProvider: String?) -> FileStorage? {
        if let syncProvider, !syncProvider.hasPrefix("com.apple.CloudDocs.") { return .local }
        switch isUbiquitous {
        case true?: return .downloaded
        case false?: return .local
        case nil: return syncProvider == nil ? .local : nil
        }
    }

    /// macOS marks the top folder of each synced tree, such as ~/Documents, with
    /// the provider that syncs it. nil outside synced folders.
    private static func syncProvider(of url: URL) -> String? {
        var folder = url.standardizedFileURL
        var value = [UInt8](repeating: 0, count: 1024)
        while folder.path != "/" {
            let count = getxattr(folder.path, "com.apple.file-provider-domain-id", &value, value.count, 0, 0)
            if count >= 0 { return String(decoding: value[..<count], as: UTF8.self) }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    /// Before macOS 14, iCloud Drive swaps the file for a hidden ".name.icloud"
    /// stub instead of marking it dataless. nil while the copy is still here. A
    /// folder itself stays, and only the files in it lose their contents.
    static func bytesLeft(afterRemovingDownloadOf url: URL) -> Int64? {
        if let item = FileAllocation(at: url) {
            if item.isDirectory { return bytesOnDisk(url) }
            return item.isDataless ? item.bytes : nil
        }
        let stub = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return FileAllocation(at: stub)?.bytes
    }

    private static func bytesOnDisk(_ url: URL) -> Int64 {
        guard let item = FileAllocation(at: url) else { return 0 }
        return item.isDirectory ? FileSizeCalculator.directorySize(of: url, includeHidden: true) : item.bytes
    }

    /// A URL caches the values it has read, so each read starts from a new one.
    private static func values(of url: URL, for keys: Set<URLResourceKey>) throws -> URLResourceValues {
        try URL(fileURLWithPath: url.path).resourceValues(forKeys: keys)
    }
}
