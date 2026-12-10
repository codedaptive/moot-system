import Foundation

/// The placements of this process's model loads: the latest per model, read
/// by the diagnostics, and the ones a worker child has not yet sent to its
/// parent.
///
/// A worker child's loads happen in the child, so the child attaches what it
/// recorded to its next response (`takeUnsent`) and the parent records them
/// here; an in-process load records here directly.
/// Rust twin: `model_runtime_kit::ModelPlacements`.
public final class ModelPlacements: @unchecked Sendable {
    /// The process's record.
    public static let shared = ModelPlacements()

    /// Unsent placements kept at most. Only a worker child drains them; in a
    /// parent nothing does, so the queue is bounded rather than growing with
    /// every reload of an idle-unloaded model over the daemon's life.
    static let unsentLimit = 64

    private let lock = NSLock()
    private var latest: [String: ModelPlacement] = [:]
    private var unsent: [ModelPlacement] = []

    /// An empty record.
    public init() {}

    /// Record `placement` as its model's latest, and hand it to the current
    /// task's capture scope, if any (`capturing`).
    public func record(_ placement: ModelPlacement) {
        lock.withLock {
            latest[placement.model] = placement
            unsent.append(placement)
            if unsent.count > Self.unsentLimit { unsent.removeFirst(unsent.count - Self.unsentLimit) }
        }
        Self.capture?.append(placement)
    }

    /// Every model's latest placement, by model name.
    public func all() -> [ModelPlacement] {
        lock.withLock { latest.values.sorted { $0.model < $1.model } }
    }

    /// The placements recorded since the last call, oldest first, and none
    /// after: what a worker child sends with its next response.
    public func takeUnsent() -> [ModelPlacement] {
        lock.withLock {
            defer { unsent.removeAll() }
            return unsent
        }
    }
}
