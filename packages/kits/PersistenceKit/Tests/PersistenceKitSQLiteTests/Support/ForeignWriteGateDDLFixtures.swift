// ForeignWriteGateDDLFixtures.swift
// ForeignWriteGateTests setup: the DDL entry points and the cases eachDDLCallWaitsAlone runs.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
@testable import PersistenceKitSQLite
@testable import PersistenceKitInMemory
import PersistenceKitTestSupport

extension ForeignWriteGateTests {

    /// Each DDL entry point, issued ALONE from another task while A's
    /// transaction is open, waits for A to end and survives A's rollback. One
    /// call per case, because only the first of several sequential calls from
    /// one task meets the open transaction.
    enum DDLCall: String, CaseIterable, Sendable {
        case open, migrate, renameSchemaKit, replayLadder, createDataset, dropDataset, mergeShard
    }

    static let ddlCases: [(GateBackend, DDLCall)] = GateBackend.allCases.flatMap { backend in
        DDLCall.allCases.compactMap { call in
            // replayLadder and mergeShard are SQLite entry points; InMemory has neither.
            backend == .inMemory && (call == .replayLadder || call == .mergeShard) ? nil : (backend, call)
        }
    }
}
