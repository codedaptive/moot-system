// PostgreSQLBackend+ApplySchema.swift
//
// PostgreSQLBackend schema application on open.
// Over 150 lines: applySchema is one function, kept whole.

import Foundation
import SubstrateTypes
import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

extension PostgreSQLBackend {

    /// Create the meta table, refuse an audit table with the hlc_packed layout
    /// (SPEC B-10, ruling R-35) unless the schema is the audit-layout ladder,
    /// whose hop converts it, create `_storagekit_audit` and its indices when the
    /// table is not in that layout (SPEC I-7, "Before the ladder"), add the
    /// `before_lattice_qid` and `after_lattice_qid` columns an older Rust
    /// PostgreSQL layout lacks, and drop its `_storagekit_audit_row_hlc` index
    /// if present (SPEC B-10), create the append-only trigger function, check
    /// for a ladder hole before user-table DDL, create the declared tables
    /// inside the first pending hop (or directly if there is none), publish
    /// each committed layout, then create declared indices, on `conn`, which
    /// holds the open lock.
    func applySchema(_ schema: SchemaDeclaration, connection conn: PostgresConnection) async throws {
        // Bootstrap meta table.
        try await conn.executeSimple("""
            CREATE TABLE IF NOT EXISTS "_storagekit_meta" (
              "key" TEXT PRIMARY KEY,
              "value" TEXT NOT NULL
            )
            """, logger: logger)

        // An audit table with the packed layout (a packed `hlc_packed`
        // column, ruling R-35) is refused for every kit but the audit-layout
        // ladder: the ladder's hop is the conversion, so it must open the
        // table to run that hop. Any other kit would write into the packed
        // layout, so it is refused and the table is left unchanged.
        let packedLayoutProbe = try await conn.executeParameterized("""
            SELECT 1 FROM information_schema.columns WHERE table_schema = current_schema()
            AND table_name = '_storagekit_audit' AND column_name = 'hlc_packed'
            """, bindings: [], logger: logger)
        var packedLayout = false
        for try await _ in packedLayoutProbe { packedLayout = true }
        if packedLayout && schema.kitID != PostgreSQLStorage.auditLayoutKitID {
            throw StorageError.backendUnavailable(reason: Self.auditPackedLayoutRefusal)
        }

        // The audit table exists after every open, before the ladder. The
        // ladder's open on a packed table skips it: the indices name columns
        // the packed layout lacks, and the ladder's hop creates them.
        // `_storagekit_audit_row_hlc` is the index on ("row_id", "hlc") that
        // the Rust PostgreSQL layout created before audit order moved to the
        // split HLC columns; dropping it leaves "hlc" indexed only in the
        // primary key (SPEC B-10), as Rust's open does. Open also adds the
        // "before_lattice_qid" and "after_lattice_qid" columns an older Rust
        // PostgreSQL audit table lacks. These ALTERs go here and not in
        // ensureAuditTable, which also runs on the lazy audit path without a
        // layout check: the packed hop renames "before_qid" and "after_qid"
        // to these names, so a packed table must not have them beforehand.
        if !packedLayout {
            try await Self.ensureAuditTable(conn, logger: logger)
            try await conn.executeSimple(
                #"ALTER TABLE "_storagekit_audit" ADD COLUMN IF NOT EXISTS "before_lattice_qid" BIGINT"#,
                logger: logger)
            try await conn.executeSimple(
                #"ALTER TABLE "_storagekit_audit" ADD COLUMN IF NOT EXISTS "after_lattice_qid" BIGINT NOT NULL DEFAULT 0"#,
                logger: logger)
            try await conn.executeSimple(#"DROP INDEX IF EXISTS "_storagekit_audit_row_hlc""#, logger: logger)
        }

        // Shared append-only trigger function (idempotent). Created
        // once; every append-only table attaches a trigger to it.
        try await conn.executeSimple(PostgreSQLSchemaEmitter.appendOnlyFunctionSQL, logger: logger)

        // Check the kit's stored version before any user-table or trigger DDL.
        // Bookkeeping and the shared trigger function may already exist, but a
        // hole must not leave a new declared table behind.
        let current = try await readSchemaVersion(kitID: schema.kitID, connection: conn)
        if schema.ladderHasHole(atStoredVersion: current) {
            throw schema.ladderHoleError(atStoredVersion: current)
        }

        // New declared tables and their triggers belong to the first pending
        // hop, so a failure of that hop rolls them back too. With no pending hop,
        // creation runs on open or migrate. Declared indices wait until after the ladder.
        func createDeclaredTables() async throws {
            for table in schema.tables {
                try await conn.executeSimple(PostgreSQLSchemaEmitter.createTableSQL(table), logger: logger)
                for stmt in PostgreSQLSchemaEmitter.appendOnlyTriggerStatements(table) {
                    try await conn.executeSimple(stmt, logger: logger)
                }
            }
        }

        // Apply pending migrations scoped to this kit's version.
        // Both the per-kit key ("schema_version:<kitID>") and the global key
        // ("schema_version") are kept current so the no-arg currentSchemaVersion()
        // returns a meaningful value. The global key holds the maximum version
        // written by any kit that has opened on this storage instance.
        let pending = schema.migrations
            .filter { $0.fromVersion >= current && $0.toVersion <= schema.version }
            .sorted(by: { $0.fromVersion < $1.fromVersion })
        if pending.isEmpty { try await createDeclaredTables() }
        // Registered layouts seed the fold unchanged. Unregistered tables are
        // seeded inside the first hop after CREATE IF NOT EXISTS, restricted to
        // physical columns: an older table may exist on disk in a fresh instance.
        var committedTables = schemaDeclaration?.tables ?? []
        for (index, m) in pending.enumerated() {
            try await conn.executeSimple("BEGIN", logger: logger)
            do {
                if index == 0 {
                    try await createDeclaredTables()
                    for table in schema.tables where !committedTables.contains(where: { $0.name == table.name }) {
                        // Resolve the quoted name on the migration connection's
                        // search path, including generated but not dropped columns.
                        let rows = try await conn.executeParameterized(
                            "SELECT attname::text AS name FROM pg_attribute WHERE attrelid = to_regclass($1) AND attnum > 0 AND NOT attisdropped",
                            bindings: [.text(SQLQuoting.identifier(table.name))], logger: logger)
                        var present = Set<String>()
                        for try await row in rows {
                            present.insert(try row.makeRandomAccess()["name"].decode(String.self, context: .default))
                        }
                        committedTables.append(TableDeclaration(
                            name: table.name, columns: table.columns.filter { present.contains($0.name) },
                            primaryKey: table.primaryKey, uniqueConstraints: table.uniqueConstraints,
                            generatedColumns: table.generatedColumns.filter { present.contains($0.name) },
                            appendOnly: table.appendOnly, hashable: table.hashable))
                    }
                }
                for op in m.operations {
                    try await applyOperation(op, schema: schema, connection: conn)
                }
                try await writeSchemaVersion(m.toVersion, kitID: schema.kitID, connection: conn)
                // Update global key to the running maximum across all kits.
                let globalCurrent = try await readSchemaVersion(connection: conn)
                if m.toVersion > globalCurrent {
                    try await writeSchemaVersion(m.toVersion, key: "schema_version", connection: conn)
                }
                try await conn.executeSimple("COMMIT", logger: logger)
            } catch {
                try? await conn.executeSimple("ROLLBACK", logger: logger)
                throw StorageError.migrationFailed(version: m.toVersion, reason: "\(error)")
            }
            // A later hop can fail without undoing this COMMIT. Publish its
            // resulting tables now, without the uncommitted hops' layout changes.
            committedTables = foldingTableDeclarations(committedTables, operations: m.operations)
            let registered = schemaDeclaration ?? schema
            schemaDeclaration = SchemaDeclaration(
                kitID: registered.kitID, version: registered.version, tables: committedTables,
                indices: registered.indices, migrations: registered.migrations
            )
        }
        // Record the declared version when the ladder ends below it, or
        // there is none: the SQLite runners use the same rule.
        if current < schema.version,
           try await readSchemaVersion(kitID: schema.kitID, connection: conn) < schema.version {
            try await writeSchemaVersion(schema.version, kitID: schema.kitID, connection: conn)
            let globalCurrent = try await readSchemaVersion(connection: conn)
            if schema.version > globalCurrent {
                try await writeSchemaVersion(schema.version, key: "schema_version", connection: conn)
            }
        }

        // Declared indices come last, after the ladder and the version stamp,
        // and run on every open, including a reopen at the declared version.
        // An index, or a partial index's predicate, may name a column that a
        // ladder hop adds; PostgreSQL refuses an index created before that
        // column exists, with "column does not exist", and the open fails.
        for idx in schema.indices {
            try await conn.executeSimple(try PostgreSQLSchemaEmitter.createIndexSQL(idx, schema: schema), logger: logger)
        }
    }
}
