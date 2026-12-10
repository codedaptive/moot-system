import Foundation

/// A span encoder a `ModelHost` runs. The kit that owns the encoder supplies
/// it (CorpusKitProviders' `CorpusKitHosting`); a refusal by the Neural Engine,
/// at load or on a run, is a `ModelEngineRefusal`.
public protocol HostedSpanEncoder: Sendable {
    /// One unit vector per text, in order.
    func encode(_ texts: [String], as kind: HostedTextKind) async throws -> [[Float]]
    /// Where the encoder loaded; nil for a runtime with no unit choice.
    func hostedPlacement() async -> HostedPlacement?
}
