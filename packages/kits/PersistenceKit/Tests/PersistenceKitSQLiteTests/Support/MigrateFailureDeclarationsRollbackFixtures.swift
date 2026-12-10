// MigrateFailureDeclarationsRollbackFixtures.swift
// MigrateFailureDeclarationsSQLiteTests setup: the error that rolls a transaction block back.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    /// Thrown inside a transaction block to roll the block back.
    struct Rollback: Error {}
}
