// FilesystemDashedJobIDTests.swift
//
// Covers the FilesystemBackend's job-id matching on both completion paths,
// `complete` and `completeBatch` (ruling S-13).
//
// A cur/ file is named `{hlc}-{stream}-{jobid}`. A job id may contain "-", and
// always the job id: "x/a-b" and "x-a/b" both end in "-a-b". Completion must
// match on the id stored in the file, never on a name suffix alone.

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

@Suite("FilesystemDashedJobIDTests (ruling S-13)")
final class FilesystemDashedJobIDTests {

    let root: URL

    init() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("queuekit-dash-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tmp, withIntermediateDirectories: true)
        root = tmp
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - T1: dashed id through completeBatch

    @Test func completeBatchCompletesJobWithDashedID() async throws {
        // The id "a-b" is the whole stored id, so a batch entry for "a-b" must
        // complete the job: it moves to done/ and gets its signal.
        let fs = try makeBackend()
        let job = makeJob(stream: "s", id: "a-b", physical: 1)
        try await fs.write(job)
        _ = try await fs.drainAvailable(limit: 100_000)
        try #require(filesIn("cur") == [fileName(job)])

        let completed = try await fs.completeBatch(
            [(jobID: JobID(rawValue: "a-b"), status: .done)])

        #expect(completed == 1)
        #expect(filesIn("cur").isEmpty)
        #expect(filesIn("done").contains(fileName(job)))
        #expect(filesIn("done").contains("a-b.signal"))
    }

    // MARK: - T6: batch counts a duplicate id once

    /// The second entry finds no confirmed file in cur/ and is skipped without
    /// counting it as completed (QUEUEKIT_SPEC B-4).
    @Test func completeBatchCountsDuplicateIDOnce() async throws {
        let fs = try makeBackend()
        let job = makeJob(stream: "x", id: "a-b", physical: 1)
        try await fs.write(job)
        _ = try await fs.drainAvailable(limit: 1)
        try #require(filesIn("cur") == [fileName(job)])

        let completed = try await fs.completeBatch(
            [(jobID: job.id, status: .done),
             (jobID: job.id, status: .done)])

        #expect(completed == 1)
        #expect(filesIn("cur").isEmpty)
        #expect(filesIn("done") == [fileName(job), "a-b.signal"].sorted())
    }

    // MARK: - T2: batch collision across streams

    @Test func completeBatchSkipsSameSuffixOfAnotherStream() async throws {
        // Both file names end in "-x-a-b". Requesting "b" must complete only the
        // stays in cur/. The two HLCs differ, so the names do not collide.
        let fs = try makeBackend()
        let xJob = makeJob(stream: "x", id: "a-b", physical: 1)
        let xaJob = makeJob(stream: "x-a", id: "b", physical: 2)
        try await fs.write(xJob)
        try await fs.write(xaJob)
        _ = try await fs.drainAvailable(limit: 100_000)
        try #require(filesIn("cur").count == 2)

        let first = try await fs.completeBatch(
            [(jobID: JobID(rawValue: "b"), status: .done)])

        #expect(first == 1)
        #expect(filesIn("cur") == [fileName(xJob)])
        #expect(filesIn("done").contains(fileName(xaJob)))
        let remaining = try await inFlightKeys(fs)
        #expect(remaining == ["x/a-b"])

        let second = try await fs.completeBatch(
            [(jobID: JobID(rawValue: "a-b"), status: .done)])

        #expect(second == 1)
        #expect(filesIn("cur").isEmpty)
        #expect(filesIn("done").contains(fileName(xJob)))
    }

    // MARK: - T3: batch suffix that is not the stored id

    @Test func completeBatchIgnoresSuffixThatIsNotTheStoredID() async throws {
        // The file "x/a-b" ends in "-b", but its stored id is "a-b". A batch
        // entry for "b" must not match it: no completion, no move, no signal.
        let fs = try makeBackend()
        let job = makeJob(stream: "x", id: "a-b", physical: 1)
        try await fs.write(job)
        _ = try await fs.drainAvailable(limit: 100_000)
        try #require(filesIn("cur") == [fileName(job)])

        let completed = try await fs.completeBatch(
            [(jobID: JobID(rawValue: "b"), status: .done)])

        #expect(completed == 0)
        #expect(filesIn("cur") == [fileName(job)])
        #expect(filesIn("done").isEmpty)
        #expect(filesIn("done").contains("b.signal") == false)
    }

    // MARK: - T4: single complete with suffix-only candidate

    @Test func completeThrowsJobNotFoundForSuffixOnly() async throws {
        // Same file as T3, through the single-job path. "b" is not the stored
        // id, so complete must throw jobNotFound and leave the file alone.
        let fs = try makeBackend()
        let job = makeJob(stream: "x", id: "a-b", physical: 1)
        try await fs.write(job)
        _ = try await fs.drainAvailable(limit: 100_000)
        try #require(filesIn("cur") == [fileName(job)])

        do {
            try await fs.complete(
                JobID(rawValue: "b"), status: .done, artifacts: [])
            Issue.record("complete(\"b\") returned; expected QueueError.jobNotFound")
        } catch QueueError.jobNotFound(let id) {
            #expect(id.rawValue == "b")
        } catch {
            Issue.record("complete(\"b\") threw \(error); expected QueueError.jobNotFound")
        }

        #expect(filesIn("cur") == [fileName(job)])
        #expect(filesIn("done").contains("b.signal") == false)
        #expect(filesIn("done").isEmpty)
    }

    // MARK: - T5: single complete with colliding suffixes

    @Test func completeRoutesCollidingSuffixByStoredID() async throws {
        // Two cur/ files share the suffix "-x-a-b". Each single complete must
        // pick the file whose stored id matches the requested id, whatever
        // order the directory listing returns.
        let fs = try makeBackend()
        let xJob = makeJob(stream: "x", id: "a-b", physical: 1)
        let xaJob = makeJob(stream: "x-a", id: "b", physical: 2)
        try await fs.write(xJob)
        try await fs.write(xaJob)
        _ = try await fs.drainAvailable(limit: 100_000)
        try #require(filesIn("cur").count == 2)

        try await fs.complete(
            JobID(rawValue: "b"), status: .done, artifacts: [])

        #expect(filesIn("cur") == [fileName(xJob)])
        #expect(filesIn("done").contains(fileName(xaJob)))
        #expect(filesIn("done").contains(fileName(xJob)) == false)

        try await fs.complete(
            JobID(rawValue: "a-b"), status: .done, artifacts: [])

        #expect(filesIn("cur").isEmpty)
        #expect(filesIn("done").contains(fileName(xJob)))
    }

    // MARK: - helpers

    /// A backend over this test's temp root, node id 1 as in the other suites.
    private func makeBackend() throws -> FilesystemBackend {
        try FilesystemBackend(
            root: root, hlcGenerator: HLCGenerator(nodeID: 1))
    }

    /// A job whose submittedAt HLC has physical time `physical`, logical 0,
    /// node 1. The HLC is the file-name prefix. Two jobs in one test whose
    /// `<stream>-<id>` text is the same must use different `physical` values,
    /// or their names are byte-identical: the second write finds the first
    /// still in new/ and throws renameFailed (QUEUEKIT_SPEC B-1), so the test
    /// cannot set up both jobs.
    private func makeJob(stream: String, id: String, physical: Int64) -> Job {
        Job(
            id: JobID(rawValue: id),
            streamID: StreamID(rawValue: stream),
            submittedAt: HLC(physicalTime: physical, logicalCount: 0, nodeID: 1),
            priority: 50,
            payload: Data(),
            extensions: [:])
    }

    /// The file name a job is stored under in cur/ and done/.
    private func fileName(_ job: Job) -> String {
        WireFormat.filename(for: job)
    }

    /// The sorted entry names in one of the queue's subdirectories.
    private func filesIn(_ sub: String) -> [String] {
        let dir = root.appendingPathComponent(sub).path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.sorted()
    }

    /// "stream/id" for every job the backend reports in flight.
    private func inFlightKeys(_ fs: FilesystemBackend) async throws -> [String] {
        try await fs.inFlight().map { "\($0.streamID.rawValue)/\($0.id.rawValue)" }
    }
}
