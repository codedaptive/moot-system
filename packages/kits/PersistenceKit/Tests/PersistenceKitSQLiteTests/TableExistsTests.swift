// TableExistsTests.swift
//
// `Storage.tableExists(_:)` on SQLite. Each case pins one rule, in the order
// the call applies them:
//   1. the name is validated first: a bad name throws invalidIdentifier;
//   2. a `_storagekit_` name is refused as invalidQuery. SQLite folds ASCII case
//      on lookup, so the refusal is ASCII case-insensitive here;
//   3. the lookup reads `main.sqlite_master` only, with the name bound and matched
//      NOCASE, so a temp table of the same name is not seen;
//   4. true only for a base table. A view or an index of the name is false. A
//      closed connection throws backendError and is never reported as false;
//   5. independent of declarations: a declared table that is physically absent is
//      false. A physical table no declaration names is true.

import Foundation
import PersistenceKit
import PersistenceKitInMemory
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SubstrateTypes
import Testing

@Suite(.persistenceScratchDirectory)
struct TableExistsSQLiteTests {

    /// A table the schema declares is found after open.
    @Test func presentDeclaredTableIsTrue() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema())
        let present = try await storage.tableExists("t")
        #expect(present)
        await storage.close()
    }

    /// A name nothing creates is not found on a freshly opened store.
    @Test func absentNameIsFalse() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema())
        let absent = try await storage.tableExists("nope")
        #expect(!absent)
        await storage.close()
    }

    /// A later hop of kit `tx` drops `t` and declares nothing, so the name is gone
    /// from the catalog.
    @Test func droppedByAMigrationIsFalse() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema())
        try await storage.migrate(to: tableExistsTxSchema(version: 2, tables: [], migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "t")]),
        ]))
        let dropped = try await storage.tableExists("t")
        #expect(!dropped)
        await storage.close()
    }

    /// A `.custom` hop creates `raw_t`, which no declaration names. The catalog
    /// holds it, so it is found.
    @Test func presentButUndeclaredTableIsTrue() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema(migrations: [
            Migration(fromVersion: 0, toVersion: 1, operations: [
                .custom(sqlite: "CREATE TABLE raw_t (id TEXT PRIMARY KEY)", postgresql: nil),
            ]),
        ]))
        let undeclared = try await storage.tableExists("raw_t")
        #expect(undeclared)
        await storage.close()
    }

    /// Kit `tx` declares `t`. Kit `other` then drops it in its own hop. The drop is
    /// not checked against the owning kit, so `t` is gone while the `tx` declaration
    /// stays registered. Existence follows the catalog, not the declaration.
    @Test func declaredButDroppedByAnotherKitIsFalse() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema())
        try await storage.migrate(to: SchemaDeclaration(kitID: "other", version: 1, tables: [], migrations: [
            Migration(fromVersion: 0, toVersion: 1, operations: [.dropTable(name: "t")]),
        ]))
        let absent = try await storage.tableExists("t")
        #expect(!absent)
        await storage.close()
    }

    /// A view of the name is catalogued but is not a base table, so the answer is
    /// false. The raw catalog read confirms the view exists.
    @Test func viewIsFalse() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let storage = try makePlaintextSQLiteStorage(url)
        try await storage.open(schema: tableExistsTxSchema(migrations: [
            Migration(fromVersion: 0, toVersion: 1, operations: [
                .custom(sqlite: "CREATE VIEW v AS SELECT 1 AS x", postgresql: nil),
            ]),
        ]))
        let kind = try catalogType(named: "v", at: url)
        #expect(kind == "view", "the view must exist for the check to mean anything; catalog type \(kind ?? "none")")
        let view = try await storage.tableExists("v")
        #expect(!view)
        await storage.close()
    }

    /// An index named like a column of `t` is catalogued but is not a table, so the
    /// answer is false. The raw catalog read confirms the index exists.
    @Test func indexNameIsFalse() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let storage = try makePlaintextSQLiteStorage(url)
        try await storage.open(schema: tableExistsTxSchema(indices: [
            IndexDeclaration(name: "ix_t_n", table: "t", columns: ["n"]),
        ]))
        let kind = try catalogType(named: "ix_t_n", at: url)
        #expect(kind == "index", "the index must exist for the check to mean anything; catalog type \(kind ?? "none")")
        let index = try await storage.tableExists("ix_t_n")
        #expect(!index)
        await storage.close()
    }

    /// SQLite folds ASCII case on lookup, so `T` finds `t`. PostgreSQL and InMemory
    /// match exactly; their suites pin that.
    @Test func nameIsCaseFoldedOnSQLite() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema())
        let folded = try await storage.tableExists("T")
        #expect(folded)
        await storage.close()
    }

    /// Each name fails validation before any SQL runs, and the error carries the
    /// name unchanged.
    @Test func invalidIdentifiersThrowInvalidIdentifier() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema())
        for name in ["a.b", "", "x;--"] {
            let error = await thrownStorageError { _ = try await storage.tableExists(name) }
            #expect(error == StorageError.invalidIdentifier(name: name), "name \(name)")
        }
        await storage.close()
    }

    /// The `_storagekit_` prefix is refused, and SQLite refuses it in any ASCII case.
    @Test func reservedPrefixIsRefusedInAnyASCIICase() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema())
        for name in ["_storagekit_meta", "_STORAGEKIT_meta"] {
            let error = await thrownStorageError { _ = try await storage.tableExists(name) }
            #expect(error == StorageError.invalidQuery(detail: "reserved table name: \(name)"), "name \(name)")
        }
        await storage.close()
    }

    /// After `close()` the catalog read fails. The failure is backendError, never a
    /// false answer.
    @Test func closedConnectionThrowsBackendErrorNotFalse() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema())
        await storage.close()
        let error = await thrownStorageError { _ = try await storage.tableExists("t") }
        switch error {
        case .backendError?:
            break
        default:
            Issue.record("tableExists after close: expected backendError, got \(String(describing: error))")
        }
    }

    /// A temp table named `s` lives on the connection, not in `main`. The lookup
    /// reads `main.sqlite_master` only, so `s` is not found. A shard attached for a
    /// bulk write cannot be observed from a test; the temp table stands in for it,
    /// since both live in a catalog other than `main`.
    @Test func tempTableIsNotSeenInMain() async throws {
        let storage = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await storage.open(schema: tableExistsTxSchema(tables: [], migrations: [
            Migration(fromVersion: 0, toVersion: 1, operations: [
                .custom(sqlite: "CREATE TEMP TABLE s (id TEXT PRIMARY KEY)", postgresql: nil),
            ]),
        ]))
        let temp = try await storage.tableExists("s")
        #expect(!temp)
        await storage.close()
    }
}

/// Both forwarding wrappers answer with the inner store's answer, for
/// `tableExists` and `auditTableExists`. A wrapper that did not forward would
/// throw featureGated instead.
@Suite(.persistenceScratchDirectory)
struct TableExistsWrapperTests {

    @Test func faultingStorageForwardsTableExists() async throws {
        let inner = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await inner.open(schema: tableExistsTxSchema())
        let wrapped = FaultingStorage(wrapping: inner, cell: FaultCell(table: "none"))
        let present = try await wrapped.tableExists("t")
        let absent = try await wrapped.tableExists("nope")
        #expect(present)
        #expect(!absent)
        await inner.close()
    }

    @Test func blockHandleOnlyStorageForwardsTableExists() async throws {
        let inner = try makePlaintextSQLiteStorage(PersistenceScratchDirectory.url("estate.sqlite"))
        try await inner.open(schema: tableExistsTxSchema())
        let wrapped = BlockHandleOnlyStorage(wrapping: inner)
        let present = try await wrapped.tableExists("t")
        let absent = try await wrapped.tableExists("nope")
        #expect(present)
        #expect(!absent)
        await inner.close()
    }

    /// Over an InMemory store with one audit append, whose audit table is
    /// materialized, so each wrapper must answer true.
    @Test(arguments: AuditForwardingWrapper.allCases)
    func auditTableExistsIsForwardedByTestWrappers(_ wrapper: AuditForwardingWrapper) async throws {
        let inner = InMemoryStorage(configuration: EstateConfiguration(estateID: UUID(), backend: .inMemory))
        try await inner.auditLog.append(AuditEvent(
            eventID: UUID(), estateUuid: UUID(), rowId: UUID(),
            hlc: HLC(physicalTime: 1_000, logicalCount: 0, nodeID: 1), verb: "capture",
            beforeBitmaps: nil, afterBitmaps: (1, 2, 4),
            beforeLatticeAnchor: nil, afterLatticeAnchor: LatticeAnchor(udcCode: 0), actor: "test"))
        #expect(try await wrapper.wrap(inner).auditTableExists())
    }
}
