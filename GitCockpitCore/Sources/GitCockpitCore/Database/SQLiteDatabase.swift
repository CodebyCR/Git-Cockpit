//
//  SQLiteDatabase.swift
//  GitCockpitCore
//
//  Thin, thread-safe wrapper around the system SQLite3 library.
//

import Foundation
import SQLite3

public enum SQLiteError: LocalizedError {
    case open(String)
    case prepare(String, sql: String)
    case step(String, sql: String)
    case migration(String)

    public var errorDescription: String? {
        switch self {
        case .open(let message): "SQLite open failed: \(message)"
        case .prepare(let message, let sql): "SQLite prepare failed: \(message) (\(sql))"
        case .step(let message, let sql): "SQLite step failed: \(message) (\(sql))"
        case .migration(let message): "Database migration failed: \(message)"
        }
    }
}

public enum SQLiteValue: Equatable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
}

/// A value that can be bound to a statement parameter.
public protocol SQLiteConvertible {
    var sqliteValue: SQLiteValue { get }
}

extension Int64: SQLiteConvertible { public var sqliteValue: SQLiteValue { .integer(self) } }
extension Int: SQLiteConvertible { public var sqliteValue: SQLiteValue { .integer(Int64(self)) } }
extension Double: SQLiteConvertible { public var sqliteValue: SQLiteValue { .real(self) } }
extension String: SQLiteConvertible { public var sqliteValue: SQLiteValue { .text(self) } }
extension Bool: SQLiteConvertible { public var sqliteValue: SQLiteValue { .integer(self ? 1 : 0) } }
extension Date: SQLiteConvertible { public var sqliteValue: SQLiteValue { .real(timeIntervalSince1970) } }
extension SQLiteValue: SQLiteConvertible { public var sqliteValue: SQLiteValue { self } }
extension Optional: SQLiteConvertible where Wrapped: SQLiteConvertible {
    public var sqliteValue: SQLiteValue { self?.sqliteValue ?? .null }
}

/// One result row, addressed by column name.
public struct SQLiteRow {
    let values: [String: SQLiteValue]

    public subscript(_ column: String) -> SQLiteValue { values[column] ?? .null }

    public func int64(_ column: String) -> Int64? {
        switch self[column] {
        case .integer(let value): value
        case .real(let value): Int64(value)
        case .text(let value): Int64(value)
        case .null: nil
        }
    }

    public func double(_ column: String) -> Double? {
        switch self[column] {
        case .integer(let value): Double(value)
        case .real(let value): value
        case .text(let value): Double(value)
        case .null: nil
        }
    }

    public func string(_ column: String) -> String? {
        switch self[column] {
        case .text(let value): value
        case .integer(let value): String(value)
        case .real(let value): String(value)
        case .null: nil
        }
    }

    public func date(_ column: String) -> Date? {
        double(column).map(Date.init(timeIntervalSince1970:))
    }
}

private let sqliteTransient = unsafe unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// The raw SQLite handles never leave this class: every statement is prepared, stepped and finalized
/// inside one locked call, so callers only see Swift values.
@safe
public final class SQLiteDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    /// Guarded by `lock`.
    private var transactionDepth = 0
    public let path: String

    /// - Parameter path: File path or `":memory:"`.
    public init(path: String) throws {
        self.path = path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard unsafe sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = unsafe handle.map { unsafe String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            unsafe sqlite3_close(handle)
            throw SQLiteError.open(message)
        }

        unsafe sqlite3_busy_timeout(handle, 5_000)
        registerSearchKeyFunction()
        try execute("PRAGMA foreign_keys = ON;")
        if path != ":memory:" {
            // WAL lets the app and the MCP CLI read and write concurrently.
            try execute("PRAGMA journal_mode = WAL;")
        }
    }

    deinit {
        unsafe sqlite3_close(handle)
    }

    /// `search_key(text)` in SQL: `SearchKey.make`, so queries can match "Git Cockpit" against "Git-Cockpit".
    private func registerSearchKeyFunction() {
        unsafe sqlite3_create_function_v2(handle, "search_key", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, arguments in
            guard let value = unsafe arguments?[0], unsafe sqlite3_value_type(value) != SQLITE_NULL,
                  let text = unsafe sqlite3_value_text(value) else {
                unsafe sqlite3_result_null(context)
                return
            }
            unsafe sqlite3_result_text(context, SearchKey.make(String(cString: text)), -1, sqliteTransient)
        }, nil, nil, nil)
    }

    // MARK: Execution

    /// Executes one or more statements without parameters.
    public func execute(_ sql: String) throws {
        try locked {
            var error: UnsafeMutablePointer<CChar>?
            guard unsafe sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
                let message = unsafe error.map { unsafe String(cString: $0) } ?? errorMessage
                unsafe sqlite3_free(error)
                throw SQLiteError.step(message, sql: sql)
            }
        }
    }

    /// Executes a single statement; returns the number of changed rows.
    @discardableResult
    public func run(_ sql: String, _ arguments: [any SQLiteConvertible] = []) throws -> Int {
        try locked {
            let statement = unsafe try prepare(sql, arguments)
            defer { unsafe sqlite3_finalize(statement) }

            let result = unsafe sqlite3_step(statement)
            guard result == SQLITE_DONE || result == SQLITE_ROW else {
                throw SQLiteError.step(errorMessage, sql: sql)
            }
            return Int(unsafe sqlite3_changes(handle))
        }
    }

    public func query(_ sql: String, _ arguments: [any SQLiteConvertible] = []) throws -> [SQLiteRow] {
        try locked {
            let statement = unsafe try prepare(sql, arguments)
            defer { unsafe sqlite3_finalize(statement) }

            var rows: [SQLiteRow] = []
            while true {
                let result = unsafe sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw SQLiteError.step(errorMessage, sql: sql) }

                var values: [String: SQLiteValue] = [:]
                for index in unsafe 0..<sqlite3_column_count(statement) {
                    let name = unsafe String(cString: sqlite3_column_name(statement, index))
                    values[name] = unsafe column(statement, index)
                }
                rows.append(SQLiteRow(values: values))
            }
            return rows
        }
    }

    /// Row id of the last insert on this connection. Only meaningful while the lock is held across
    /// the insert, i.e. inside `transaction`; elsewhere use `insert(_:_:)`.
    public var lastInsertRowID: Int64 {
        locked { unsafe sqlite3_last_insert_rowid(handle) }
    }

    /// Executes an INSERT and returns the new row id. Both happen under the lock, so an insert
    /// from another thread on this connection cannot slip in between.
    @discardableResult
    public func insert(_ sql: String, _ arguments: [any SQLiteConvertible] = []) throws -> Int64 {
        try locked {
            try run(sql, arguments)
            return unsafe sqlite3_last_insert_rowid(handle)
        }
    }

    /// Runs several reads inside one `BEGIN DEFERRED … COMMIT`, so they see a single consistent
    /// state even while another thread or process commits in between. Nested calls just run `body`.
    public func read<T>(_ body: () throws -> T) throws -> T {
        try locked {
            guard transactionDepth == 0 else { return try body() }
            try execute("BEGIN DEFERRED;")
            transactionDepth += 1
            defer { transactionDepth -= 1 }
            do {
                let result = try body()
                try execute("COMMIT;")
                return result
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
    }

    /// Runs `body` inside `BEGIN IMMEDIATE … COMMIT`, rolling back on error.
    /// Nested calls use savepoints, so store methods can be combined in one transaction.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try locked {
            let depth = transactionDepth
            let savepoint = "sp\(depth)"
            try execute(depth == 0 ? "BEGIN IMMEDIATE;" : "SAVEPOINT \(savepoint);")
            transactionDepth += 1
            defer { transactionDepth -= 1 }
            do {
                let result = try body()
                try execute(depth == 0 ? "COMMIT;" : "RELEASE \(savepoint);")
                return result
            } catch {
                try? execute(depth == 0 ? "ROLLBACK;" : "ROLLBACK TO \(savepoint); RELEASE \(savepoint);")
                throw error
            }
        }
    }

    public var userVersion: Int {
        get throws { Int(try query("PRAGMA user_version;").first?.int64("user_version") ?? 0) }
    }

    /// Changes whenever *another* connection commits — used to notice MCP edits.
    public func dataVersion() -> Int64 {
        (try? query("PRAGMA data_version;").first?.int64("data_version")) ?? 0
    }

    // MARK: Private

    private var errorMessage: String {
        unsafe String(cString: sqlite3_errmsg(handle))
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func prepare(_ sql: String, _ arguments: [any SQLiteConvertible]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard unsafe sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw SQLiteError.prepare(errorMessage, sql: sql)
        }

        for (offset, argument) in arguments.enumerated() {
            let index = Int32(offset + 1)
            switch argument.sqliteValue {
            case .null: unsafe sqlite3_bind_null(statement, index)
            case .integer(let value): unsafe sqlite3_bind_int64(statement, index, value)
            case .real(let value): unsafe sqlite3_bind_double(statement, index, value)
            case .text(let value): unsafe sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
            }
        }
        return unsafe statement
    }

    private func column(_ statement: OpaquePointer?, _ index: Int32) -> SQLiteValue {
        switch unsafe sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: .integer(unsafe sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: .real(unsafe sqlite3_column_double(statement, index))
        case SQLITE_NULL: .null
        default: unsafe sqlite3_column_text(statement, index).map { .text(unsafe String(cString: $0)) } ?? .null
        }
    }
}
