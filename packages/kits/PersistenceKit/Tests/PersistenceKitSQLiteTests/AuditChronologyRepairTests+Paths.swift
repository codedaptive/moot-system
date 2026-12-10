// AuditChronologyRepairTests+Paths.swift
// AuditChronologyRepairTests setup: the checked-in fixture paths. Not in Support/: #filePath resolves the Conformance folder by this file's depth.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    /// Copies shared historical bytes before any mutation. SQLiteStorage or the routed
    /// fixture open (`openRawFixture`) reopens only this scratch copy, with DQS off.
    static func copyHistoricalFixture(_ variant: String, to url: URL) throws {
        try FileManager.default.copyItem(at: conformanceURL(variant), to: url)
    }

    /// The checked-in location of one historical fixture, `historical_<variant>.flat.sqlite`.
    static func conformanceURL(_ variant: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Conformance", isDirectory: true)
            .appendingPathComponent("historical_\(variant).flat.sqlite")
    }
}
