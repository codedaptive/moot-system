// InMemoryStateActor+SchemaMigration.swift
//
// Schema open and migration on the state actor.

import Foundation
import PersistenceKit
import SubstrateTypes

extension InMemoryStateActor {
    func openSchema(_ schema: SchemaDeclaration) async throws {
        let counted = await admitWrite()
        defer { if counted { writeFinished() } }
        // The caller validated SQL identifiers and the kit ID; the ledger exists
        // from here on, even when the kit is current or the schema is at version 0 and
        // applyMigrationsInner records nothing.
        ensureLedger()
        // Gate on the per-kit version so a second kit opening on this storage
        // does not skip migration because another kit's migration advanced the
        // global schemaVersion counter above this kit's target version.
        let kitCurrent = state.kitSchemaVersions?[schema.kitID] ?? 0
        if kitCurrent < schema.version {
            try applyMigrationsInner(schema)
        }
        // Also when the kit is current and the ladder is skipped: a declared
        // index new to this schema is registered on a populated table.
        registerDeclaredIndexes(schema)
        state.schemaDeclaration = schema
    }

    func applyMigrations(_ schema: SchemaDeclaration) async throws {
        let counted = await admitWrite()
        defer { if counted { writeFinished() } }
        // migrate(to:) on a never-opened storage creates the ledger, as the SQL
        // backends bootstrap theirs; the caller validated the table names.
        ensureLedger()
        try applyMigrationsInner(schema)
        registerDeclaredIndexes(schema)
    }

    /// Registers each of `schema.indices` on its table, after the ladder has
    /// run, so the table's index covers the declared columns. An index whose
    /// table does not exist is skipped. A registration this schema does not
    /// list is kept: only a `.dropIndex` hop unregisters one. The table's
    /// index is rebuilt only when its indexed-column set changes, so opening
    /// again with the same declarations rebuilds nothing.
    private func registerDeclaredIndexes(_ schema: SchemaDeclaration) {
        for index in schema.indices {
            state.tables[index.table]?.registerIndex(name: index.name, columns: index.columns)
        }
    }

    /// Run `schema`'s pending hops against the state (SPEC I-7, I-7a, S-59).
    ///
    /// A ladder hole is refused before any state changes, so the refusal has
    /// nothing to restore. Declared tables that do not exist are created before
    /// the first pending hop. When the call's first pending hop fails, the state
    /// it held at entry is restored, so the tables this call created go with the
    /// hop. When a later hop fails, the state from that hop's start is restored
    /// and the earlier hops of the call keep their layouts, as every backend's
    /// committed-hop registration does (S-89). Each restore holds whether or not
    /// the caller catches the error inside a transaction and commits.
    private func applyMigrationsInner(_ schema: SchemaDeclaration) throws {
        // Per-kit version is the source of truth for the migration gate.
        // The global `schemaVersion` is updated in parallel so the no-arg
        // `currentSchemaVersion()` still returns a sensible value (the max
        // across all kits that have opened on this storage instance). Both
        // callers have made the ledger present (`ensureLedger`) before this runs.
        let kitCurrent = state.kitSchemaVersions?[schema.kitID] ?? 0
        // Refused before any state change, as the SQL runners refuse it before
        // any user-table DDL.
        if schema.ladderHasHole(atStoredVersion: kitCurrent) {
            throw schema.ladderHoleError(atStoredVersion: kitCurrent)
        }
        let pending = schema.migrations
            .filter { $0.fromVersion >= kitCurrent && $0.toVersion <= schema.version }
            .sorted(by: { $0.fromVersion < $1.fromVersion })
        // The restore point for a failure of the first pending hop: the state at
        // entry, taken before the declared tables are created. It is taken only
        // when a hop will run: without one, nothing after the table creation can
        // fail.
        var entryRestorePoint: InMemoryState? = pending.isEmpty ? nil : state
        for table in schema.tables {
            if state.tables[table.name] == nil {
                state.tables[table.name] = InMemoryTable(declaration: table)
            }
        }
        for migration in pending {
            // The first hop restores the entry state; each later hop restores
            // its own start, which keeps the hops of this call that completed.
            let restorePoint = entryRestorePoint ?? state
            entryRestorePoint = nil
            do {
                for op in migration.operations {
                    try applyOperation(op, toVersion: migration.toVersion)
                }
                state.kitSchemaVersions?[schema.kitID] = migration.toVersion
                state.schemaVersion = max(state.schemaVersion, migration.toVersion)
            } catch {
                state = restorePoint
                throw error
            }
        }
        if (state.kitSchemaVersions?[schema.kitID] ?? 0) < schema.version {
            state.kitSchemaVersions?[schema.kitID] = schema.version
            state.schemaVersion = max(state.schemaVersion, schema.version)
        }
    }
}
