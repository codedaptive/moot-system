import Foundation

/// What a mootai child hosts beyond the packages loaded through it, which
/// `mootai serve` takes as start arguments: the span encoder's and pair
/// scorer's model directories and the worker options its caller supplies
/// (the Tiny worker's, which its kit builds).
public struct MootAIHosting: Sendable, Equatable {
    /// The Arctic span encoder's model directory.
    public var spanEncoder: URL?
    /// The MiniLM pair scorer's model directory.
    public var pairScorer: URL?
    /// The options `mootai serve` takes after `--`; nil when none are hosted.
    public var workerArguments: [String]?

    /// Hosting of the given models.
    public init(spanEncoder: URL? = nil, pairScorer: URL? = nil, workerArguments: [String]? = nil) {
        self.spanEncoder = spanEncoder
        self.pairScorer = pairScorer
        self.workerArguments = workerArguments
    }

    /// Whether nothing is hosted.
    public var isEmpty: Bool { spanEncoder == nil && pairScorer == nil && workerArguments == nil }

    /// `mootai serve`'s options for this hosting, with `gpuFirst` started
    /// GPU-first (sorted, so a restart's arguments do not depend on set order).
    public func arguments(gpuFirst: Set<String>) -> [String] {
        var arguments: [String] = []
        if let spanEncoder { arguments += ["--span-encoder", spanEncoder.path] }
        if let pairScorer { arguments += ["--pair-scorer", pairScorer.path] }
        for model in gpuFirst.sorted() { arguments += ["--gpu-first", model] }
        if let workerArguments { arguments += ["--"] + workerArguments }
        return arguments
    }
}
