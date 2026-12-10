// PostgreSQLBackend+ArchiveCatalog.swift
//
// The archive's catalog reads: estate-ID relations and free archived names.

import PersistenceKit
@preconcurrency import PostgresNIO

/// The archive's order: source schema, then source name, compared byte for
/// byte. Swift's String ordering is Unicode-aware, which is not the order a
/// second port reproduces, so the UTF-8 bytes are compared.
private func sourceOrder(_ x: SourceRelation, _ y: SourceRelation) -> Bool {
    let xs = Array(x.schema.utf8)
    let ys = Array(y.schema.utf8)
    if xs != ys { return xs.lexicographicallyPrecedes(ys) }
    return Array(x.name.utf8).lexicographicallyPrecedes(Array(y.name.utf8))
}

extension PostgreSQLBackend {
    /// Every relation of every estate-ID schema, in the archive's order. The
    /// schema filter runs in Swift, on the same predicate the tests use, so
    /// the SQL needs no pattern that could drift from it.
    func estateIDRelations(_ conn: PostgresConnection) async throws -> [SourceRelation] {
        let rows = try await conn.executeParameterized("""
            SELECT n.nspname::text AS schema_name, c.relname::text AS relation_name,
                   c.relkind::text AS relkind,
                   EXISTS (SELECT 1 FROM pg_depend d
                            WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid
                              AND d.deptype IN ('a', 'i')) AS owned
              FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE c.relkind IN ('r', 'p', 'v', 'm', 'S', 'f', 'i', 'I')
            """, bindings: [], logger: logger)
        // Read every row before filtering, so the rows are drained before any
        // later statement runs on this connection.
        var all: [SourceRelation] = []
        for try await row in rows {
            let access = row.makeRandomAccess()
            all.append(SourceRelation(
                schema: try access["schema_name"].decode(String.self, context: .default),
                name: try access["relation_name"].decode(String.self, context: .default),
                relkind: try access["relkind"].decode(String.self, context: .default),
                owned: try access["owned"].decode(Bool.self, context: .default)))
        }
        return all
            .filter { isEstateIDSchemaName($0.schema) }
            .sorted(by: sourceOrder)
    }

    /// The archived name of a relation: `a_` plus the md5 of its dotted name,
    /// computed by the server. The server computes it so both ports produce
    /// the same name for the same relation. The name is 34 characters, well
    /// inside PostgreSQL's 63-byte identifier limit, so the `_2` and `_3`
    /// suffixes have room.
    func archivedBaseName(_ relation: SourceRelation, _ conn: PostgresConnection) async throws -> String {
        let rows = try await conn.executeParameterized(
            "SELECT 'a_' || md5($1) AS archived_name",
            bindings: [.text("\(relation.schema).\(relation.name)")],
            logger: logger)
        var names: [String] = []
        for try await row in rows {
            names.append(try row.makeRandomAccess()["archived_name"].decode(String.self, context: .default))
        }
        guard let name = names.first else {
            throw StorageError.backendError(underlying: "md5 returned no row")
        }
        return name
    }

    /// The first candidate that neither the archive schema nor the source
    /// schema holds as a relation or as a type, and whose array type name
    /// (`_` + the candidate) neither holds either: the base, then `base_2`,
    /// `base_3`, and so on. A type counts as well as a relation. Renaming a
    /// table renames its row type and its array type, and moving the table into
    /// an archive that already holds a type of either name fails, so the
    /// candidate must be skipped.
    func firstFreeName(base: String, sourceSchema: String, _ conn: PostgresConnection) async throws -> String {
        var candidate = base
        var suffix = 1
        while try await isNameTaken(candidate, sourceSchema: sourceSchema, conn) {
            suffix += 1
            candidate = "\(base)_\(suffix)"
        }
        return candidate
    }

    /// True when a relation or a type named `name` exists in the archive schema
    /// or in `sourceSchema`, or when a type named `_` + `name` does. A table or
    /// view brings two types with it: a row type named like the relation, and
    /// an array type named `_` + the relation's name. Moving the relation under
    /// a name whose row type or array type name is already held fails, and
    /// would fail again on every retry. Both type names are read by the one
    /// query, as `$3` and `'_' || $3`.
    private func isNameTaken(_ name: String, sourceSchema: String, _ conn: PostgresConnection) async throws -> Bool {
        let count = try await conn.executeCountingReturnedRows("""
            SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname::text IN ($1, $2) AND c.relname::text = $3
            UNION ALL
            SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
             WHERE n.nspname::text IN ($1, $2) AND t.typname::text IN ($3, '_' || $3)
            """, bindings: [
                .text(PostgreSQLStorage.archiveSchemaName),
                .text(sourceSchema),
                .text(name),
            ], logger: logger)
        return count > 0
    }
}
