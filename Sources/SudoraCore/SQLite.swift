import Foundation
import SQLite3

final class SQLite {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func optionalInt(_ i: Int32) -> Int64? { sqlite3_column_type(statement, i) == SQLITE_NULL ? nil : int(i) }
        func bool(_ i: Int32) -> Bool { int(i) != 0 }
        func double(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
        func optionalText(_ i: Int32) -> String? { sqlite3_column_text(statement, i).map { String(cString: $0) } }
        func text(_ i: Int32) -> String { optionalText(i) ?? "" }
        func data(_ i: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, i) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, i)))
        }
    }

    private var handle: OpaquePointer?

    init(path: String) throws {
        guard sqlite3_open(path, &handle) == SQLITE_OK else { throw failure() }
        sqlite3_busy_timeout(handle, 5000)
    }

    deinit { sqlite3_close_v2(handle) }

    private func failure() -> Failure {
        Failure(errorDescription: "The mail on this Mac could not be read or saved. " + String(cString: sqlite3_errmsg(handle)))
    }

    var lastID: Int64 { sqlite3_last_insert_rowid(handle) }

    func script(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    func run(_ sql: String, _ values: Any?...) throws {
        _ = try query(sql, values) { _ in }
    }

    func rows<T>(_ sql: String, _ values: Any?..., map: (Row) throws -> T) throws -> [T] {
        try query(sql, values, map)
    }

    private func query<T>(_ sql: String, _ values: [Any?], _ map: (Row) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            switch value {
            case nil: sqlite3_bind_null(statement, index)
            case let value as String: sqlite3_bind_text(statement, index, value, -1, transient)
            case let value as Bool: sqlite3_bind_int(statement, index, value ? 1 : 0)
            case let value as Double: sqlite3_bind_double(statement, index, value)
            case let value as Data:
                _ = value.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(value.count), transient) }
            case let value as any BinaryInteger: sqlite3_bind_int64(statement, index, Int64(value))
            default: throw Failure(errorDescription: "Unsupported value.")
            }
        }
        var result: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append(try map(Row(statement: statement)))
            case SQLITE_DONE: return result
            default: throw failure()
            }
        }
    }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try script("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try script("COMMIT")
            return result
        } catch {
            try? script("ROLLBACK")
            throw error
        }
    }
}
