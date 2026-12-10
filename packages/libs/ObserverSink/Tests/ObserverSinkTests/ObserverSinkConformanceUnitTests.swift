// ObserverSinkConformanceUnitTests.swift
//
// The ObserverSink conformance test that opens no store: the declared schema
// version. The conformance tests that open a real store are in the
// integration target's ObserverSinkConformanceTests.swift.

import Testing
import ObserverSink

struct ObserverSinkConformanceTests {

    // MARK: Schema version

    @Test("StatsStore schema is version 6")
    func schemaVersionIsSix() async throws {
        #expect(StatsStore.schemaVersion == 6)
    }
}
