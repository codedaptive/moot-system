// sqliteConnectionLog.swift
//
// The module's shared connection logger.

import MootProductIdentity
import OSLog

// Internal so sibling files in PersistenceKitSQLite (e.g. SQLiteBackend+QueryRowsSkipCorrupt.swift)
// can share the same logger without a second OSLog allocation.
let sqliteConnectionLog = Logger(subsystem: MootProductIdentity.Logging.subsystem, category: "PersistenceKitSQLite.Connection")
