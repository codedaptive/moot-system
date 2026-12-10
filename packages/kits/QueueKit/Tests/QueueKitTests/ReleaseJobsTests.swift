// ReleaseJobsTests.swift
//
// Tests for PersistenceKitBackend.releaseJobs(_:) and the QueueKit facade
// passthrough — the drainer's "not now" reply that returns named claimed jobs
// to the pending frontier.
//
// Success criteria:
//   1. the named in-flight jobs return to "new" and are claimable again, in
//      their original claim order;
//   2. jobs not named stay in flight;
//   3. a completed ("done") job is never moved back;
//   4. a repeated release is a no-op (count 0);
//   5. a release larger than one chunk moves every job;
//   6. the facade delegates to the PersistenceKit backend.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory
@testable import QueueKit

private let streamEncode = StreamID(rawValue: "encode")

private func job(seq: Int) -> Job {
    Job(
        id: JobID(rawValue: String(format: "job-%04d", seq)),
        streamID: streamEncode,
        submittedAt: HLC(
            physicalTime: 1_700_000_000_000 + Int64(seq),
            logicalCount: 0, nodeID: 1),
        priority: 50,
        payload: Data("payload-\(seq)".utf8),
        extensions: [:])
}

@Suite("PersistenceKitBackend.releaseJobs")
struct ReleaseJobsTests {

    @Test("released jobs return to pending and are re-claimed in original order")
    func releasedJobsReturnInOrder() async throws {
        let backend = try await makeInMemoryPersistenceKitBackend()
        for seq in 1...3 { try await backend.write(job(seq: seq)) }
        _ = try await backend.drainAvailable(stream: streamEncode, limit: 100_000)

        let released = try await backend.releaseJobs([job(seq: 3).id, job(seq: 1).id])
        #expect(released == 2)
        #expect(try await backend.pendingCount(stream: streamEncode) == 2)
        // The unnamed job is still in flight.
        #expect(try await backend.inFlight().count == 1)

        let reclaimed = try await backend.drainAvailable(stream: streamEncode, limit: 100_000)
        #expect(reclaimed.map { $0.0.id.rawValue } == ["job-0001", "job-0003"])
    }

    @Test("a completed job is never released")
    func completedJobsAreNeverReleased() async throws {
        let backend = try await makeInMemoryPersistenceKitBackend()
        let j = job(seq: 1)
        try await backend.write(j)
        _ = try await backend.drainAvailable(stream: streamEncode, limit: 100_000)
        try await backend.complete(j.id, status: .done, artifacts: [])

        #expect(try await backend.releaseJobs([j.id]) == 0)
        #expect(try await backend.pendingCount(stream: streamEncode) == 0)
    }

    @Test("a repeated release is a no-op")
    func repeatedReleaseIsANoOp() async throws {
        let backend = try await makeInMemoryPersistenceKitBackend()
        let j = job(seq: 1)
        try await backend.write(j)
        _ = try await backend.drainAvailable(stream: streamEncode, limit: 100_000)

        #expect(try await backend.releaseJobs([j.id]) == 1)
        #expect(try await backend.releaseJobs([j.id]) == 0)
        #expect(try await backend.pendingCount(stream: streamEncode) == 1)
    }

    // slow: 501 jobs is the floor: one more than the 500-id release chunkSize (Sources/QueueKit/PersistenceKitBackend.swift:431), which this test exists to cross.
    // Its cost is PersistenceKit InMemory (copy-on-write snapshot, then touched table and index copied on first write, InMemoryStorage.swift:477,1559; linear IN-list checks per candidate row, PredicateEvaluator.swift:99).
    @Test("a release larger than one chunk moves every job")
    func largeReleaseCrossesTheChunkBoundary() async throws {
        let backend = try await makeInMemoryPersistenceKitBackend()
        // 501 crosses the 500-id release chunkSize (Sources/QueueKit/PersistenceKitBackend.swift:431).
        let jobs = (1...501).map { job(seq: $0) }
        _ = try await backend.writeBatch(jobs)
        _ = try await backend.drainAvailable(stream: streamEncode, limit: 100_000)

        #expect(try await backend.releaseJobs(jobs.map(\.id)) == 501)
        #expect(try await backend.pendingCount(stream: streamEncode) == 501)
    }

    @Test("the facade delegates to the PersistenceKit backend")
    func facadeDelegates() async throws {
        let storage = InMemoryStorage(
            configuration: EstateConfiguration(estateID: UUID(), backend: .inMemory))
        try await PersistenceKitBackend.openSchema(on: storage)
        let kit = QueueKit(backend: PersistenceKitBackend(storage: storage))
        let j = job(seq: 1)
        try await kit.send(j)
        _ = try await kit.drain(stream: streamEncode, limit: 100_000)

        #expect(try await kit.releaseJobs([j.id]) == 1)
        #expect(try await kit.pendingCount(stream: streamEncode) == 1)
    }
}
