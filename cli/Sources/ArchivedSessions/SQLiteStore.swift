import Foundation
import SQLite3

enum SQLiteValue: Equatable {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)
    case data(Data)

    var text: String? {
        switch self {
        case .text(let value): value
        case .integer(let value): String(value)
        case .double(let value): String(value)
        case .data(let value): String(decoding: value, as: UTF8.self)
        case .null: nil
        }
    }
}

enum SQLiteStoreError: LocalizedError {
    case open(String)
    case prepare(String)
    case bind
    case step(String)

    var errorDescription: String? {
        switch self {
        case .open(let message), .prepare(let message), .step(let message): message
        case .bind: "Could not bind SQLite query parameters"
        }
    }
}

final class SQLiteStore {
    let path: String
    private var handle: OpaquePointer?

    init(path: String, readOnly: Bool = true) throws {
        guard FileSafety.isSafe(path) else { throw SQLiteStoreError.open("Unsafe database path: \(path)") }
        self.path = path
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            handle = nil
            throw SQLiteStoreError.open("\(path): \(message)")
        }
        if !readOnly { sqlite3_busy_timeout(handle, 8_000) }
    }

    deinit { sqlite3_close(handle) }

    func columns(table: String) throws -> Set<String> {
        let rows = try query("PRAGMA table_info(\(quotedIdentifier(table)))")
        return Set(rows.compactMap { $0["name"]?.text })
    }

    func tableExists(_ table: String) throws -> Bool {
        let rows = try query(
            "SELECT 1 AS present FROM sqlite_master WHERE type = 'table' AND name = ?",
            bindings: [.text(table)]
        )
        return !rows.isEmpty
    }

    func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [[String: SQLiteValue]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepare(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in bindings.enumerated() {
            let position = Int32(index + 1)
            let status: Int32
            switch value {
            case .null:
                status = sqlite3_bind_null(statement, position)
            case .integer(let number):
                status = sqlite3_bind_int64(statement, position, number)
            case .double(let number):
                status = sqlite3_bind_double(statement, position, number)
            case .text(let text):
                guard text.utf8.count <= Int(Int32.max) else { throw SQLiteStoreError.bind }
                status = text.utf8CString.withUnsafeBufferPointer { bytes in
                    sqlite3_bind_text(statement, position, bytes.baseAddress, Int32(bytes.count - 1), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            case .data(let data):
                status = data.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(statement, position, bytes.baseAddress, Int32(data.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            }
            guard status == SQLITE_OK else { throw SQLiteStoreError.bind }
        }
        var output: [[String: SQLiteValue]] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else {
                throw SQLiteStoreError.step(String(cString: sqlite3_errmsg(handle)))
            }
            var row: [String: SQLiteValue] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index))
                row[name] = Self.value(statement: statement, index: index)
            }
            output.append(row)
        }
        return output
    }

    func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
        _ = try query(sql, bindings: bindings)
    }

    var changes: Int {
        Int(sqlite3_changes(handle))
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private static func value(statement: OpaquePointer?, index: Int32) -> SQLiteValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_NULL:
            return .null
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return .double(sqlite3_column_double(statement, index))
        case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(statement, index))
            guard count > 0, let bytes = sqlite3_column_blob(statement, index) else { return .data(Data()) }
            return .data(Data(bytes: bytes, count: count))
        default:
            guard let text = sqlite3_column_text(statement, index) else { return .text("") }
            let count = Int(sqlite3_column_bytes(statement, index))
            return .text(String(decoding: UnsafeBufferPointer(start: text, count: count), as: UTF8.self))
        }
    }

    private func quotedIdentifier(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

func sqliteDate(_ value: SQLiteValue?) -> Date? {
    guard let value else { return nil }
    switch value {
    case .integer(let number):
        return sessionDate(NSNumber(value: number))
    case .double(let number):
        return sessionDate(NSNumber(value: number))
    case .text(let text):
        return sessionDate(text)
    case .data(let data):
        return sessionDate(String(decoding: data, as: UTF8.self))
    case .null:
        return nil
    }
}
