// StatsStoreLifecycleUnitTests.swift
//
// Vector 5 of OBSERVERSINK_SPEC §9 item 18: how StatsStore recognises its
// not-open refusal. It opens no store. The other six vectors open a real
// store and are in the integration target's StatsStoreLifecycleTests.swift.

import Testing
import PersistenceKit
import ObserverSink

/// The refusal reason, spelled out so a change to the constant fails here.
/// Byte-identical to the Rust port's `StatsStore::NOT_OPEN_REASON`.
private let expectedNotOpenReason =
    "StatsStore is not open: call open() before any read or write; a closed store cannot be reopened"

@Suite("StatsStore lifecycle")
struct StatsStoreLifecycleTests {

    /// Vector 5: the predicate is true only for backendUnavailable carrying
    /// exactly the not-open reason.
    @Test func notOpenRefusalIsIdentified() {
        #expect(StatsStore.notOpenReason == expectedNotOpenReason)
        #expect(StatsStore.isNotOpenRefusal(StorageError.backendUnavailable(reason: StatsStore.notOpenReason)))
        #expect(!StatsStore.isNotOpenRefusal(StorageError.backendUnavailable(reason: "disk unplugged")))
        #expect(!StatsStore.isNotOpenRefusal(StorageError.backendError(underlying: StatsStore.notOpenReason)))
    }
}
