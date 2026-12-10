// SQLiteBackend+ApplyMigrations.swift
//
// The backend's migration application for one schema.

import Foundation
import SQLCipher
import PersistenceKit
import EstateEncryption
import SubstrateTypes

extension SQLiteBackend {
    func applyMigrations(_ schema: SchemaDeclaration) throws {
        // Check the whole package before DDL without publishing any entry. A
        // refusal or failed first hop must leave declarations and owners intact;
        // each committed hop can then publish its resulting layout.
        try validateTableDeclarations(from: schema)

        // migrate(to:) also supports a fresh file without open(schema:), so it
        // bootstraps its own ledger. Bookkeeping and the audit-table steps
        // below may precede a hole refusal; user tables, triggers and declared
        // indices must not.
        try connection.exec(SQLiteSchema.migrationsTableSQL)
        try normalizeLegacyMigrationTimestamps(now: Date(), replacingIntegerZero: false)
        // The audit table steps run here, once per open or migrate, since
        // migrate may run on a file that was never opened. A long-name audit
        // table first gets the short layout, before any other audit step
        // reads or extends it. Then the audit table is created if absent, so
        // migrate on a file with none leaves an empty one. An existing table
        // gets `reason` and the three full-precision HLC columns with their
        // backfill, loses its packed-column indexes and gains the
        // chronological ones.
        try convertLongNameAuditTable()
        try connection.exec(SQLiteSchema.auditTableSQL)
        try addAuditReasonIfAbsent()
        try addAuditHLCColumnsAndBackfill()
        try dropPackedAuditIndexes()
        try createAuditChronoIndexes()
        let current = try currentSchemaVersion(kitID: schema.kitID)
        // A stored version inside the ladder without a hop starting at it must
        // not be stamped current with skipped objects missing. Refuse after
        // bookkeeping and the audit-table steps but before any user table,
        // trigger or declared index changes.
        if current < schema.version, schema.ladderHasHole(atStoredVersion: current) {
            throw schema.ladderHoleError(atStoredVersion: current)
        }

        let pending = current < schema.version ? schema.migrations
            .filter { $0.fromVersion >= current && $0.toVersion <= schema.version }
            .sorted(by: { $0.fromVersion < $1.fromVersion }) : []
        // CREATE TABLE IF NOT EXISTS supplies the final layout only for tables
        // not yet on disk. With a pending hop, creation belongs to that first
        // hop's transaction level, so its failure also removes those tables and
        // triggers. Without a hop, preserve creation on open or migrate.
        func createDeclaredTables() throws {
            for table in schema.tables {
                try connection.exec(SQLiteSchema.createTable(table))
                for trigger in SQLiteSchema.appendOnlyTriggers(table) {
                    try connection.exec(trigger)
                }
            }
        }
        if pending.isEmpty { try createDeclaredTables() }

        // Registered layouts seed the fold unchanged. Unregistered tables are
        // seeded inside the first hop after CREATE IF NOT EXISTS, restricted to
        // physical columns: an older table may exist on disk in a fresh instance.
        // Other kits' shared entries retain their owners in registration below.
        var committedTables = tableDeclarations.values
            .filter { $0.kitID == schema.kitID }.map(\.table)
            .sorted { $0.name < $1.name }

        if current < schema.version {
            // One transaction per hop (`inOneStepTransaction`): its own
            // BEGIN..COMMIT, or a SAVEPOINT when the calling task's transaction is
            // open, so an owner's migrate inside its block nests inside it.
            for (index, migration) in pending.enumerated() {
                do {
                    try inOneStepTransaction {
                        if index == 0 {
                            try createDeclaredTables()
                            for table in schema.tables where !committedTables.contains(where: { $0.name == table.name }) {
                                if let registered = tableDeclarations[table.name] {
                                    committedTables.append(registered.table)
                                    continue
                                }
                                // table_xinfo includes generated columns, so a newly
                                // created table retains its complete declared layout.
                                let probe = try connection.prepare("PRAGMA table_xinfo(\(SQLQuoting.identifier(table.name)))")
                                defer { probe.finalize() }
                                var present = Set<String>()
                                while try probe.step() {
                                    if let name = probe.columnText(1) { present.insert(name) }
                                }
                                committedTables.append(TableDeclaration(
                                    name: table.name, columns: table.columns.filter { present.contains($0.name) },
                                    primaryKey: table.primaryKey, uniqueConstraints: table.uniqueConstraints,
                                    generatedColumns: table.generatedColumns.filter { present.contains($0.name) },
                                    appendOnly: table.appendOnly, hashable: table.hashable))
                            }
                        }
                        for op in migration.operations {
                            try applyOperation(op, schema: schema)
                        }
                        try recordSchemaVersion(kitID: schema.kitID, version: migration.toVersion)
                    }
                } catch {
                    throw StorageError.migrationFailed(
                        version: migration.toVersion,
                        reason: "\(error)"
                    )
                }
                // Publish only after this level commits. An owner's outer
                // rollback must still undo these writes, including table drops.
                committedTables = foldingTableDeclarations(committedTables, operations: migration.operations)
                registerTableDeclarations(from: SchemaDeclaration(
                    kitID: schema.kitID, version: migration.toVersion,
                    tables: committedTables, migrations: [migration]
                ), recordTransactionUndo: true)
            }

            // Record the schema version even if no migrations were defined.
            let final = try currentSchemaVersion(kitID: schema.kitID)
            if final < schema.version {
                try recordSchemaVersion(kitID: schema.kitID, version: schema.version)
            }
        }

        // Declared indices come last, on every successful exit, including a
        // reopen at the current version (the ladder block above is skipped
        // there, so an index declared after the first open is created on that
        // reopen). An index, or a partial index's predicate, may name a column
        // that a ladder hop adds; created before the hop, it would fail the open.
        for index in schema.indices {
            try connection.exec(try SQLiteSchema.createIndex(index))
        }
        registerTableDeclarations(from: schema, recordTransactionUndo: true)
    }
}
