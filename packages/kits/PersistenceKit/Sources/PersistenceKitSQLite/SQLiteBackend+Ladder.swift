// SQLiteBackend+Ladder.swift
//
// The backend's ladder column check and replay.

import Foundation
import SQLCipher
import PersistenceKit
import EstateEncryption
import SubstrateTypes

extension SQLiteBackend {
    /// The columns the ladder adds from `fromVersion` up that this file does
    /// not have. Empty on a healthy estate. The ledger row says which
    /// version was stamped; this says whether the objects behind it exist,
    /// which is the question a repair has to ask.
    func missingLadderColumns(schema: SchemaDeclaration, fromVersion: Int) throws -> [LadderColumn] {
        try schema.ladderColumns(fromVersion: fromVersion).filter {
            try !columnExists(table: $0.table, column: $0.column)
        }
    }

    /// Replay every hop from `fromVersion` up in one transaction without
    /// touching the ledger: the repair for an estate stamped current while
    /// a hop was skipped. Every operation the runner applies is idempotent
    /// (addColumn and dropColumn probe first; DDL is IF NOT EXISTS), so a
    /// hop the estate already carries is a no-op and a replay that dies
    /// midway can simply run again.
    func replayLadder(schema: SchemaDeclaration, fromVersion: Int) throws {
        try validateTableDeclarations(from: schema)
        let hops = schema.ladderHops(fromVersion: fromVersion)
        do {
            // One transaction, nested as a SAVEPOINT inside the caller's own
            // open transaction (`inOneStepTransaction`).
            try inOneStepTransaction {
                for hop in hops {
                    for op in hop.operations {
                        try applyOperation(op, schema: schema)
                    }
                }
            }
        } catch {
            throw StorageError.migrationFailed(
                version: schema.version,
                reason: "ladder replay from \(fromVersion): \(error)"
            )
        }
        registerTableDeclarations(from: schema, recordTransactionUndo: true)
    }
}
