// BoundedClaimTests.swift
//
// The claim is bounded: drainAvailable(limit:) / drainAvailable(stream:limit:)
// take at most `limit` pending jobs, oldest HLC first, so a deep backlog is
// claimed in passes. A process that stops mid-backlog has claimed only the
// passes it ran; every other job is still "new".

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory
@testable import QueueKit

@Suite("Bounded claim (drainAvailable limit)")
struct BoundedClaimTests {

    private func makeBackend() async throws -> PersistenceKitBackend {
        let storage = InMemoryStorage(
            configuration: EstateConfiguration(estateID: UUID(), backend: .inMemory))
        try await PersistenceKitBackend.openSchema(on: storage)
        return PersistenceKitBackend(storage: storage)
    }

    private func job(_ i: Int, stream: String = "encode") -> Job {
        Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: stream),
            submittedAt: HLC(
                physicalTime: 1_700_000_000_000 + Int64(i), logicalCount: 0, nodeID: 1),
            priority: 50,
            payload: Data(),
            extensions: [:])
    }

    /// 1,803 new jobs are claimed in passes of at most the limit, in HLC
    /// order across passes, and every job ends done. The limit (901) is
    /// above the 900-value IN chunk (InList.chunkSize,
    /// packages/kits/PersistenceKit/Sources/PersistenceKit/InListChunking.swift:26), so each full pass
    /// reads back across two chunks and the HLC re-sort after the chunked read
    /// (the re-sort by submittedAt at the end of the private `claim(...)`
    /// method in PersistenceKitBackend) is exercised; 1,803 jobs make two
    /// full passes and a short last one.
    // slow: Limit 901 crosses the 900-id claim read-back InList.chunkSize (packages/kits/PersistenceKit/Sources/PersistenceKit/InListChunking.swift:26); 1,803 jobs gives two full passes plus one.
    // Its cost is PersistenceKit InMemory (copy-on-write snapshot, then touched table and index copied on first write, InMemoryStorage.swift:477,1559; linear IN-list checks per candidate row, PredicateEvaluator.swift:99), reported to that lane (QueueKit NOTE #9667).
    @Test func jobsClaimInBoundedPassesInHLCOrder() async throws {
        let backend = try await makeBackend()
        let limit = 901
        // Written in reverse so storage order differs from HLC order.
        _ = try await backend.writeBatch((0..<1_803).reversed().map { job($0) })

        var seen: [Int64] = []
        var passes = 0
        while true {
            let batch = try await backend.drainAvailable(limit: limit)
            if batch.isEmpty { break }
            passes += 1
            #expect(batch.count <= limit)
            seen += batch.map { $0.job.submittedAt.physicalTime }
            _ = try await backend.completeSession(batch[0].sessionID, status: .done)
        }
        #expect(passes == 3)
        #expect(seen.count == 1_803)
        #expect(seen == seen.sorted())
        #expect(try await backend.pendingCount() == 0)
        #expect(try await backend.inFlightCount() == 0)
    }

    /// The stream-scoped claim honours the limit, takes the stream's oldest
    @Test func streamClaimIsBoundedAndOldestFirst() async throws {
        let backend = try await makeBackend()
        for i in 0..<50 {
            try await backend.write(job(i, stream: i.isMultiple(of: 2) ? "a" : "b"))
        }
        let a = StreamID(rawValue: "a")
        let first = try await backend.drainAvailable(stream: a, limit: 10)
        #expect(first.count == 10)
        #expect(first.map { $0.job.submittedAt.physicalTime }
            == (0..<10).map { 1_700_000_000_000 + Int64($0 * 2) })
        #expect(first.allSatisfy { $0.job.streamID == a })
        #expect(try await backend.pendingCount(stream: a) == 15)
        #expect(try await backend.pendingCount(stream: StreamID(rawValue: "b")) == 25)
    }

    /// A process that stops after one pass has claimed one batch; the rest of
    /// the backlog is still "new", and reclaiming the batch returns it to new.
    @Test func stoppedProcessLosesAtMostOneBatch() async throws {
        let backend = try await makeBackend()
        _ = try await backend.writeBatch((0..<30).map { job($0) })
        let held = try await backend.drainAvailable(limit: 10)
        #expect(held.count == 10)
        // "Stop": nothing further runs. Only the held batch is in flight.
        #expect(try await backend.inFlightCount() == 10)
        #expect(try await backend.pendingCount() == 20)
        let reclaimed = try await backend.reclaimInFlight(stream: StreamID(rawValue: "encode"))
        #expect(reclaimed == 10)
        #expect(try await backend.pendingCount() == 30)
    }

    /// A non-positive limit claims nothing.
    @Test func nonPositiveLimitClaimsNothing() async throws {
        let backend = try await makeBackend()
        try await backend.write(job(1))
        #expect(try await backend.drainAvailable(limit: 0).isEmpty)
        #expect(try await backend.pendingCount() == 1)
    }

    /// The filesystem backend honours the limit in HLC (file name) order.
    @Test func filesystemClaimIsBounded() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("queuekit-bounded-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = try FilesystemBackend(root: root, hlcGenerator: HLCGenerator(nodeID: 1))
        for i in 0..<60 { try await fs.write(job(i)) }

        let first = try await fs.drainAvailable(limit: 25)
        #expect(first.count == 25)
        #expect(first.map { $0.job.submittedAt.physicalTime }
            == (0..<25).map { 1_700_000_000_000 + Int64($0) })
        #expect(try await fs.pendingCount() == 35)
        let streamPass = try await fs.drainAvailable(stream: StreamID(rawValue: "encode"), limit: 100)
        #expect(streamPass.count == 35)
        #expect(try await fs.pendingCount() == 0)
    }
}
