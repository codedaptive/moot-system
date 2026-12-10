// PostgreSQLAuditLayoutTests+CrossPort.swift
//
// PostgreSQLAuditLayoutTests: the ladder hop's shared SQL fixture and Swift's turn in the
// cross-port run (PostgreSQLAuditLayoutTests.swift holds the suite and its traits).
// The fixture case reads a file relative to #filePath, so this file stays in the target's top folder.

import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Foundation
import PersistenceKit
import SubstrateTypes
import Testing

extension PostgreSQLAuditLayoutTests {
    /// The ladder hop's PostgreSQL text is the shared fixture, byte for byte. The
    /// Rust port holds the same text as the literal `AUDIT_PACKED_LAYOUT_CONVERSION`
    /// and its own test reads this file and compares, so both ports run one
    /// statement. The fixture file has no trailing newline, but an editor may add
    /// one; the fixture rule, the same in both ports' tests, drops ONE trailing
    /// "\n" if present and then compares exactly. No server needed.
    @Test func ladderHopSQLIsTheConformanceFixture() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../Conformance/postgres_audit_layout_conversion.sql")
            .standardizedFileURL
        let file = try String(contentsOf: url, encoding: .utf8)
        // Unicode scalars, not Characters: a trailing "\r\n" is one Character,
        // and the rule drops just the "\n", as Rust's `strip_suffix('\n')` does.
        let fixture = file.unicodeScalars.last == "\n" ? String(file.unicodeScalars.dropLast()) : file

        let ladder = PostgreSQLStorage.auditLayoutLadder()
        #expect(PostgreSQLStorage.auditLayoutKitID == "persistence-kit-audit")
        #expect(ladder.kitID == PostgreSQLStorage.auditLayoutKitID)
        #expect(ladder.version == 1)
        #expect(ladder.tables.isEmpty, "the ladder declares no tables")
        #expect(ladder.migrations.count == 1)
        let hop = try #require(ladder.migrations.first)
        #expect(hop.fromVersion == 0 && hop.toVersion == 1)
        #expect(hop.operations.count == 1, "the hop is one custom operation")
        guard case .custom(let sqlite, let postgresql)? = hop.operations.first else {
            Issue.record("the hop's operation is a custom operation")
            return
        }
        #expect(sqlite == nil, "the SQLite side has no hop")
        #expect(postgresql == fixture, "the PostgreSQL hop text is the shared fixture")
    }

    // MARK: - Cross-port: one database, the two ports in turn


    /// Swift's turn in the cross-port run. `PK_AUDIT_CROSS_URL` names the
    /// shared database and `PK_AUDIT_CROSS_STEP` the step (2 or 4): the estate
    /// must hold exactly events 1..step-1, in HLC order and by row; then Swift
    /// appends event `step`. Without the variables it does nothing.
    @Test func crossPortAuditStep() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["PK_AUDIT_CROSS_URL"], let stepText = env["PK_AUDIT_CROSS_STEP"],
              let step = Int64(stepText) else { return }
        #expect(step % 2 == 0, "Swift takes the even steps")
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.schema)
            let expected = (1..<step).map(Self.crossPortEvent)
            #expect(fields(try await storage.auditLog.iterate(after: nil, rowID: nil, limit: 100)) == fields(expected))
            if let first = expected.first {
                #expect(fields(try await storage.auditLog.eventsForRow(first.rowId)) == fields(expected))
                #expect(fields(try await storage.auditLog.iterate(after: first.hlc, rowID: nil, limit: 100))
                        == fields(Array(expected.dropFirst())))
            }
            try await storage.auditLog.append(Self.crossPortEvent(step))
        }
    }
}
