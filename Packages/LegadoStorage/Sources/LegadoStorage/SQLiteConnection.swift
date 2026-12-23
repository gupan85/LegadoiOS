import Foundation
import SQLite3

public enum StorageError: Error, LocalizedError, Sendable {
    case open(String)
    case execute(String)
    case decode(String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .open(let m): "打开数据库失败：\(m)"
        case .execute(let m): "数据库执行失败：\(m)"
        case .decode(let m): "数据解码失败：\(m)"
        case .notFound(let m): "记录不存在：\(m)"
        }
    }
}

/// 极薄的 SQLite3 封装：同步 API，只在 `LegadoStore` actor 内使用。
final class SQLiteConnection {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, db != nil else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if db != nil { sqlite3_close(db) }
            throw StorageError.open(message)
        }
        try exec("PRAGMA foreign_keys = ON;")
        try exec("PRAGMA journal_mode = WAL;")
        try exec("PRAGMA synchronous = NORMAL;")
    }

    deinit {
        if db != nil { sqlite3_close(db) }
    }

    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "code \(rc)"
            if let err { sqlite3_free(err) }
            throw StorageError.execute(message)
        }
    }

    func run(_ sql: String, _ params: [SQLValue] = []) throws {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw StorageError.execute(errorMessage())
        }
    }

    func query(_ sql: String, _ params: [SQLValue] = []) throws -> [[String: SQLValue]] {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var rows: [[String: SQLValue]] = []
        let count = sqlite3_column_count(stmt)
        var names: [String] = []
        names.reserveCapacity(Int(count))
        for i in 0..<count {
            names.append(String(cString: sqlite3_column_name(stmt, i)))
        }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                var row: [String: SQLValue] = [:]
                for i in 0..<count {
                    switch sqlite3_column_type(stmt, i) {
                    case SQLITE_INTEGER: row[names[Int(i)]] = .int(sqlite3_column_int64(stmt, i))
                    case SQLITE_FLOAT: row[names[Int(i)]] = .double(sqlite3_column_double(stmt, i))
                    case SQLITE_TEXT: row[names[Int(i)]] = .text(String(cString: sqlite3_column_text(stmt, i)))
                    case SQLITE_NULL: row[names[Int(i)]] = .null
                    default: row[names[Int(i)]] = .null
                    }
                }
                rows.append(row)
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw StorageError.execute(errorMessage())
            }
        }
        return rows
    }

    func lastInsertRowID() -> Int64 {
        db.map { sqlite3_last_insert_rowid($0) } ?? 0
    }

    func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE;")
        do {
            try body()
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    private func prepare(_ sql: String, _ params: [SQLValue]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StorageError.execute(errorMessage())
        }
        for (index, value) in params.enumerated() {
            let pos = Int32(index + 1)
            switch value {
            case .null: sqlite3_bind_null(stmt, pos)
            case .int(let v): sqlite3_bind_int64(stmt, pos, v)
            case .double(let v): sqlite3_bind_double(stmt, pos, v)
            case .text(let v): sqlite3_bind_text(stmt, pos, v, -1, transient)
            }
        }
        return stmt
    }

    private func errorMessage() -> String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown sqlite error"
    }
}

public enum SQLValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)

    public var string: String? {
        if case .text(let s) = self { return s }
        return nil
    }

    public var int: Int64? {
        if case .int(let i) = self { return i }
        return nil
    }
}
