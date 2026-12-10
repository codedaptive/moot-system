// SQLiteConnection+BusyTimeout.swift
//
// The busy timeout every open sets through the C API, before any SQL runs.

import Foundation
import SQLCipher
import PersistenceKit

extension SQLiteConnection {

    /// Set `seconds` (as `busyTimeoutMilliseconds(_:)`) as the busy timeout of
    /// `handle` through `sqlite3_busy_timeout`. This installs the busy handler
    /// through the C API and runs no SQL, so every later lock wait on the
    /// connection, `PRAGMA journal_mode = WAL` included, waits up to the timeout
    /// for a lock another connection holds, while `PRAGMA key` stays the
    /// connection's first statement. A non-OK result throws `backendError`
    /// reading `"<failurePrefix>: setting the busy timeout failed: <errstr>; rc=<rc>"`;
    /// the caller closes the handle.
    static func setBusyTimeout(_ seconds: TimeInterval, on handle: OpaquePointer, failurePrefix: String) throws {
        let rc = sqlite3_busy_timeout(handle, busyTimeoutMilliseconds(seconds))
        guard rc == SQLITE_OK else {
            throw StorageError.backendError(
                underlying: "\(failurePrefix): setting the busy timeout failed: \(String(cString: sqlite3_errstr(rc))); rc=\(rc)")
        }
    }
}
