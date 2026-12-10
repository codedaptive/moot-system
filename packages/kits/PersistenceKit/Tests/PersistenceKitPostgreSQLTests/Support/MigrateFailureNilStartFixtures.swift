// MigrateFailureNilStartFixtures.swift
//
// The K-643 seed and nil-start layouts and the ladder projection
// of PostgreSQLMigrateFailureDeclarationsTests (PostgreSQLMigrateFailureDeclarationsTests.swift).

import Foundation
import PersistenceKit
@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Testing

extension PostgreSQLMigrateFailureDeclarationsTests {
    /// The kit that seeds `records` for K-643 (a). It is not the target, so the
    /// target's ledger row stays absent until its own open.
    static let seedKitID = "PGSeedKit"

    /// The index the K-643 target declares. PostgreSQL creates declared indices only
    /// after the ladder succeeds, so a failed ladder leaves it uncreated, while the
    /// registry, which copies the target's indices on the first publish, still holds it.
    static let recordsNameIndex = IndexDeclaration(
        name: "records_name_idx", table: "records", columns: ["name"])

    /// The K-643 seed: `records` at the base layout, created by `seedKitID` at version 1.
    static func seedLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: seedKitID, version: 1, tables: [baseRecords],
            migrations: [Migration(fromVersion: 0, toVersion: 1, operations: [])])
    }

    /// The K-643 target: a nil start at version 3 with one index. Hop 1 to 2 adds
    /// `ref_id`. Hop 2 to 3 adds `score`, which backfills, then `tag`, which cannot be
    /// added NOT NULL with no default to a populated `records` (K-631). On an empty
    /// `records` the same ladder succeeds. The hop-1 CREATE does not reach here,
    /// because `records` already exists in case (a).
    static func nilStartLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 3, tables: [laterRecords], indices: [recordsNameIndex],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [
                    .addColumn(table: "records", column: .uuid("ref_id", nullable: true)),
                ]),
                Migration(fromVersion: 2, toVersion: 3, operations: [
                    .addColumn(table: "records", column: scoreColumn),
                    .addColumn(table: "records", column: .uuid("tag")),
                ]),
            ])
    }

    /// A migration ladder as "from->to" strings in declaration order. Schema types are
    /// not Equatable, so a comparison of the ladder goes through this projection.
    static func ladder(_ migrations: [Migration]) -> [String] {
        migrations.map { "\($0.fromVersion)->\($0.toVersion)" }
    }
}
