// ForeignWriteGateObserverFixtures.swift

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
@testable import PersistenceKitSQLite
@testable import PersistenceKitInMemory
import PersistenceKitTestSupport

extension ForeignWriteGateTests {

    /// after the transaction. Its prefix includes every real notification.
    func beforeMarker(
        _ stream: AsyncStream<TableChange>, isMarker: (TableChange) -> Bool
    ) async -> [TableChange] {
        var changes: [TableChange] = []
        for await change in stream {
            if isMarker(change) { return changes }
            changes.append(change)
        }
        Issue.record("the committed observer marker did not arrive")
        return changes
    }
}
