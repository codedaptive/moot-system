// TestSupport.swift
//
// Shared setup for this folder's tests: the control-row fixtures of the
// monitoring migration race tests and the first-call latch of the lifecycle tests.

import Foundation
import SQLCipher
import Testing

func setMigrationRows(at url: URL, source: String) throws {
    let db = try openGatedRawConnection(url.path)
    defer { sqlite3_close(db) }
    let sql = """
        UPDATE control SET value = '0' WHERE key = 'monitoring';
        UPDATE control SET value = '\(source)' WHERE key = 'monitoring_source';
        """
    try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
}

func migrationRows(at url: URL) throws -> [String: String] {
    let db = try openGatedRawConnection(url.path)
    defer { sqlite3_close(db) }
    var statement: OpaquePointer?
    try #require(sqlite3_prepare_v2(db, "SELECT key, value FROM control", -1, &statement, nil) == SQLITE_OK)
    defer { sqlite3_finalize(statement) }
    var rows: [String: String] = [:]
    var result = sqlite3_step(statement)
    while result == SQLITE_ROW {
        let key = try #require(sqlite3_column_text(statement, 0))
        let value = try #require(sqlite3_column_text(statement, 1))
        rows[String(cString: key)] = String(cString: value)
        result = sqlite3_step(statement)
    }
    try #require(result == SQLITE_DONE)
    return rows
}

actor FirstCallLatch {
    private var remaining: Int
    private var waiter: CheckedContinuation<Void, Never>?

    init(count: Int) { remaining = count }

    func completed() {
        remaining -= 1
        if remaining == 0 { waiter?.resume(); waiter = nil }
    }

    func wait() async {
        if remaining == 0 { return }
        await withCheckedContinuation { waiter = $0 }
    }
}
