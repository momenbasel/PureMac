import Darwin
import CoreFoundation
import Foundation

enum FileSafety {
    static func hasSymlinkComponent(_ path: String) -> Bool {
        var url = URL(fileURLWithPath: (path as NSString).standardizingPath)
        while url.path != "/" {
            if let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
               type == .typeSymbolicLink,
               url.path != "/tmp", url.path != "/var" {
                return true
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return false
    }

    static func isSafe(_ path: String) -> Bool {
        !path.isEmpty && path.hasPrefix("/") && !path.utf8.contains(0) && !hasSymlinkComponent(path)
    }

    static func isDescendant(_ path: String, of root: String) -> Bool {
        guard isSafe(path), isSafe(root) else { return false }
        let candidate = URL(fileURLWithPath: path).standardizedFileURL.path
        let parent = URL(fileURLWithPath: root).standardizedFileURL.path
        return candidate.hasPrefix(parent + "/")
    }

    static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    static func bytes(at path: String) -> Int64? {
        guard isSafe(path) else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]) else { return nil }
        if values.isRegularFile == true {
            guard let allocated = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]) else { return nil }
            if let bytes = allocated.totalFileAllocatedSize { return Int64(bytes) }
            if let bytes = allocated.fileAllocatedSize { return Int64(bytes) }
            if let bytes = allocated.fileSize { return Int64(bytes) }
            return nil
        }
        var enumerationFailed = false
        guard values.isDirectory == true,
              let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [],
                errorHandler: { _, _ in
                    enumerationFailed = true
                    return false
                }
              )
        else { return nil }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            guard let properties = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return nil }
            if properties.isSymbolicLink == true {
                enumerator.skipDescendants()
                return nil
            }
            guard properties.isRegularFile == true else { continue }
            guard let size = bytes(at: item.path) else { return nil }
            let (next, overflow) = total.addingReportingOverflow(size)
            if overflow { return nil }
            total = next
        }
        return enumerationFailed ? nil : total
    }
}

func jsonObject(at path: String) -> [String: Any]? {
    guard FileSafety.isSafe(path),
          let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let object = try? JSONSerialization.jsonObject(with: data),
          let dictionary = object as? [String: Any]
    else { return nil }
    return dictionary
}

func sessionDate(_ value: Any?) -> Date? {
    switch value {
    case let number as NSNumber:
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let seconds = number.doubleValue
        guard seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds < 100_000_000_000 ? seconds : seconds / 1_000)
    case let text as String:
        if let number = Double(text) { return sessionDate(NSNumber(value: number)) }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        let sqlite = DateFormatter()
        sqlite.locale = Locale(identifier: "en_US_POSIX")
        sqlite.timeZone = TimeZone(secondsFromGMT: 0)
        sqlite.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return sqlite.date(from: text)
    default:
        return nil
    }
}
