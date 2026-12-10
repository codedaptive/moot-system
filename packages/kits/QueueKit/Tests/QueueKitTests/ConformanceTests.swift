// ConformanceTests.swift
//
// Conformance per QUEUEKIT_SPEC § 7: C-1, C-2, C-4 and C-5, plus part of C-3
// (the signal file exists after reply; the crash between signal and move is
// not simulated) and, of C-6, only the Filesystem stale-tmp deletion on
// reinit (no job-loss check; the PersistenceKit stranded-row half is not
// covered here).
// C-4 (concurrent claim): any duplicate claim is a blocking failure.

import Testing
import Foundation
import SubstrateTypes
// ─────────────────────────────────────────────────────────────────
// DO NOT REIMPLEMENT SUBSTRATE MATH.
//
// Substrate primitives (SimHash, Hamming, HLC, and the rest) live in
// SubstrateTypes, SubstrateKernel, and SubstrateML. The inventory is in
// docs/engineering/HARNESS_REFERENCE.md.
// ─────────────────────────────────────────────────────────────────
@testable import QueueKit

@Suite("Conformance (QUEUEKIT_SPEC § 7)")
final class ConformanceTests {

    let root: URL

    init() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("queuekit-conf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tmp, withIntermediateDirectories: true)
        root = tmp
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - C-1: Schema round-trip

    @Test func area1Schema() async throws {
        let kit = try QueueKit(
            root: root,
            hlcGenerator: HLCGenerator(nodeID: 1))
        let job = Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: "round"),
            submittedAt: HLC(physicalTime: 100, logicalCount: 1, nodeID: 7),
            priority: 42,
            payload: Data([0x01, 0x02, 0x03]),
            extensions: [
                "k": .string("v"),
                "n": .int(99),
                "nest": .object(["a": .array([.int(1), .int(2)])]),
            ])
        try await kit.send(job)
        let claimed = try await kit.drain(limit: 100_000)
        #expect(claimed.count == 1)
        #expect(claimed[0].job.id == job.id)
        #expect(claimed[0].job.streamID == job.streamID)
        #expect(claimed[0].job.submittedAt == job.submittedAt)
        #expect(claimed[0].job.priority == job.priority)
        #expect(claimed[0].job.payload == job.payload)
        #expect(claimed[0].job.extensions == job.extensions)
    }

    // MARK: - C-2: Transition correctness

    @Test func area2Transitions() async throws {
        let kit = try QueueKit(
            root: root,
            hlcGenerator: HLCGenerator(nodeID: 1))
        let job = Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: "t"),
            submittedAt: HLC(physicalTime: 1, logicalCount: 0, nodeID: 1),
            priority: 50, payload: Data(), extensions: [:])
        try await kit.send(job)
        #expect(countIn("new") == 1)
        #expect(countIn("cur") == 0)
        #expect(countIn("done") == 0)
        _ = try await kit.drain(limit: 100_000)
        #expect(countIn("new") == 0)
        #expect(countIn("cur") == 1)
        #expect(countIn("done") == 0)
        try await kit.reply(
            to: job.id, status: .done, artifacts: [])
        #expect(countIn("cur") == 0)
        // done contains 2 entries: job file + signal
        #expect(countIn("done") == 2)
    }

    // MARK: - C-3 (part): signal file present after reply; no crash simulated

    @Test func area3SignalCorrectness() async throws {
        let kit = try QueueKit(
            root: root,
            hlcGenerator: HLCGenerator(nodeID: 1))
        let job = Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: "s"),
            submittedAt: HLC(physicalTime: 1, logicalCount: 0, nodeID: 1),
            priority: 50, payload: Data(), extensions: [:])
        try await kit.send(job)
        _ = try await kit.drain(limit: 100_000)
        try await kit.reply(
            to: job.id, status: .doneWithConcerns, artifacts: [])
        let signalPath = root.appendingPathComponent(
            "done/\(job.id.rawValue).signal").path
        #expect(FileManager.default.fileExists(atPath: signalPath))
        let data = try Data(contentsOf:
            URL(fileURLWithPath: signalPath))
        let sig = try WireFormat.decoder.decode(
            SignalFile.self, from: data)
        #expect(sig.status == .doneWithConcerns)
        #expect(sig.jobID == job.id)
    }

    // MARK: - C-4 (blocking): Concurrent claim

    @Test func area4ConcurrentClaimFilesystem() async throws {
        let kit = try QueueKit(
            root: root,
            hlcGenerator: HLCGenerator(nodeID: 1))
        // 100 jobs
        for i in 0..<100 {
            let job = Job(
                id: JobID(rawValue:
                    String(format: "%032x", i)),
                streamID: StreamID(rawValue: "c"),
                submittedAt: HLC(
                    physicalTime: Int64(i),
                    logicalCount: 0, nodeID: 1),
                priority: 50, payload: Data(),
                extensions: [:])
            try await kit.send(job)
        }
        #expect(countIn("new") == 100)

        // 10 concurrent drainers
        let drainerCount = 10
        let collected = AtomicArray<JobID>()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<drainerCount {
                group.addTask {
                    do {
                        let claimed = try await kit.drain(limit: 100_000)
                        for c in claimed {
                            await collected.append(c.job.id)
                        }
                    } catch {
                        Issue.record("drain failed: \(error)")
                    }
                }
            }
            await group.waitForAll()
        }
        let all = await collected.snapshot()
        #expect(all.count == 100,
            "expected 100 claimed, got \(all.count)")
        #expect(Set(all).count == all.count,
            "C-4 BLOCKING: duplicate claim detected")
    }

    // MARK: - Claim-slot crash recovery (QUEUEKIT_SPEC I-3)

    /// A process that dies between the two claim renames strands the job file
    /// in claim/ under its prefixed name. The next mount's reclaimInFlight
    /// must sweep it back to new/ under its original name so it is re-driven
    /// exactly once.
    @Test func claimOrphanReclaimedOnMount() async throws {
        let backend = try FilesystemBackend(
            root: root, hlcGenerator: HLCGenerator(nodeID: 7))
        let job = Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: "orphan"),
            submittedAt: HLC(physicalTime: 9, logicalCount: 0, nodeID: 7),
            priority: 50, payload: Data(), extensions: [:])
        try await backend.write(job)

        // Simulate a crash after claim step 1: the job file sits in claim/
        // under its per-claim unique name, and new/ is empty.
        let filename = WireFormat.filename(for: job)
        let token = UUID().uuidString
            .replacingOccurrences(of: "-", with: "").lowercased()
        try FileManager.default.moveItem(
            at: root.appendingPathComponent("new/\(filename)"),
            to: root.appendingPathComponent("claim/\(token)-\(filename)"))

        // A name too short to carry the 33-char prefix is not a claim file
        // and must be left in place, not mangled into new/.
        FileManager.default.createFile(
            atPath: root.appendingPathComponent("claim/stray").path,
            contents: Data("not-a-claim".utf8))

        // Fresh mount: reclaim must recover exactly the one stranded job.
        let remounted = try FilesystemBackend(
            root: root, hlcGenerator: HLCGenerator(nodeID: 7))
        let reclaimed = try await remounted.reclaimInFlight()
        #expect(reclaimed == 1,
            "expected exactly the stranded claim reclaimed, got \(reclaimed)")

        let drained = try await remounted.drainAvailable(limit: 100_000)
        #expect(drained.count == 1, "reclaimed job must be re-driven once")
        #expect(drained.first?.job.id == job.id)
        #expect(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("claim/stray").path),
            "non-claim file must be left in claim/ untouched")
    }

    // MARK: - C-5: Extension preservation

    @Test func area5Extensions() async throws {
        let kit = try QueueKit(
            root: root,
            hlcGenerator: HLCGenerator(nodeID: 1))
        let extensions: [String: CodableValue] = [
            "string": .string("hello"),
            "int": .int(42),
            "bool": .bool(true),
            "null": .null,
            "nested": .object(["a": .array([.int(1), .int(2)])]),
        ]
        let job = Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: "e"),
            submittedAt: HLC(physicalTime: 5, logicalCount: 0, nodeID: 1),
            priority: 50, payload: Data("p".utf8),
            extensions: extensions)
        try await kit.send(job)
        let claimed = try await kit.drain(limit: 100_000)
        #expect(claimed[0].job.extensions == extensions)
        try await kit.reply(
            to: job.id, status: .done, artifacts: [])
        let done = try await kit.completed(streamID: StreamID(rawValue: "e"))
        #expect(done.count == 1)
        #expect(done[0].extensions == extensions)
    }

    // MARK: - C-6 (Filesystem, part): stale tmp file deleted on reinit

    @Test func area6StaleTmpRecovery() async throws {
        _ = try QueueKit(
            root: root,
            hlcGenerator: HLCGenerator(nodeID: 1))
        let stale = root.appendingPathComponent("tmp/stale").path
        FileManager.default.createFile(
            atPath: stale, contents: Data("x".utf8))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -600)],
            ofItemAtPath: stale)
        // Re-init: C-6 Filesystem stale-tmp check, the stale entry is deleted.
        _ = try QueueKit(
            root: root,
            hlcGenerator: HLCGenerator(nodeID: 2))
        #expect(!FileManager.default.fileExists(atPath: stale))
    }

    // MARK: - helpers

    private func countIn(_ sub: String) -> Int {
        let dir = root.appendingPathComponent(sub).path
        return ((try? FileManager.default.contentsOfDirectory(
            atPath: dir)) ?? []).count
    }
}

/// Actor providing thread-safe accumulation for the concurrent
/// claim test (C-4).
actor AtomicArray<Element> {
    private var items: [Element] = []
    func append(_ e: Element) { items.append(e) }
    func snapshot() -> [Element] { items }
}
