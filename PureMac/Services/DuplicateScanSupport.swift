import CryptoKit
import Foundation

/// Lets a scan send progress a few times a second. Each update hops to the
/// main actor and redraws the window, so one per file made the scan itself
/// the slow part.
struct DuplicateProgressThrottle {
    static let interval: UInt64 = 100_000_000

    private var lastSent: UInt64?

    mutating func shouldSend(force: Bool = false) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        if !force, let lastSent, now - lastSent < Self.interval { return false }
        lastSent = now
        return true
    }
}

enum DuplicateHasher {
    /// Same-size files are first compared on this many leading bytes. Only
    /// files that still match are read in full.
    static let prefixLength = 64 << 10

    /// Files hashed at once. Enough to keep an SSD and several cores busy
    /// without flooding a slower disk.
    static let concurrency = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount))

    struct Digest: Sendable {
        let value: String
        let bytesRead: Int64
        /// True when the whole file was read, so `value` is the file's full SHA-256.
        let coversWholeFile: Bool
    }

    /// SHA-256 of the file, or of its first `limit` bytes when it is longer.
    static func digest(of url: URL, limit: Int? = nil) throws -> Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var bytesRead: Int64 = 0
        while true {
            try Task.checkCancellation()
            var chunkSize = 1_048_576
            if let limit {
                let remaining = limit - Int(bytesRead)
                if remaining <= 0 { break }
                chunkSize = min(chunkSize, remaining)
            }
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                return Digest(value: hex(hasher.finalize()), bytesRead: bytesRead, coversWholeFile: true)
            }
            hasher.update(data: chunk)
            bytesRead += Int64(chunk.count)
        }
        // Stopped at the limit. The file may end exactly there. A failed
        // probe counts as more data, which only costs a full read.
        let probe: Data?
        do { probe = try handle.read(upToCount: 1) } catch { probe = Data([0]) }
        let atEnd = probe?.isEmpty ?? true
        return Digest(value: hex(hasher.finalize()), bytesRead: bytesRead, coversWholeFile: atEnd)
    }

    /// Runs `work` over `items` with at most `concurrency` running at once and
    /// hands each result to `collect` on the caller's actor, in completion order.
    static func forEachConcurrently<Item: Sendable, Output: Sendable>(
        _ items: [Item],
        work: @escaping @Sendable (Item) -> Output,
        collect: (Item, Output) async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            func startNext() {
                guard next < items.count else { return }
                let index = next
                let item = items[index]
                group.addTask { (index, work(item)) }
                next += 1
            }
            for _ in 0..<concurrency { startNext() }
            while let (index, output) = try await group.next() {
                try Task.checkCancellation()
                try await collect(items[index], output)
                startNext()
            }
        }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
