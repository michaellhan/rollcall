import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct SQLiteError: Error, CustomStringConvertible {
    let code: Int32
    let message: String
    var description: String { "SQLite error \(code): \(message)" }
}

/// A small wrapper over the system SQLite. Not thread-safe: own it from one actor.
final class SQLite {
    private var db: OpaquePointer?

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            throw SQLiteError(code: rc, message: message)
        }
        try exec("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
    }

    deinit { sqlite3_close(db) }

    func userVersion() throws -> Int {
        try query("PRAGMA user_version") { $0.int(0) }.first ?? 0
    }

    func setUserVersion(_ version: Int) throws {
        try exec("PRAGMA user_version = \(version)")
    }

    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        guard rc == SQLITE_OK else {
            let message = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw SQLiteError(code: rc, message: message)
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw lastError(rc) }
        return Statement(stmt: stmt, owner: self)
    }

    func run(_ sql: String, _ args: [Any?] = []) throws {
        let statement = try prepare(sql)
        try statement.run(args)
    }

    func query<T>(_ sql: String, _ args: [Any?] = [], _ map: (Row) throws -> T) throws -> [T] {
        let statement = try prepare(sql)
        try statement.bind(args)
        var out: [T] = []
        while try statement.step() {
            out.append(try map(Row(stmt: statement.stmt)))
        }
        return out
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    fileprivate func lastError(_ rc: Int32) -> SQLiteError {
        SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(db)))
    }
}

final class Statement {
    let stmt: OpaquePointer
    private unowned let owner: SQLite

    fileprivate init(stmt: OpaquePointer, owner: SQLite) {
        self.stmt = stmt
        self.owner = owner
    }

    deinit { sqlite3_finalize(stmt) }

    /// Binds positional arguments: nil, Bool, Int, Int64, Double, Date (unix seconds) or String.
    func bind(_ args: [Any?]) throws {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        for (i, arg) in args.enumerated() {
            let index = Int32(i + 1)
            let rc: Int32
            switch arg {
            case nil: rc = sqlite3_bind_null(stmt, index)
            case let v as Bool: rc = sqlite3_bind_int64(stmt, index, v ? 1 : 0)
            case let v as Int: rc = sqlite3_bind_int64(stmt, index, Int64(v))
            case let v as Int64: rc = sqlite3_bind_int64(stmt, index, v)
            case let v as Double: rc = sqlite3_bind_double(stmt, index, v)
            case let v as Date: rc = sqlite3_bind_double(stmt, index, v.timeIntervalSince1970)
            case let v as String: rc = sqlite3_bind_text(stmt, index, v, -1, SQLITE_TRANSIENT)
            default: preconditionFailure("Unsupported SQLite argument of type \(type(of: arg!))")
            }
            guard rc == SQLITE_OK else { throw owner.lastError(rc) }
        }
    }

    /// Returns true while there is a row to read.
    func step() throws -> Bool {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return true }
        if rc == SQLITE_DONE { return false }
        throw owner.lastError(rc)
    }

    func run(_ args: [Any?]) throws {
        try bind(args)
        while try step() {}
    }
}

struct Row {
    let stmt: OpaquePointer

    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
    func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
    func optionalDouble(_ i: Int32) -> Double? { isNull(i) ? nil : double(i) }
    func optionalText(_ i: Int32) -> String? { isNull(i) ? nil : text(i) }
    func date(_ i: Int32) -> Date? { isNull(i) ? nil : Date(timeIntervalSince1970: double(i)) }
}
