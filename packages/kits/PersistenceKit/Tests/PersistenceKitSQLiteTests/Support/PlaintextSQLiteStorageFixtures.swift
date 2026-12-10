// PlaintextSQLiteStorageFixtures.swift
// Setup shared by several suites of this target: a SQLite store on a file, with no encryption.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

/// A SQLite store on the file at `url`, opened with no encryption.
func makePlaintextSQLiteStorage(_ url: URL) throws -> SQLiteStorage {
    try SQLiteStorage(configuration: EstateConfiguration(
        estateID: UUID(),
        backend: .sqlite(url: url, busyTimeout: 5.0)))
}
