// QueueKitIntegrationTestSupport.swift
//
// Shared setup for QueueKitIntegrationTests: the newestSubmittedAt fixtures
// and the Filesystem queue shapes with their expected answers.

import Foundation
import QueueKit
import SubstrateTypes
import Testing

let streamA = StreamID(rawValue: "encode")
let streamB = StreamID(rawValue: "import")

func job(_ id: String, _ stream: StreamID, _ hlc: HLC) -> Job {
    Job(id: JobID(rawValue: id), streamID: stream, submittedAt: hlc,
        priority: 50, payload: Data(id.utf8), extensions: [:])
}

func stamp(_ physical: Int64, _ logical: Int32, _ node: Int32) -> HLC {
    HLC(physicalTime: physical, logicalCount: logical, nodeID: node)
}

enum FilesystemNewestCase: String, CaseIterable, Sendable {
    case emptyStream, newOnly, claimOnly, curOnly, bothMaxInNew, bothMaxInCur, otherStreamIgnored, doneIgnored

    var expected: HLC? {
        switch self {
        case .emptyStream: nil
        case .newOnly: stamp(300, 2, 1)
        case .claimOnly: stamp(700, 0, 1)
        case .curOnly: stamp(250, 1, 2)
        case .bothMaxInNew: stamp(400, 0, 1)
        case .bothMaxInCur: stamp(500, 3, 1)
        case .otherStreamIgnored: stamp(100, 0, 1)
        case .doneIgnored: stamp(100, 0, 1)
        }
    }

    func build(_ q: FilesystemBackend) async throws {
        switch self {
        case .emptyStream:
            try await q.write(job("b1", streamB, stamp(900, 0, 1)))
        case .newOnly:
            try await q.write(job("a1", streamA, stamp(300, 1, 1)))
            try await q.write(job("a2", streamA, stamp(300, 2, 1)))
            try await q.write(job("a3", streamA, stamp(200, 9, 1)))
        case .claimOnly:
            // A job between the two claim renames: new/X moved to claim/<token>-X.
            try await q.write(job("a1", streamA, stamp(700, 0, 1)))
            let fm = FileManager.default
            let name = try #require(try fm.contentsOfDirectory(atPath: q.root.appendingPathComponent("new").path).first)
            try fm.moveItem(
                at: q.root.appendingPathComponent("new/\(name)"),
                to: q.root.appendingPathComponent("claim/\(String(repeating: "a", count: 32))-\(name)"))
        case .curOnly:
            try await q.write(job("a1", streamA, stamp(250, 1, 1)))
            try await q.write(job("a2", streamA, stamp(250, 1, 2)))
            _ = try await q.drainAvailable(stream: streamA, limit: 100)
        case .bothMaxInNew:
            try await q.write(job("a1", streamA, stamp(100, 0, 1)))
            _ = try await q.drainAvailable(stream: streamA, limit: 100)
            try await q.write(job("a2", streamA, stamp(400, 0, 1)))
        case .bothMaxInCur:
            try await q.write(job("a1", streamA, stamp(500, 3, 1)))
            _ = try await q.drainAvailable(stream: streamA, limit: 100)
            try await q.write(job("a2", streamA, stamp(150, 0, 1)))
        case .otherStreamIgnored:
            try await q.write(job("b1", streamB, stamp(900, 0, 1)))
            _ = try await q.drainAvailable(stream: streamB, limit: 100)
            try await q.write(job("a1", streamA, stamp(100, 0, 1)))
            try await q.write(job("b2", streamB, stamp(950, 0, 1)))
        case .doneIgnored:
            try await q.write(job("a1", streamA, stamp(800, 0, 1)))
            _ = try await q.drainAvailable(stream: streamA, limit: 100)
            try await q.complete(JobID(rawValue: "a1"), status: .done, artifacts: [])
            try await q.write(job("a2", streamA, stamp(100, 0, 1)))
        }
    }
}
