#if os(macOS)
import Foundation
import Synchronization

/// The child's memory owners and samples, and the backend's arrival count:
/// all read and written without waiting on the actor, so a stop that holds it
/// does not hold them.
extension MootAIChild {
    /// Register `owner` (a package id or a hosted model's name) as one that
    /// asks for the child's memory. Callable without waiting on the actor.
    public nonisolated func addMemoryOwner(_ owner: String) { memory.addOwner(owner) }

    /// Stop `owner` asking for the child's memory. Callable without waiting on the actor.
    public nonisolated func removeMemoryOwner(_ owner: String) { memory.removeOwner(owner) }

    /// The child's resident bytes for `owner`: reported to the first owner only,
    /// so a sum over owners counts the one process once; nil for every other
    /// owner and while no child is attached (a stopping or unreaped child is
    /// still attached). Callable without waiting on the actor, so a sample is
    /// not held by a stop that is waiting for the child to exit.
    public nonisolated func residentBytes(owner: String) -> Int64? { memory.residentBytes(owner: owner) }

    /// Record arrival on the backend's shipping path before waiting on the actor.
    nonisolated func recordClassificationArrival() { classificationArrivals.withLock { $0 &+= 1 } }

    /// How many classifications have entered a backend, including those waiting on a stop.
    nonisolated func classificationRequestsArrived() -> UInt64 { classificationArrivals.withLock { $0 } }
}
#endif
