// AuditLayoutFixtures.swift
//
// The storage, audit reads and cross-port events of PostgreSQLAuditLayoutTests
// (PostgreSQLAuditLayoutTests.swift).

import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Foundation
import PersistenceKit
import SubstrateTypes
import Testing

extension PostgreSQLAuditLayoutTests {
    static let schema = SchemaDeclaration(
        kitID: "PostgresAuditLayout",
        version: 1,
        tables: [TableDeclaration(name: "audit_layout_items", columns: [.text("label")], primaryKey: ["label"])])

    func makeStorage(_ url: String) -> PostgreSQLStorage {
        PostgreSQLStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .postgresql(connectionString: url, poolSize: 2)))
    }

    /// Runs `body` against a storage and closes it on every path, including when
    /// `body` throws. A pool dropped without `close()` aborts the whole test
    /// process ("PostgresConnection deinitialized before being closed"), which
    /// turns one failing test into a lost run with no result for any test.
    func withStorage<T>(
        _ url: String, _ body: (PostgreSQLStorage) async throws -> T
    ) async throws -> T {
        let storage = makeStorage(url)
        let result: T
        do {
            result = try await body(storage)
        } catch {
            await storage.close()
            throw error
        }
        await storage.close()
        return result
    }

    /// Every field of each event, for comparison (`AuditEvent` carries tuples
    /// and is not `Equatable`).
    func fields(_ events: [AuditEvent]) -> [String] {
        events.map { e in
            "\(e.eventID) \(e.estateUuid) \(e.rowId) \(e.hlc.physicalTime)/\(e.hlc.logicalCount)/\(e.hlc.nodeID) "
                + "\(e.verb) \(String(describing: e.beforeBitmaps)) \(e.afterBitmaps) "
                + "\(String(describing: e.beforeLatticeAnchor.map { ($0.udcCode, $0.qidPointer) })) "
                + "\(e.afterLatticeAnchor.udcCode)/\(e.afterLatticeAnchor.qidPointer) \(e.actor) \(String(describing: e.reason))"
        }
    }

    func auditColumns(_ url: String) async throws -> [String] {
        try await PostgreSQLTestDatabase.strings("""
            SELECT column_name::text || ':' || data_type::text FROM information_schema.columns
            WHERE table_schema = 'moot' AND table_name = '_storagekit_audit' ORDER BY column_name
            """, in: url)
    }

    /// Event `k` (1-based) of the cross-port run, built from the same values
    /// on both ports. Odd events are written by one port, even ones by the other.
    static func crossPortEvent(_ k: Int64) -> AuditEvent {
        let even = k % 2 == 0
        return AuditEvent(
            eventID: UUID(uuid: (0xE0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, UInt8(k))),
            estateUuid: UUID(uuid: (0xE5, 0xE5, 0xE5, 0xE5, 0xE5, 0xE5, 0xE5, 0xE5,
                                    0xE5, 0xE5, 0xE5, 0xE5, 0xE5, 0xE5, 0xE5, 0xE5)),
            rowId: UUID(uuid: (0xA0, 1, 2, 3, 4, 5, 0x46, 7, 0x88, 9, 10, 11, 12, 13, 14, 15)),
            hlc: HLC(physicalTime: 1_760_000_000_000 + k, logicalCount: Int32(k), nodeID: Int32(k) - 3),
            verb: even ? "update" : "store",
            beforeBitmaps: even ? (k, k + 1, k + 2) : nil,
            afterBitmaps: (10 * k, 10 * k + 1, 10 * k + 2),
            beforeLatticeAnchor: even ? LatticeAnchor(udcCode: UInt64(100 * k), qidPointer: UInt64(1000 * k)) : nil,
            afterLatticeAnchor: LatticeAnchor(udcCode: UInt64(100 * k + 1), qidPointer: UInt64(1000 * k + 1)),
            actor: even ? "swift" : "rust",
            reason: even ? nil : "step \(k)")
    }
}
