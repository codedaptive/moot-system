// SQLiteConformanceTests.swift
// Runs the full ConformanceRunner fixture suite against SQLite, and each row-key
// fixture (settled rule S-55, V1 to V6, and the B-11 cases) as its own test so a failure names the fixture.

import Testing
import Foundation
import PersistenceKit
@testable import PersistenceKitSQLite
import PersistenceKitConformance
import PersistenceKitTestSupport

@Suite(.persistenceScratchDirectory)
struct SQLiteConformanceTests {
    /// A runner over a fresh SQLite estate file in the running case's scratch directory.
    private func makeRunner() -> ConformanceRunner {
        ConformanceRunner(backendName: "SQLite", marker: { storage, change in
            guard let storage = storage as? SQLiteStorage else {
                Issue.record("Unexpected conformance backend")
                return
            }
            let registry = await storage.backend.observerRegistry
            registry?.notify(change)
        }) {
            let file = PersistenceScratchDirectory.url("estate.sqlite")
            return try SQLiteStorage(configuration: EstateConfiguration(
                estateID: UUID(),
                backend: .sqlite(url: file)
            ))
        }
    }

    @Test func allFixtures() async throws {
        try await makeRunner().runAll()
    }

    // Row-key parity (S-55). The fixtures live in ConformanceRunner, which says what each one covers.

    @Test func noKeyRowIdInsertUpdateDeleteShareOneKey() async throws {
        try await makeRunner().noKeyRowIdInsertUpdateDeleteShareOneKey()
    }

    @Test func noKeyDuplicateRowIdInsertsBothKeyedByRowId() async throws {
        try await makeRunner().noKeyDuplicateRowIdInsertsBothKeyedByRowId()
    }

    @Test func noKeyUpsertKeysFromRowId() async throws {
        try await makeRunner().noKeyUpsertKeysFromRowId()
    }

    @Test func noKeyUndecodableRowIdInsertMintsKey() async throws {
        try await makeRunner().noKeyUndecodableRowIdInsertMintsKey()
    }

    @Test func noKeyNoRowIdKeepsS45Rule() async throws {
        try await makeRunner().noKeyNoRowIdKeepsS45Rule()
    }

    // The B-11 cases beyond V1 to V6: post-update key, composite key, undecodable row_id, and upserts.

    @Test func updateCarriesPostUpdateKey() async throws {
        try await makeRunner().updateCarriesPostUpdateKey()
    }

    @Test func compositeKeyKeysFromFirstColumn() async throws {
        try await makeRunner().compositeKeyKeysFromFirstColumn()
    }

    @Test func noKeyUndecodableRowIdUpdateAndDeleteRecordNoChange() async throws {
        try await makeRunner().noKeyUndecodableRowIdUpdateAndDeleteRecordNoChange()
    }

    @Test func noKeyUpsertWithoutRowIdKeysFromStoredRowId() async throws {
        try await makeRunner().noKeyUpsertWithoutRowIdKeysFromStoredRowId()
    }

    @Test func noKeyUpsertOverUndecodableStoredRowIdRecordsNoChange() async throws {
        try await makeRunner().noKeyUpsertOverUndecodableStoredRowIdRecordsNoChange()
    }

    @Test func noKeyUpsertWritingUndecodableRowIdKeysFromStoredRowId() async throws {
        try await makeRunner().noKeyUpsertWritingUndecodableRowIdKeysFromStoredRowId()
    }

    @Test func upsertThatChangesNothingRecordsNoChange() async throws {
        try await makeRunner().upsertThatChangesNothingRecordsNoChange()
    }

    @Test func upsertWithIdenticalValuesStillRecordsChange() async throws {
        try await makeRunner().upsertWithIdenticalValuesStillRecordsChange()
    }
}
