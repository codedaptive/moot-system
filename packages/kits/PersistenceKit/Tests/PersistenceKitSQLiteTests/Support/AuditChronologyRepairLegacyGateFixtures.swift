// AuditChronologyRepairLegacyGateFixtures.swift
// AuditChronologyRepairTests setup: legacy-layout gate argument types.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    /// One supplied `now`, as epoch milliseconds, and the exact stamp the sentinels take from it.
    /// The two vectors sit on either side of the epoch.
    struct TimestampVector: Sendable, CustomTestStringConvertible {
        let nowMilliseconds: Int64
        let stamp: String

        var testDescription: String { stamp }

        static let all: [TimestampVector] = [
            TimestampVector(nowMilliseconds: 1_700_000_000_123, stamp: "2023-11-14T22:13:20.123Z"),
            TimestampVector(nowMilliseconds: -1, stamp: "1969-12-31T23:59:59.999Z"),
        ]
    }

    /// The estate an epoch-gate case runs against: the damaged legacy estate, or a healthy one
    /// written by the ordinary open path.
    enum EpochGateEstate: Sendable {
        case damaged
        case healthy
    }

    /// One supplied `now` that formats to the canonical epoch, with the estate it is given.
    struct EpochGateCase: Sendable, CustomTestStringConvertible {
        let name: String
        let estate: EpochGateEstate
        let now: Date

        var testDescription: String { name }

        /// The exact epoch, and a submillisecond instant that the formatter rounds down to the
        /// epoch. The submillisecond instant is nonzero, so a raw zero check cannot refuse it.
        static let all: [EpochGateCase] = [
            EpochGateCase(name: "damaged estate, exact epoch", estate: .damaged,
                          now: ISO8601.date(epochMilliseconds: 0)),
            EpochGateCase(name: "damaged estate, submillisecond epoch", estate: .damaged,
                          now: Date(timeIntervalSince1970: 0.0001)),
            EpochGateCase(name: "healthy estate, exact epoch", estate: .healthy,
                          now: ISO8601.date(epochMilliseconds: 0)),
            EpochGateCase(name: "healthy estate, submillisecond epoch", estate: .healthy,
                          now: Date(timeIntervalSince1970: 0.0001)),
        ]
    }

    /// Where the forced abort lands in the rollback gate: the table whose BEFORE UPDATE trigger
    /// raises, and the message it raises. The pairs match the Rust port's rollback gate.
    struct AbortSite: Sendable, CustomTestStringConvertible {
        let table: String
        let message: String

        var testDescription: String { table }

        static let all: [AbortSite] = [
            AbortSite(table: "_storagekit_audit", message: "pk-push1 forced audit abort"),
            AbortSite(table: "_storagekit_migrations", message: "pk-push1 forced ledger abort"),
        ]
    }

    /// The caller's rollback, thrown after an in-transaction repair.
    struct PushOuterRollback: Error {}
}
