import Foundation

/// A pair scorer a `ModelHost` runs (CorpusKitProviders' `CorpusKitHosting`);
/// its refusals as for `HostedSpanEncoder`.
public protocol HostedPairScorer: Sendable {
    /// One logit per passage paired with `query`, in order.
    func score(query: String, passages: [String]) async throws -> [Float]
    /// Where the scorer loaded; nil for a runtime with no unit choice.
    func hostedPlacement() async -> HostedPlacement?
}
