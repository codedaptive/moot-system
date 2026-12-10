// QueueKitTestSupport.swift
//
// Shared setup for QueueKitTests: an in-memory PersistenceKitBackend, the
// newestSubmittedAt fixtures and queue shapes, and a conformer with only the
// required QueueBackend methods.

import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory
@testable import QueueKit

/// A PersistenceKitBackend over a fresh InMemoryStorage with the QueueKit schema open.
func makeInMemoryPersistenceKitBackend() async throws -> PersistenceKitBackend {
    let storage = InMemoryStorage(
        configuration: EstateConfiguration(estateID: UUID(), backend: .inMemory))
    try await PersistenceKitBackend.openSchema(on: storage)
    return PersistenceKitBackend(storage: storage)
}

/// Streams, jobs and stamps for the newestSubmittedAt tests.
enum NewestFixture {
    static let streamA = StreamID(rawValue: "encode")
    static let streamB = StreamID(rawValue: "import")

    static func job(_ id: String, _ stream: StreamID, _ hlc: HLC) -> Job {
        Job(id: JobID(rawValue: id), streamID: stream, submittedAt: hlc,
            priority: 50, payload: Data(id.utf8), extensions: [:])
    }

    static func stamp(_ physical: Int64, _ logical: Int32, _ node: Int32) -> HLC {
        HLC(physicalTime: physical, logicalCount: logical, nodeID: node)
    }
}

enum NewestCase: String, CaseIterable, Sendable {
    case emptyStream, newOnly, curOnly, bothMaxInNew, bothMaxInCur, otherStreamIgnored, doneIgnored
    case nodeIDSignedTie

    var expected: HLC? {
        typealias F = NewestFixture
        switch self {
        case .emptyStream: return nil
        case .newOnly: return F.stamp(300, 2, 1)
        case .curOnly: return F.stamp(250, 1, 2)
        case .bothMaxInNew: return F.stamp(400, 0, 1)
        case .bothMaxInCur: return F.stamp(500, 3, 1)
        case .otherStreamIgnored, .doneIgnored: return F.stamp(100, 0, 1)
        case .nodeIDSignedTie: return F.stamp(600, 4, 1)
        }
    }

    func build(_ q: any QueueBackend) async throws {
        typealias F = NewestFixture
        let a = F.streamA, b = F.streamB
        switch self {
        case .emptyStream:
            try await q.write(F.job("b1", b, F.stamp(900, 0, 1)))
        case .newOnly:
            try await q.write(F.job("a1", a, F.stamp(300, 1, 1)))
            try await q.write(F.job("a2", a, F.stamp(300, 2, 1)))
            try await q.write(F.job("a3", a, F.stamp(200, 9, 1)))
        case .curOnly:
            try await q.write(F.job("a1", a, F.stamp(250, 1, 1)))
            try await q.write(F.job("a2", a, F.stamp(250, 1, 2)))
            _ = try await q.drainAvailable(stream: a, limit: 100)
        case .bothMaxInNew:
            try await q.write(F.job("a1", a, F.stamp(100, 0, 1)))
            _ = try await q.drainAvailable(stream: a, limit: 100)
            try await q.write(F.job("a2", a, F.stamp(400, 0, 1)))
        case .bothMaxInCur:
            try await q.write(F.job("a1", a, F.stamp(500, 3, 1)))
            _ = try await q.drainAvailable(stream: a, limit: 100)
            try await q.write(F.job("a2", a, F.stamp(150, 0, 1)))
        case .otherStreamIgnored:
            try await q.write(F.job("b1", b, F.stamp(900, 0, 1)))
            _ = try await q.drainAvailable(stream: b, limit: 100)
            try await q.write(F.job("a1", a, F.stamp(100, 0, 1)))
            try await q.write(F.job("b2", b, F.stamp(950, 0, 1)))
        case .doneIgnored:
            try await q.write(F.job("a1", a, F.stamp(800, 0, 1)))
            _ = try await q.drainAvailable(stream: a, limit: 100)
            try await q.complete(JobID(rawValue: "a1"), status: .done, artifacts: [])
            try await q.write(F.job("a2", a, F.stamp(100, 0, 1)))
        case .nodeIDSignedTie:
            try await q.write(F.job("a1", a, F.stamp(600, 4, -1)))
            try await q.write(F.job("a2", a, F.stamp(600, 4, 1)))
        }
    }
}

/// Implements only the requirements that have no default, so a call reaches
/// the protocol's default bodies.
struct BareBackend: QueueBackend {
    func write(_ job: Job) async throws {}
    func drainAvailable(limit: Int) async throws -> [(job: Job, sessionID: SessionID)] { [] }
    func drainAvailable(stream: StreamID, limit: Int) async throws -> [(job: Job, sessionID: SessionID)] { [] }
    func pendingCount() async throws -> Int { 0 }
    func watch(handler: @escaping @Sendable (Job, SessionID) async throws -> Void) async throws {}
    func complete(_ jobID: JobID, status: ObservationStatus, artifacts: [ArtifactRef]) async throws {}
    func inFlight() async throws -> [Job] { [] }
    func completed(streamID: StreamID?) async throws -> [Job] { [] }
}
